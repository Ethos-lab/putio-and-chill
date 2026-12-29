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
                    let finished = OnThisDeviceRow.hasFinished(downloads)
                    HStack {
                        // Only finished downloads get cards; with just a queue the header is a plain link to it.
                        Text(finished ? "On this device" : "Downloads").font(.title3.weight(.semibold))
                        Spacer()
                        Button("Manage") { router.openDownloads() }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.75))
                            .accessibilityLabel("Manage downloads")
                    }
                    if finished { OnThisDeviceRow(records: downloads, allRecords: app.downloads.records, width: width) }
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
                                    .posterMenu(item)
                            }
                        }
                    }
                }
                if app.isSignedIn, !kids, !app.transfers.tracked.isEmpty {
                    HStack {
                        Text("Transfers").font(.title3.weight(.semibold))
                        Spacer()
                        if app.transfers.retryable.count > 1 { RetryDownloadButton.all.buttonStyle(.glassPill) }
                    }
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

    /// The movie or show for "Go to": nil for a file that isn't matched.
    private var titleItem: CatalogItem? {
        switch card {
        case let .movie(entry), let .file(entry): entry.titleItem
        case let .show(tmdbID, title, posterPath, episodes):
            CatalogItem(tmdbID: tmdbID, mediaType: .tv, title: title, posterPath: posterPath, backdropPath: episodes.first?.match?.backdropPath)
        }
    }

    var body: some View {
        content
            .titleMenu(titleItem) {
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
                // The movie, or the whole show: Mark as Watched / Unwatched (none for a file that isn't matched).
                if case .file = card {} else if let titleItem { MarkWatchedItems(title: titleItem, app: app) }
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
                Text("This removes \(putioEntries.count == 1 ? "the file" : "\(putioEntries.count) files") from your put.io account. It can't be undone in Arcana.")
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
                } else if case let .failed(message) = transfer.phase {
                    Text(message).font(.caption).foregroundStyle(Theme.poor).lineLimit(2)
                } else {
                    DownloadStatus(transfer: transfer)
                }
            }
            Spacer(minLength: 0)
            if transfer.canRetry {
                RetryDownloadButton(transfer: transfer) { Image(systemName: "arrow.clockwise").frame(width: 36, height: 36).contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Retry \(transfer.pending.title)")
            }
            Menu {
                if transfer.canRetry {
                    Button { Task { await router.retryDownloads([transfer.id], app: app) } } label: { Label("Retry", systemImage: "arrow.clockwise") }
                }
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
        .titleMenu(CatalogItem(tmdbID: transfer.pending.tmdbID, mediaType: transfer.pending.kind, title: transfer.pending.title,
                               posterPath: transfer.pending.posterPath, backdropPath: transfer.pending.backdropPath))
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
