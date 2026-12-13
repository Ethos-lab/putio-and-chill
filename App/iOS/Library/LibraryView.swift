import AMDBCore
import AMDBKit
import SwiftUI

extension LibraryFilter {
    var title: String {
        switch self {
        case .all: "All"
        case .movies: "Movies"
        case .tv: "TV"
        case .other: "Other"
        }
    }
}

struct LibraryView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var filter: LibraryFilter = .all

    /// Shown when the library is empty and not loading; names the Jellyfin server that failed, if one did.
    private var emptyMessage: String {
        let library = app.library
        guard library.lastError != nil || !library.sourceErrors.isEmpty else { return "Nothing here yet." }
        if library.lastError == nil,
           let failed = library.sources.first(where: { library.sourceErrors[$0.key] != nil }) {
            return "Couldn't reach \(failed.displayName). Pull to retry."
        }
        return "Couldn't update your library. Pull to retry."
    }

    /// A download's title, for a Kids profile's filter (nil: not matched, so hidden there).
    static func ref(_ r: DownloadRecord) -> TitleRef? {
        guard let id = r.tmdbID, let kind = r.kind else { return nil }
        return TitleRef(tmdbID: id, kind: kind)
    }

    var body: some View {
        // A Kids profile: only matched files, downloads and saved titles rated for the child's age; no files by
        // name, no transfers.
        let kids = app.isKidsActive
        let cards = LibraryCard.cards(from: app.kidsVisible(app.library.entries), filter: filter)
        let downloads = app.kidsVisible(app.downloads.records, ref: Self.ref)
        let saved = app.kidsVisible(app.myList.items.map(\.catalogItem))
        let width = Metrics.poster(sizeClass)
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Library").font(.system(size: sizeClass == .compact ? 34 : 48, weight: .ultraLight)).tracking(3)
                    LibraryFreshness()
                }
                if !app.isSignedIn {
                    SignInCard(title: "Your library",
                               message: "Sign in with put.io or add a Jellyfin server to see your movies and shows here and play them. With put.io you can also manage your files and download videos to watch offline. My List works without an account.",
                               offersJellyfin: true)
                } else if app.putio != nil {
                    // put.io's space and files (a Jellyfin server alone has neither here).
                    HStack(alignment: .center, spacing: 16) {
                        StorageMeter()
                        Spacer(minLength: 0)
                        if !kids {
                            Button { router.openFiles() } label: { Label("Files", systemImage: "folder") }
                                .buttonStyle(.glassPill)
                                .accessibilityLabel("Files: browse and manage all of put.io")
                        }
                    }
                }
                // Offline copies play through put.io (resume, subtitles), so they show while signed in to put.io.
                if app.putio != nil, !downloads.isEmpty {
                    HStack {
                        Text("On this device").font(.title3.weight(.semibold))
                        Spacer()
                        Button("Manage") { router.openDownloads() }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .accessibilityLabel("Manage downloads")
                    }
                    Shelf {
                        HStack(spacing: 12) { ForEach(downloads) { DownloadCard(record: $0) } }
                    }
                }
                if !saved.isEmpty {
                    HStack {
                        Text("My List").font(.title3.weight(.semibold))
                        Spacer()
                        Button("See all") { router.openMyList() }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .accessibilityLabel("See all My List")
                    }
                    Shelf {
                        HStack(alignment: .top, spacing: 12) {
                            ForEach(saved) { item in
                                Button { router.open(item) } label: { PosterCard(item: item, width: width * 0.8) }
                                    .buttonStyle(.lift)
                            }
                        }
                    }
                }
                if app.isSignedIn, !kids, !app.transfers.tracked.isEmpty {
                    Text("Transfers").font(.title3.weight(.semibold))
                    Shelf {
                        HStack(spacing: 12) { ForEach(app.transfers.tracked) { TransferCard(transfer: $0) } }
                    }
                }
                if app.isSignedIn {
                    Picker("Filter", selection: $filter) {
                        ForEach(LibraryFilter.allCases, id: \.self) { Text($0.title) }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 420)
                    if cards.isEmpty {
                        if app.library.isRefreshing {
                            ProgressView("Updating your library…").frame(maxWidth: .infinity).padding(.top, 40)
                        } else {
                            Text(emptyMessage)
                                .foregroundStyle(.secondary).padding(.top, 40)
                        }
                    }
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: width, maximum: width + 30), spacing: 12, alignment: .top)],
                              alignment: .leading, spacing: 18) {
                        ForEach(cards) { LibraryCardView(card: $0, width: width) }
                    }
                }
            }
            // Full width even when only the sign-in card shows (the grid usually stretches it).
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Metrics.gutter(sizeClass))
            .padding(.top, 12)
            .padding(.bottom, 120)
        }
        .refreshable {
            async let library: Void = app.library.refresh(retryUnmatched: true)
            async let storage: Void = app.storage.refresh()
            _ = await (library, storage)
        }
        .ambientBackground()
        .toolbar(.hidden, for: .navigationBar)
    }
}

private struct LibraryCardView: View {
    let card: LibraryCard
    let width: CGFloat
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(OfflineDownloader.self) private var downloader
    @State private var confirmDelete = false

    private var entries: [LibraryEntry] {
        switch card {
        case let .movie(entry), let .file(entry): [entry]
        case let .show(_, _, _, episodes): episodes
        }
    }

    private var putioEntries: [LibraryEntry] { entries.filter(\.isPutio) }

    var body: some View {
        content
            .contextMenu {
                if case let .movie(entry) = card, OfflineDownloader.isSupported {
                    // One download per title: a copy already here (or on its way) is the one to remove.
                    if let holder = app.downloads.holder(for: entry) {
                        let done = if case .done = holder.state { true } else { false }
                        DownloadPauseItem(record: holder)
                        Button { Task { await downloader.cancel(fileID: holder.fileID) } } label: {
                            Label(done ? "Remove download" : "Cancel download", systemImage: "minus.circle")
                        }
                    } else {
                        Button { Task { await downloader.start(entry) } } label: { Label("Download", systemImage: "arrow.down.to.line") }
                    }
                }
                // Fix Match searches the whole catalog: not in a Kids profile.
                if !app.isKidsActive {
                    Button { router.fixMatch = .entries(entries) } label: {
                        Label("Fix Match…", systemImage: "wand.and.stars")
                    }
                }
                // Deleting from put.io is the parent's: not in a Kids profile ("Remove download" above stays, it's
                // this device's copy only).
                if !putioEntries.isEmpty, !app.isKidsActive {
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label(putioEntries.count > 1 ? "Delete \(putioEntries.count) episodes from put.io" : "Delete from put.io", systemImage: "trash")
                    }
                }
            }
            // Never in a Kids profile, even when asked for before the switch.
            .onChange(of: app.isKidsActive) { _, kids in if kids { confirmDelete = false } }
            .confirmationDialog("Delete from put.io?", isPresented: Binding(get: { confirmDelete && !app.isKidsActive },
                                                                         set: { confirmDelete = $0 }),
                                titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    Task {
                        guard !app.isKidsActive else { return }
                        do {
                            try await app.library.delete(putioEntries)
                            await app.storage.refresh()
                        } catch {
                            withAnimation { router.toast = "Couldn't delete from put.io. Check your connection and try again." }
                        }
                    }
                }
            } message: {
                Text("This removes \(putioEntries.count == 1 ? "the file" : "\(putioEntries.count) files") from your put.io account. It can't be undone in Putio & Chill.")
            }
    }

    @ViewBuilder private var content: some View {
        switch card {
        case let .movie(entry), let .file(entry):
            let resume = app.library.startSeconds(for: entry)
            Button { router.play(entry, resumeFrom: resume) } label: {
                LibraryPoster(entry: entry, width: width, resumeSeconds: resume,
                          watched: app.library.watchedFraction(for: entry), left: app.library.remainingSeconds(for: entry),
                          isWatched: app.library.isWatched(entry))
            }
            .buttonStyle(.lift)
        case let .show(tmdbID, title, posterPath, episodes):
            Button {
                router.open(CatalogItem(tmdbID: tmdbID, mediaType: .tv, title: title, posterPath: posterPath,
                                        backdropPath: episodes.first?.match?.backdropPath))
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    RemoteImage(path: posterPath, size: "w342", seed: title)
                        .frame(width: width, height: width * 1.5)
                        .overlay(alignment: .topTrailing) {
                            Text("\(episodes.count)").font(.caption2.weight(.bold)).padding(.horizontal, 7).padding(.vertical, 3)
                                .background(.black.opacity(0.6), in: Capsule()).padding(6)
                        }
                        .overlay(alignment: .bottomLeading) {
                            VStack(alignment: .leading, spacing: 4) {
                                if posterPath == nil { Text(title).font(.caption.weight(.bold)) }
                                // Every episode in put.io watched.
                                if !episodes.isEmpty, episodes.allSatisfy(app.library.isWatched) { WatchedBadge() }
                            }
                            .padding(8)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                    Text(title).font(.caption).foregroundStyle(.white.opacity(0.75)).lineLimit(1).frame(width: width, alignment: .leading)
                }
                .hoverEffect(.lift)
            }
            .buttonStyle(.lift)
        }
    }
}

private struct TransferCard: View {
    let transfer: TrackedTransfer
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    var body: some View {
        HStack(spacing: 12) {
            RemoteImage(path: transfer.pending.posterPath, size: "w185", seed: transfer.pending.title)
                .frame(width: 44, height: 66).clipShape(RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading, spacing: 6) {
                Text(transfer.pending.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                if transfer.playableFile != nil {
                    Button { router.play(transfer) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(.primaryPill)
                } else {
                    DownloadStatus(transfer: transfer)
                }
            }
            Spacer(minLength: 0)
            Menu {
                if transfer.notified {
                    Button("Dismiss") { app.transfers.dismiss(transfer.id) }
                } else {
                    Button("Cancel transfer", role: .destructive) { Task { await router.cancelTransfer(transfer.id, app: app) } }
                }
            } label: { Image(systemName: "ellipsis").frame(width: 28, height: 28) }
        }
        .padding(12)
        .frame(width: 320)
        .glassRounded(16)
    }
}

private struct DownloadCard: View {
    let record: DownloadRecord
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(OfflineDownloader.self) private var downloader

    private var isDone: Bool { if case .done = record.state { true } else { false } }

    var body: some View {
        HStack(spacing: 12) {
            Button { play(.device) } label: {
                HStack(spacing: 12) {
                    RemoteImage(path: record.posterPath, size: "w185", seed: record.title)
                        .frame(width: 44, height: 66).clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay { if isDone { Image(systemName: "play.fill").font(.caption).padding(6).background(.black.opacity(0.55), in: Circle()) } }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(record.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text(status).font(.caption).foregroundStyle(.white.opacity(0.65)).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.row)
            .disabled(!isDone)
            .accessibilityLabel(isDone ? "Play \(record.title) from this device" : record.title)
            Menu {
                DownloadPauseItem(record: record)
                if isDone {
                    Button { play(.device) } label: { Label("Play from This Device", systemImage: "play.fill") }
                    Button { play(.stream) } label: { Label("Stream from put.io", systemImage: "icloud") }
                }
                Button(role: .destructive) { Task { await downloader.cancel(fileID: record.fileID) } } label: {
                    Label(isDone ? "Remove Download" : "Cancel Download", systemImage: "trash")
                }
            } label: { Image(systemName: "ellipsis").frame(width: 32, height: 32) }
            .accessibilityLabel("More for \(record.title)")
        }
        .padding(12)
        .frame(width: 300)
        .glassRounded(16)
    }

    private func play(_ source: PlaybackSource) {
        let entry = downloader.entry(for: record)
        router.play(entry, resumeFrom: app.library.resumeSeconds(for: entry), source: source)
    }

    private var status: String {
        switch record.state {
        case let .downloading(progress): "Downloading \(Int(progress * 100))%"
        default: OfflineDownloader.label(record.state)
        }
    }
}

/// "Pause" for a download on its way, "Resume" for a paused one (menus of a download).
struct DownloadPauseItem: View {
    let record: DownloadRecord
    @Environment(OfflineDownloader.self) private var downloader

    var body: some View {
        if case .paused = record.state {
            Button { Task { await downloader.resume(fileID: record.fileID) } } label: { Label("Resume", systemImage: "arrow.down.circle") }
        } else if record.state.isActive {
            Button { Task { await downloader.pause(fileID: record.fileID) } } label: { Label("Pause", systemImage: "pause") }
        }
    }
}

/// "Updated 12 min ago" / "Updating your library…" under the Library title.
struct LibraryFreshness: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 6) {
                if app.library.isRefreshing {
                    ProgressView().controlSize(.mini).tint(.white)
                    Text("Updating your library…")
                } else if let updated = app.library.lastUpdated {
                    Image(systemName: "checkmark.icloud")
                    Text("Updated \(Self.relative(updated, now: context.date))")
                }
            }
            .font(.caption)
            .foregroundStyle(.white.opacity(0.6))
        }
    }

    static func relative(_ date: Date, now: Date) -> String {
        now.timeIntervalSince(date) < 60 ? "just now" : RelativeDateTimeFormatter().localizedString(for: date, relativeTo: now)
    }
}
