import AMDBCore
import AMDBKit
import SwiftUI

/// Every release found for a movie, season or episode, best first; choosing one sends it to put.io.
struct TVVersionsView: View {
    let request: TVVersionsRequest
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @Environment(\.dismiss) private var dismiss
    @State private var model: VersionsModel?
    @State private var sending: String?
    @State private var message: String?
    /// A version that doesn't fit in put.io: what could be deleted to make room for it.
    @State private var roomOffer: RoomOffer?
    /// The lists shown whole, not just their first few.
    @State private var wholeLists: Set<String> = []
    /// The version the details beside the list are about: the focused one, or the last that was.
    @State private var looked: Release?
    @FocusState private var focused: String?

    var body: some View {
        HStack(alignment: .top, spacing: 60) {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 12) {
                    TVPageHeader(title: (request.target?.title ?? Self.queryText(request.query)) + label, subtitle: status)
                        .padding(.bottom, 20)
                    if let note = request.note {
                        Label(note, systemImage: "info.circle").font(.system(size: 22)).foregroundStyle(TVMetrics.secondaryText)
                            .padding(.bottom, 10)
                    }
                    if let message { Text(message).font(.system(size: 24, weight: .semibold)).padding(.bottom, 10) }
                    if !request.playNow.isEmpty {
                        sectionTitle("Already in put.io")
                        ForEach(request.playNow) { entry in
                            Button { router.play(entry, from: app.library.resumeSeconds(forTitleOf: entry)) } label: { ownedRow(entry) }
                                .tvRow()
                        }
                    }
                    if let model { found(model) }
                }
                .padding(TVMetrics.edge)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .focusSection()
            details
                .frame(width: 520, alignment: .topLeading)
                .padding(.top, 190)
        }
        .frame(maxWidth: 1640)
        .frame(maxWidth: .infinity)
        .onChange(of: focused) { _, id in
            guard let id, let release = model.flatMap({ model in
                (model.snapshot.releases + model.seasonSnapshot.releases).first { $0.id == id }
            }) else { return }
            looked = release
        }
        .tvPageBackground()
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
        .fullScreenCover(item: $roomOffer) { offer in
            TVMakeRoomView(offer: offer) { result in
                guard let result else { return }
                router.notice = result
                dismiss()
            }
            .environment(app)
            .environment(router)
        }
    }

    @ViewBuilder private func found(_ model: VersionsModel) -> some View {
        if let best = model.recommended {
            Label("Recommended", systemImage: "sparkles").font(.system(size: 28, weight: .semibold)).foregroundStyle(Brand.amber)
                .padding(.top, 22).padding(.bottom, 4)
            version(best, model, query: model.query, showsResolution: true)
        }
        if model.availableResolutions.count > 1 || !model.resolutions.isEmpty { resolutions(model).padding(.top, 22) }
        ForEach(model.groups) { group in
            list(group.title, id: group.title, group.releases, model, query: model.query, showsResolution: group.isMixed)
        }
        if !model.seasonRows.isEmpty, let seasonQuery = model.seasonQuery, case let .season(_, _, season) = seasonQuery {
            list("Whole Season \(season)", id: "season", model.seasonRows, model, query: seasonQuery, showsResolution: true)
        }
        if model.isLoading {
            if model.rows.isEmpty { ProgressView().padding(.top, 30) }
        } else if model.hiddenByResolution > 0 {
            VStack(alignment: .leading, spacing: 8) {
                Text("Nothing in these resolutions, \(model.hiddenByResolution) in others.").font(.system(size: 26, weight: .semibold))
                Button("Show All") { model.showAll() }.tvPill().padding(.top, 8)
            }
        } else if model.rows.isEmpty, model.seasonRows.isEmpty, model.recommended == nil {
            VStack(alignment: .leading, spacing: 8) {
                Text(model.hasSources ? "No versions found." : "No search sources.").font(.system(size: 26, weight: .semibold))
                Text([model.failureSummary, model.emptyHint].compactMap { $0 }.joined(separator: " "))
                    .font(.system(size: 22)).foregroundStyle(TVMetrics.secondaryText)
                Button("Search Again") { model.start() }.tvPill().padding(.top, 8)
            }
        } else if let summary = model.failureSummary {
            Text(summary).font(.system(size: 22)).foregroundStyle(TVMetrics.secondaryText).padding(.top, 22)
        }
    }

    @ViewBuilder private func list(_ title: String, id: String, _ releases: [Release], _ model: VersionsModel, query: MediaQuery,
                                   showsResolution: Bool = false) -> some View {
        let shown = VersionGroup.shown(releases, isOpen: wholeLists.contains(id))
        sectionTitle(title)
        ForEach(shown) { release in version(release, model, query: query, showsResolution: showsResolution) }
        if shown.count < releases.count {
            Button {
                // The first of the new ones takes the focus the button had.
                focused = releases[shown.count].id
                wholeLists.insert(id)
            } label: {
                Text("Show \(releases.count - shown.count) More").font(.system(size: 24, weight: .semibold))
            }
            .tvRow()
        }
    }

    private func version(_ release: Release, _ model: VersionsModel, query: MediaQuery, showsResolution: Bool = false) -> some View {
        Button { Task { await send(release) } } label: {
            row(release, VersionText(release, query: query, showsResolution: showsResolution), inPutio: model.isInPutio(release))
        }
        .tvRow()
        .focused($focused, equals: release.id)
        .disabled(sending != nil)
    }

    /// The focused version's file name and where it was found.
    @ViewBuilder private var details: some View {
        if let looked {
            VStack(alignment: .leading, spacing: 18) {
                Text(looked.parsed.resolution == .unknown ? "Unknown Quality" : looked.parsed.resolution.shortLabel)
                    .font(.system(size: 44, weight: .bold))
                ForEach(looked.issues, id: \.self) { issue in
                    Text(issue.explanation).font(.system(size: 24, weight: .semibold)).foregroundStyle(issue == .camera ? Theme.poor : Theme.okay)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(looked.name).font(.system(size: 24)).foregroundStyle(TVMetrics.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 10) {
                    fact("Size", Format.bytes(looked.sizeBytes))
                    fact("Seeders", looked.seeders.map { $0.formatted() } ?? "Unknown")
                    fact("Found on", looked.sources.map(\.name).sorted().formatted(.list(type: .and)))
                }
                .padding(.top, 6)
            }
            .padding(34)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(.white.opacity(0.06)))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("versions.details")
        }
    }

    private func fact(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(name).foregroundStyle(TVMetrics.secondaryText).frame(width: 120, alignment: .leading)
            Text(value).fontWeight(.semibold)
        }
        .font(.system(size: 24))
    }

    private func ownedRow(_ entry: LibraryEntry) -> some View {
        let text = VersionText(name: entry.file.name, showsResolution: true)
        return HStack(spacing: 24) {
            Image(systemName: "play.fill").font(.system(size: 24))
            words(text)
            Spacer()
            Text(Format.bytes(entry.file.size)).font(.system(size: 24, weight: .medium)).monospacedDigit()
        }
    }

    private func words(_ text: VersionText) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 14) {
                Text(text.headline).font(.system(size: 26, weight: .semibold)).lineLimit(1)
                ForEach(text.issues, id: \.self) { issue in
                    // Solid, so it reads on the focused row's white too.
                    Text(issue.badge).font(.system(size: 18, weight: .bold)).foregroundStyle(.black)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(issue == .camera ? Theme.poor : Theme.okay, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
            }
            if let detail = text.detail { Text(detail).font(.system(size: 21)).opacity(0.65).lineLimit(1) }
        }
    }

    static func queryText(_ query: MediaQuery) -> String {
        if case let .text(text) = query { return "\u{201C}\(text)\u{201D}" }
        return query.searchText
    }

    private var status: String {
        guard let model else { return "Searching sources…" }
        if model.isLoading { return model.rows.isEmpty ? "Searching sources…" : "\(model.rows.count) found · still searching…" }
        return "\(model.rows.count) version\(model.rows.count == 1 ? "" : "s")"
    }

    /// The resolutions listed: any number of them, or All.
    private func resolutions(_ model: VersionsModel) -> some View {
        HStack(spacing: 18) {
            Button("All") { model.showAll() }.tvChip(selected: model.resolutions.isEmpty)
            ForEach(model.availableResolutions, id: \.self) { resolution in
                Button(resolution.shortLabel) { model.toggle(resolution) }.tvChip(selected: model.resolutions.contains(resolution))
            }
        }
        .padding(.bottom, 14)
        .focusSection()
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(.system(size: 28, weight: .semibold)).padding(.top, 22).padding(.bottom, 4)
    }

    private var label: String {
        switch (request.target?.season, request.target?.episode) {
        case let (season?, episode?): " · S\(season) E\(episode)"
        case let (season?, nil): " · Season \(season)"
        default: ""
        }
    }

    private func row(_ release: Release, _ text: VersionText, inPutio: Bool) -> some View {
        HStack(spacing: 24) {
            words(text)
            Spacer()
            if sending == release.id {
                ProgressView()
            } else if let running = app.transfers.following(release) {
                DownloadMark(status: .downloading(running.statusText), size: 22)
            } else if inPutio {
                DownloadMark(status: .ready, size: 26)
            }
            VStack(alignment: .trailing, spacing: 5) {
                Text(Format.bytes(release.sizeBytes)).font(.system(size: 24, weight: .medium)).monospacedDigit()
                HStack(spacing: 8) {
                    Circle().fill(Theme.seeders(release.seeders)).frame(width: 11, height: 11)
                    Text(release.seeders.map { $0.formatted(.number.notation(.compactName)) } ?? "?").font(.system(size: 21)).monospacedDigit().opacity(0.65)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(release.seeders.map { "\($0) seeders" } ?? "Seeders unknown")
            }
        }
    }

    private func send(_ release: Release) async {
        sending = release.id
        defer { sending = nil }
        do {
            let target = request.target ?? TransferTarget(
                tmdbID: 0, kind: release.parsed.season == nil ? .movie : .tv,
                title: release.parsed.title.isEmpty ? release.name : release.parsed.title,
                posterPath: nil, backdropPath: nil, season: release.parsed.season, episode: release.parsed.episode)
            try await app.transfers.send(release, target: target)
            dismiss()
        } catch let refusal as NotEnoughSpace {
            message = refusal.offer.headline + "."
            roomOffer = refusal.offer
        } catch {
            message = error.userMessage
        }
    }
}
