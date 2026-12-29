import AMDBCore
import AMDBKit
import SwiftUI

struct VersionsSheet: View {
    let request: VersionsRequest
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var model: VersionsModel?
    @State private var sendingID: String?
    @State private var errorText: String?
    /// A version that doesn't fit in put.io: what could be deleted to make room for it.
    @State private var roomOffer: RoomOffer?
    /// The version whose file name, sources and Get button show.
    @State private var openID: String?
    /// The lists shown whole, not just their first few.
    @State private var wholeLists: Set<String> = []

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroller in ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if let note = request.note {
                        Label(note, systemImage: "info.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                            .accessibilityIdentifier("versions.note")
                    }
                    if !request.playNow.isEmpty { owned }
                    if let model { found(model) } else { ProgressView().frame(maxWidth: .infinity).padding(.vertical, 30) }
                }
                .padding(.horizontal, Metrics.gutter(sizeClass))
                .padding(.top, 8).padding(.bottom, 32)
            }
            // An opened version's Get button is on screen, also in the half-height sheet.
            .onChange(of: openID) { _, id in
                guard let id else { return }
                Task {
                    try? await Task.sleep(for: .milliseconds(60))
                    withAnimation(.snappy(duration: 0.3)) { scroller.scrollTo(id) }
                }
            } }
            .background(Theme.sheet)
            .navigationTitle("Choose a version")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .principal) {
                    VStack(spacing: 1) {
                        Text("Choose a version").font(.headline)
                        if let subject { Text(subject).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                    }
                }
                if let model {
                    ToolbarItem(placement: .primaryAction) { SortMenu(model: model) }
                }
            }
            .alert("Couldn't send to put.io", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(errorText ?? "") }
            .sheet(item: $roomOffer) { offer in
                MakeRoomSheet(offer: offer) { message in
                    guard let message else { return }
                    router.toast = message
                    dismiss()
                }
            }
        }
        .presentationDetents(sizeClass == .compact ? [.medium, .large] : [.large])
        .presentationBackground(Theme.sheet)
        .task {
            guard model == nil else { return }
            let hashes = await app.completedHashes()
            let versions = VersionsModel(query: request.query, searcher: app.releaseSearcher, playNow: request.playNow,
                                         completedHashes: hashes,
                                         minimumResolution: app.settings.defaultResolution.flatMap(Resolution.init(rawValue:)),
                                         hasSources: app.hasSearchSources, rule: app.settings.smartGet)
            model = versions
            versions.start()
        }
        .onDisappear { model?.cancel() }
    }

    /// "Severance · S2 E5", "Club Kid".
    private var subject: String? {
        let title = request.target?.title ?? request.query.title
        let place: String? = switch request.query {
        case let .episode(_, _, season, episode): "S\(season) E\(episode)"
        case let .season(_, _, season): "Season \(season)"
        case let .text(text): "\u{201C}\(text)\u{201D}"
        case .movie: nil
        }
        let parts = [title, place].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var owned: some View {
        VersionSection("Already in your put.io") {
            ForEach(Array(request.playNow.enumerated()), id: \.element.id) { index, entry in
                if index > 0 { VersionDivider() }
                Button {
                    dismiss()
                    router.play(entry, resumeFrom: app.library.resumeSeconds(forTitleOf: entry))
                } label: {
                    OwnedVersionRow(entry: entry)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private func found(_ model: VersionsModel) -> some View {
        if model.recommends {
            if let best = model.recommended {
                RecommendedVersion(release: best, query: request.query, sending: sendingID == best.id, disabled: sendingID != nil) { send(best) }
            } else if model.isLoading {
                SearchingCard(model: model)
            }
        } else if model.isLoading {
            SearchingCard(model: model)
        }
        if model.availableResolutions.count > 1 || !model.resolutions.isEmpty { FilterBar(model: model) }
        ForEach(model.groups) { group in
            list(group.title, id: group.title, group.releases, model, query: model.query, showsResolution: group.isMixed)
        }
        if !model.seasonRows.isEmpty, let seasonQuery = model.seasonQuery, case let .season(_, _, season) = seasonQuery {
            list("Whole Season \(season)", id: "season", model.seasonRows, model, query: seasonQuery, showsResolution: true)
        }
        if !model.isLoading { ending(model) }
    }

    private func list(_ title: String, id: String, _ releases: [Release], _ model: VersionsModel, query: MediaQuery,
                      showsResolution: Bool = false) -> some View {
        let shown = VersionGroup.shown(releases, isOpen: wholeLists.contains(id))
        return VersionSection(title) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, release in
                if index > 0 { VersionDivider() }
                VersionRow(release: release, text: VersionText(release, query: query, showsResolution: showsResolution),
                           inPutio: model.isInPutio(release), isOpen: openID == release.id,
                           sending: sendingID == release.id, disabled: sendingID != nil,
                           toggle: { withAnimation(.snappy(duration: 0.25)) { openID = openID == release.id ? nil : release.id } },
                           get: { send(release) })
                    .id(release.id)
            }
            if shown.count < releases.count {
                VersionDivider()
                Button { withAnimation(.snappy(duration: 0.25)) { _ = wholeLists.insert(id) } } label: {
                    Text("Show \(releases.count - shown.count) More").font(.subheadline.weight(.semibold)).foregroundStyle(Brand.amber)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 13)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Show \(releases.count - shown.count) more, \(title)")
            }
        }
    }

    /// Under the list once the search is done: why it's empty, which sources stayed silent, what was left out.
    @ViewBuilder private func ending(_ model: VersionsModel) -> some View {
        if model.hiddenByResolution > 0 {
            EmptyVersions(title: "Nothing in these resolutions", text: "\(model.hiddenByResolution) in others.", button: "Show All") { model.showAll() }
        } else if model.rows.isEmpty, model.seasonRows.isEmpty, model.recommended == nil {
            EmptyVersions(title: model.hasSources ? "No versions found" : "No search sources", text: model.emptyHint, button: "Search again") { model.start() }
        }
        let hidden = model.snapshot.hiddenCount
        if model.failureSummary != nil || hidden > 0 {
            VStack(spacing: 6) {
                if let summary = model.failureSummary {
                    Text(summary)
                    Button("Try Again") { model.start() }.font(.footnote.weight(.semibold)).foregroundStyle(Brand.amber).buttonStyle(.plain)
                }
                if hidden > 0 {
                    Text(hidden == 1 ? "1 version that looks fake is hidden." : "\(hidden) versions that look fake are hidden.")
                }
            }
            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
        }
    }

    private func send(_ release: Release) {
        guard sendingID == nil else { return }
        sendingID = release.id
        let target = request.target ?? TransferTarget(
            tmdbID: 0, kind: release.parsed.season == nil ? .movie : .tv,
            title: release.parsed.title.isEmpty ? release.name : release.parsed.title,
            posterPath: nil, backdropPath: nil, season: release.parsed.season, episode: release.parsed.episode)
        Task {
            do {
                try await app.transfers.send(release, target: target)
                dismiss()
            } catch let refusal as NotEnoughSpace {
                roomOffer = refusal.offer
                sendingID = nil
            } catch {
                errorText = error.userMessage
                sendingID = nil
            }
        }
    }
}

/// The resolutions listed: any number of them, or All.
private struct FilterBar: View {
    let model: VersionsModel

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", selected: model.resolutions.isEmpty) { model.showAll() }
                ForEach(model.availableResolutions, id: \.self) { resolution in
                    chip(resolution.shortLabel, selected: model.resolutions.contains(resolution)) { model.toggle(resolution) }
                }
            }
        }
        .scrollClipDisabled()
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.subheadline.weight(.semibold))
                .padding(.horizontal, 15).padding(.vertical, 8)
                .foregroundStyle(selected ? Brand.ink : .white)
                .background(selected ? AnyShapeStyle(Brand.cream) : AnyShapeStyle(.white.opacity(0.08)), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct SortMenu: View {
    @Bindable var model: VersionsModel

    var body: some View {
        Menu {
            Picker("Sort", selection: $model.sort) {
                Text("Most Seeders").tag(ReleaseSort.seeders)
                Text("Largest First").tag(ReleaseSort.largest)
                Text("Smallest First").tag(ReleaseSort.smallest)
            }
        } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
    }
}
