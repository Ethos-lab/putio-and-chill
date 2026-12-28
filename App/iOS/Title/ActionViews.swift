import AMDBCore
import AMDBKit
import SwiftUI

/// A title's buttons: Get & Watch when it isn't in any source (with nothing connected, a note pointing to Settings →
/// Sources instead); otherwise Play or Resume, a "Play from" menu when more than one source has it, Download (put.io)
/// and Versions.
struct PrimaryActions: View {
    let model: TitleModel
    let season: Int?
    let episode: Int?
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @State private var finding = false

    /// The title page's leading pane on the open iPhone Duo (`widePills`): at the largest text sizes the main button
    /// gets a row of its own, the others under it.
    @Environment(\.widePills) private var widePills

    var body: some View {
        // On a narrow iPhone, Resume + Download + Versions don't fit in a row: Versions shrinks to its icon rather
        // than being squeezed off (switching to another copy while partly watched needs it).
        ViewThatFits(in: .horizontal) {
            actions(versionsTitle: true, stacked: false)
            actions(versionsTitle: false, stacked: false)
            if widePills { actions(versionsTitle: false, stacked: true) }
        }
    }

    /// The main button and the ones beside it: in one row, or (`stacked`) the main one above the rest.
    @ViewBuilder private func row(stacked: Bool, @ViewBuilder main: () -> some View,
                                  @ViewBuilder rest: () -> some View = { EmptyView() }) -> some View {
        if stacked {
            VStack(alignment: .leading, spacing: 10) {
                main()
                HStack(spacing: 10) { rest() }
            }
        } else {
            HStack(spacing: 10) {
                main()
                rest()
            }
        }
    }

    @ViewBuilder private func actions(versionsTitle: Bool, stacked: Bool) -> some View {
        switch model.action(season: season, episode: episode) {
        case .get where !app.isSignedIn:
            row(stacked: stacked) { SignInToPlayNote() }
        case .get where !app.canGet:
            // Nothing to get with: no put.io, or no search-sources.json in it.
            row(stacked: stacked) { NotInLibraryLabel() }
        case .get:
            row(stacked: stacked) {
                Button { Task { await get() } } label: {
                    Group {
                        if finding {
                            HStack(spacing: 8) { ProgressView().controlSize(.small).tint(.black); Text("Matching…") }
                        } else {
                            Label("Get & Watch", systemImage: "play.fill")
                        }
                    }
                    .widePill()
                }
                .buttonStyle(.primaryPill)
                .disabled(finding)
            } rest: {
                if app.settings.oneTapGet { versionsButton(title: versionsTitle) }
            }
        case let .play(entry):
            row(stacked: stacked) {
                Button { router.play(entry, resumeFrom: 0) } label: { playLabel("Play", entry: entry).widePill() }
                    .buttonStyle(.primaryPill)
                    .playSourceMenu(entry: entry, resumeFrom: 0)
            } rest: {
                PlayFromMenu(choices: model.playChoices(season: season, episode: episode), current: entry)
                if entry.isPutio { DownloadButton(entry: entry) }
                versionsButton(title: versionsTitle)
            }
        case let .resume(entry, seconds):
            row(stacked: stacked) {
                Button { router.play(entry, resumeFrom: seconds) } label: {
                    playLabel("Resume \(Format.clock(seconds))", entry: entry).widePill()
                }
                .buttonStyle(.primaryPill)
                .playSourceMenu(entry: entry, resumeFrom: seconds)
            } rest: {
                PlayFromMenu(choices: model.playChoices(season: season, episode: episode), current: entry)
                if entry.isPutio { DownloadButton(entry: entry) }
                versionsButton(title: versionsTitle)
            }
        case let .downloading(transfer):
            row(stacked: stacked) { DownloadStatus(transfer: transfer, large: true) }
        case let .failed(transfer):
            row(stacked: stacked) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(failure(transfer)).font(.footnote).foregroundStyle(Theme.poor)
                    // A Kids profile never gets anything (so never another version or more room for one).
                    if !app.isKidsActive {
                        if transfer.canRetry { RetryDownloadButton(transfer: transfer).buttonStyle(.primaryPill) }
                        let another = Button {
                            app.transfers.dismiss(transfer.id)
                            openVersions()
                        } label: { Label("Choose Another Version", systemImage: "arrow.triangle.2.circlepath") }
                        if transfer.canRetry { another.buttonStyle(.glassPill) } else { another.buttonStyle(.primaryPill) }
                    }
                }
            }
        }
    }

    /// "Play" plus a small device icon when it will play the downloaded copy.
    @ViewBuilder private func playLabel(_ title: String, entry: LibraryEntry) -> some View {
        if app.settings.preferDownloads, app.downloads.finished.contains(where: { $0.fileID == entry.id }) {
            Label { Text(title) + Text("  ·  Downloaded").font(.caption.weight(.semibold)) } icon: { Image(systemName: "play.fill") }
        } else {
            Label(title, systemImage: "play.fill")
        }
    }

    /// One-tap Get: best release by the Smart Get rule; falls back to the Versions sheet, saying why, when nothing
    /// fits, and asks before taking a whole season for one episode.
    private func get() async {
        guard app.settings.oneTapGet, let query = model.query(season: season, episode: episode) else {
            openVersions()
            return
        }
        finding = true
        defer { finding = false }
        let target = model.target(season: season, episode: episode)
        switch await app.smartGet(query, target: target, seasonEpisodes: model.episodeCount(season: season)) {
        case .sent: break
        case let .noMatch(reason): openVersions(note: reason.message)
        case let .seasonOffer(offer): router.seasonQuestion = SeasonQuestion(offer: offer, query: query, target: target)
        // Not enough space on put.io: the make-room question instead.
        case .failed where app.transfers.room.presentRefusal(for: target): break
        case let .failed(error): openVersions(note: error.getMessage)
        case let .already(already): router.toast = already.userMessage
        }
    }

    /// Versions: only when Get can be offered (put.io with its search-sources.json).
    @ViewBuilder private func versionsButton(title: Bool) -> some View {
        if app.canGet {
            Button { openVersions() } label: {
                if title { Label("Versions", systemImage: "square.stack.3d.up") } else { Image(systemName: "square.stack.3d.up") }
            }
            .buttonStyle(.glassPill)
            .accessibilityLabel("Versions")
        }
    }

    private func openVersions(note: String? = nil) {
        guard let query = model.query(season: season, episode: episode) else {
            router.toast = model.queryUnavailableMessage
            return
        }
        router.versions = VersionsRequest(query: query, target: model.target(season: season, episode: episode),
                                          playNow: app.library.matching(tmdbID: model.item.tmdbID, season: season, episode: episode),
                                          note: note)
    }

    private func failure(_ transfer: TrackedTransfer) -> String {
        if case let .failed(message) = transfer.phase { return message }
        return "Transfer failed"
    }
}

/// When more than one source has the title: play it from a specific one (Play itself uses the one played last).
private struct PlayFromMenu: View {
    let choices: [TitleModel.PlayChoice]
    let current: LibraryEntry
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    var body: some View {
        if choices.count > 1 {
            Menu {
                ForEach(choices, id: \.entry.id) { choice in
                    Button { router.play(choice.entry, resumeFrom: app.library.resumeSeconds(for: choice.entry)) } label: {
                        Label("Play from \(choice.sourceName)", systemImage: choice.entry.id == current.id ? "checkmark" : "play")
                    }
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .foregroundStyle(.white)
                    .glassCapsule()
                    .contentShape(Circle())
            }
            .accessibilityLabel("Play from another library")
            .accessibilityIdentifier("play-from-menu")
        }
    }
}

struct DownloadStatus: View {
    let transfer: TrackedTransfer
    var large = false
    /// Just the ring, for tight rows (the episode list).
    var ringOnly = false
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                ProgressRing(progress: Double(transfer.percent) / 100, lineWidth: large ? 5 : 3,
                             tint: transfer.isStalled ? Theme.okay : .white)
                Text("\(transfer.percent)%").font((large ? Font.callout : .caption2).monospacedDigit().weight(.semibold))
            }
            .frame(width: large ? 64 : 34, height: large ? 64 : 34)
            .accessibilityLabel(ringOnly ? "\(headline), \(transfer.percent)%" : "\(transfer.percent)%")
            if !ringOnly {
                VStack(alignment: .leading, spacing: 3) {
                    Text(headline).font(large ? .headline : .caption.weight(.semibold)).lineLimit(1).fixedSize(horizontal: large, vertical: false)
                    Text(details).font(.caption).foregroundStyle(.white.opacity(0.65)).lineLimit(2)
                    // Cancelling changes the account: never from a Kids profile.
                    if large, !app.isKidsActive {
                        Button("Cancel", role: .destructive) { Task { await router.cancelTransfer(transfer.id, app: app) } }
                            .font(.caption.weight(.semibold)).padding(.top, 2)
                    }
                }
            }
        }
    }

    private var headline: String {
        switch transfer.phase {
        case .queued: "Queued"
        case .finishing: "Finishing up"
        case .completed: "Preparing"
        default: transfer.isStalled ? "Stalled: no peers" : "Downloading"
        }
    }

    private var details: String {
        guard let live = transfer.transfer else { return "Starting…" }
        let parts = [Format.speed(live.downSpeed), live.peersConnected.map { "\($0) peers" }, Format.eta(live.estimatedTime)]
        let joined = parts.compactMap { $0 }.joined(separator: " · ")
        return transfer.isStalled ? "Try another version if this doesn't move." : (joined.isEmpty ? "Working…" : joined)
    }
}

struct EpisodeActionButton: View {
    let model: TitleModel
    let season: Int
    let episode: Int
    let next: NextEpisode?
    /// Watched, as the row shows it: the ⋯ menu offers Mark as Unwatched, else Mark as Watched.
    var watched = false
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(OfflineDownloader.self) private var downloader
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var finding = false

    /// iPhone rows are narrow: Download moves into the ⋯ menu (its state shows on the episode image instead).
    private var compact: Bool { sizeClass == .compact }

    var body: some View {
        let action = model.action(season: season, episode: episode)
        HStack(spacing: compact ? 4 : 10) {
            switch action {
            case .get where !app.isSignedIn || !app.canGet:
                // Signed out: one sign-in note above the episodes; without Get: nothing to offer on the row.
                EmptyView()
            case .get:
                if finding {
                    ProgressView().frame(width: 34, height: 34)
                } else {
                    iconButton("icloud.and.arrow.down", label: "Get episode") { Task { await get() } }
                }
            case let .play(entry):
                if !compact, entry.isPutio { DownloadButton(entry: entry, plain: true) }
                iconButton("play.circle.fill", label: "Play episode") { router.play(entry, resumeFrom: 0, next: next) }
                    .playSourceMenu(entry: entry, resumeFrom: 0, next: next)
            case let .resume(entry, seconds):
                if !compact, entry.isPutio { DownloadButton(entry: entry, plain: true) }
                iconButton("play.circle.fill", label: "Resume episode") { router.play(entry, resumeFrom: seconds, next: next) }
                    .playSourceMenu(entry: entry, resumeFrom: seconds, next: next)
            case let .downloading(transfer):
                DownloadStatus(transfer: transfer, ringOnly: true)
            case let .failed(transfer):
                if !app.isKidsActive {
                    if transfer.canRetry {
                        iconButton("exclamationmark.arrow.circlepath", label: "Retry episode") {
                            Task { await router.retryDownloads([transfer.id], app: app) }
                        }
                    } else {
                        iconButton("exclamationmark.triangle", label: "Choose another version") { openVersions() }
                    }
                }
            }
            moreMenu(action)
        }
    }

    /// Everything for one episode, including picking a different release (another quality, size or source).
    private func moreMenu(_ action: TitleAction) -> some View {
        Menu {
            switch action {
            case let .play(entry):
                playItems(entry, resumeFrom: 0)
            case let .resume(entry, seconds):
                playItems(entry, resumeFrom: seconds)
                Button { router.play(entry, resumeFrom: 0, next: next, exactStart: true) } label: { Label("Start Over", systemImage: "backward.end") }
            case .get:
                if app.canGet {
                    Button { Task { await get() } } label: { Label("Get Episode", systemImage: "icloud.and.arrow.down") }
                }
            case let .downloading(transfer):
                if !app.isKidsActive {
                    Button(role: .destructive) { Task { await router.cancelTransfer(transfer.id, app: app) } } label: {
                        Label("Cancel Download", systemImage: "xmark")
                    }
                }
            case .failed:
                EmptyView()
            }
            MarkWatchedItems(episode: EpisodeKey(tmdbID: model.item.tmdbID, season: season, episode: episode), watched: watched, app: app)
            if app.canGet {
                Divider()
                Button { openVersions() } label: {
                    Label(owned.isEmpty ? "Choose a Version…" : "Choose Another Version…", systemImage: "square.stack.3d.up")
                }
            }
            let choices = model.playChoices(season: season, episode: episode)
            if choices.count > 1 {
                Section("Play from") {
                    ForEach(choices, id: \.entry.id) { choice in
                        Button { router.play(choice.entry, resumeFrom: app.library.resumeSeconds(for: choice.entry), next: next) } label: {
                            Label(choice.sourceName, systemImage: choice.entry.id == Self.entryID(action) ? "checkmark" : "play")
                        }
                    }
                }
            }
            if owned.filter(\.isPutio).count > 1 {
                Section("In put.io") {
                    ForEach(owned.filter(\.isPutio)) { entry in
                        Button { router.play(entry, resumeFrom: app.library.resumeSeconds(forTitleOf: entry), next: next) } label: {
                            Label(Self.versionLabel(entry), systemImage: "play")
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle").font(.system(size: compact ? 22 : 26, weight: .light))
                .frame(width: compact ? 30 : 34, height: 34)
        }
        .accessibilityLabel("More for episode \(episode)")
    }

    /// The file Play or Resume would play, if the episode is in a source.
    private static func entryID(_ action: TitleAction) -> Int64? {
        switch action {
        case let .play(entry), let .resume(entry, _): entry.id
        default: nil
        }
    }

    @ViewBuilder private func playItems(_ entry: LibraryEntry, resumeFrom: Int) -> some View {
        if app.downloads.finished.contains(where: { $0.fileID == entry.id }) {
            Button { router.play(entry, resumeFrom: resumeFrom, next: next, source: .device) } label: {
                Label("Play from This Device", systemImage: "arrow.down.circle")
            }
        }
        if entry.isPutio {
            Button { router.play(entry, resumeFrom: resumeFrom, next: next, source: .stream) } label: {
                Label("Stream from put.io", systemImage: "icloud")
            }
            if compact { downloadItem(entry) }
        }
    }

    @ViewBuilder private func downloadItem(_ entry: LibraryEntry) -> some View {
        // One download per title: another copy of the episode may be the one on the device.
        let record = app.downloads.shown(for: entry)
        switch record?.state {
        case .done? where record?.fileID != entry.id:
            Button {} label: { Label("Already on This Device", systemImage: "checkmark.circle") }
                .disabled(true)
        case .done?:
            Button(role: .destructive) { Task { await downloader.remove(fileID: entry.id) } } label: {
                Label("Remove Download", systemImage: "trash")
            }
        case .downloading?, .queued?, .preparing?, .converting?, .waitingForConnection?, .paused?:
            if let record { DownloadPauseItem(record: record) }
            Button(role: .destructive) { Task { if let record { await downloader.cancel(fileID: record.fileID) } } } label: {
                Label("Cancel Download", systemImage: "xmark.circle")
            }
        default:
            Button { Task { await downloader.start(entry) } } label: {
                Label("Download to This Device", systemImage: "arrow.down.to.line")
            }
            .disabled(!OfflineDownloader.isSupported)
        }
    }

    private var owned: [LibraryEntry] {
        app.library.matching(tmdbID: model.item.tmdbID, season: season, episode: episode)
    }

    /// "1080p · 2.1 GB" from the file name and size, else the file name.
    static func versionLabel(_ entry: LibraryEntry) -> String {
        let resolution = ReleaseNameParser.parse(entry.file.name).resolution
        let parts = [resolution == .unknown ? nil : resolution.label, entry.file.size.map { Format.bytes($0) }].compactMap { $0 }
        return parts.isEmpty ? entry.file.name : parts.joined(separator: " · ")
    }

    private func get() async {
        guard app.settings.oneTapGet, let query = model.query(season: season, episode: episode) else {
            openVersions()
            return
        }
        finding = true
        defer { finding = false }
        let target = model.target(season: season, episode: episode)
        switch await app.smartGet(query, target: target, seasonEpisodes: model.episodeCount(season: season)) {
        case .sent: break
        case let .noMatch(reason): openVersions(note: reason.message)
        case let .seasonOffer(offer): router.seasonQuestion = SeasonQuestion(offer: offer, query: query, target: target)
        case .failed where app.transfers.room.presentRefusal(for: target): break
        case let .failed(error): openVersions(note: error.getMessage)
        case let .already(already): router.toast = already.userMessage
        }
    }

    private func iconButton(_ symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: compact ? 26 : 30, weight: .light)) }
            .buttonStyle(.lift)
            .accessibilityLabel(label)
    }

    private func openVersions(note: String? = nil) {
        guard let query = model.query(season: season, episode: episode) else {
            router.toast = model.queryUnavailableMessage
            return
        }
        router.versions = VersionsRequest(query: query, target: model.target(season: season, episode: episode),
                                          playNow: app.library.matching(tmdbID: model.item.tmdbID, season: season, episode: episode),
                                          note: note)
    }
}

/// Long-press on Play: choose the downloaded copy or streaming, whatever the default is.
private struct PlaySourceMenu: ViewModifier {
    let entry: LibraryEntry
    let resumeFrom: Int
    let next: NextEpisode?
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router

    func body(content: Content) -> some View {
        let downloaded = app.downloads.finished.contains { $0.fileID == entry.id }
        content.contextMenu {
            if downloaded {
                Button { router.play(entry, resumeFrom: resumeFrom, next: next, source: .device) } label: {
                    Label("Play from This Device", systemImage: "arrow.down.circle")
                }
            }
            if entry.isPutio {
                Button { router.play(entry, resumeFrom: resumeFrom, next: next, source: .stream) } label: {
                    Label("Stream from put.io", systemImage: "icloud")
                }
            }
            if resumeFrom > 0 {
                Button { router.play(entry, resumeFrom: 0, next: next, exactStart: true) } label: { Label("Start Over", systemImage: "backward.end") }
            }
        }
    }
}

extension View {
    func playSourceMenu(entry: LibraryEntry, resumeFrom: Int, next: NextEpisode? = nil) -> some View {
        modifier(PlaySourceMenu(entry: entry, resumeFrom: resumeFrom, next: next))
    }
}

extension Router {
    /// Cancels a transfer at put.io; when put.io didn't take it, the transfer stays and the toast says so (it used
    /// to fail without a word, and the ring kept turning).
    func cancelTransfer(_ id: Int64, app: AppModel) async {
        guard !app.isKidsActive else { return }
        do {
            try await app.transfers.cancel(id)
        } catch {
            withAnimation { toast = "Couldn't cancel this transfer. Check your connection and try again." }
        }
    }
}

/// A title that's in none of the libraries, where Get & Watch would be when Get isn't offered.
struct NotInLibraryLabel: View {
    var body: some View {
        Label("Not in your library", systemImage: "tray")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white.opacity(0.6))
            .padding(.horizontal, 18).padding(.vertical, 11)
            .glassRounded(22)
            .accessibilityIdentifier("not-in-library")
    }
}
