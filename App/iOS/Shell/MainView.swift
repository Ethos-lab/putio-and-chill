import AMDBCore
import AMDBKit
import SwiftUI

struct MainView: View {
    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// iPhone Duo: the tabs go in a rail down this side instead of the bottom or top bar.
    @Environment(\.sideRailEdge) private var railEdge
    @Environment(OfflineDownloader.self) private var downloader
    @State private var visited: Set<AppTab> = [.home]
    /// The safe area's insets (on iPhone Duo, the status bar's strip on the rail's side).
    @State private var safeInsets = EdgeInsets()
    /// iPhone Duo: the status bar's column on each side (the screen's top corners).
    @State private var statusColumn = StatusColumn()
    /// The top tab bar's width (with whatever pills it shows) and the space it's centered in: whether the bar reaches
    /// a pushed page's back button (`backUnderBar`).
    @State private var barWidth: CGFloat = 0
    @State private var barSpace: CGFloat = 0
    @State private var backUnderBar = false
    @State private var liveActivities = LiveActivityManager()
    /// The saved library and the tracked transfers have been read: a play link can be looked up. Before that (a
    /// widget tap that cold-launches the app) the link waits for them instead of being dropped.
    @State private var linksResolvable = false

    var body: some View {
        @Bindable var router = router
        ZStack(alignment: sizeClass == .compact ? .bottom : .top) {
            ForEach(AppTab.allCases) { tab in
                if visited.contains(tab) {
                    TabStack(tab: tab, path: path(for: tab, router: $router), railClearance: railClearance,
                             backButtonDrop: backUnderBar ? Metrics.tabBarInset(sizeClass) : 0)
                        .opacity(router.tab == tab ? 1 : 0)
                        .allowsHitTesting(router.tab == tab)
                        .accessibilityHidden(router.tab != tab)
                }
            }
            if railEdge != nil {
                // The side rail instead (an overlay, below).
            } else if sizeClass == .compact {
                PhoneTabBar().ignoresSafeArea(.keyboard)
            } else {
                GlassTabBar()
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barWidth = $0 }
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .ignoresSafeArea(.keyboard)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { barSpace = $0 }
        .onChange(of: barLayout, initial: true) { _, layout in backUnderBar = Self.backUnderBar(layout, was: backUnderBar) }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { safeInsets = $0 }
        .background { if railEdge != nil { StatusColumnReader(column: $statusColumn) } }
        .overlay { if let railEdge { rail(on: railEdge) } }
        .overlay(alignment: .topTrailing) {
            // iPhone: Settings and status at the top right of the main pages (not over Search's field or pushed pages).
            // iPhone Duo: they're in the side rail.
            if railEdge == nil, sizeClass == .compact, router.tab != .search,
               path(for: router.tab, router: $router).wrappedValue.isEmpty {
                PhoneStatusButtons().padding(.trailing, 16).padding(.top, 4)
            }
        }
        // A Kids profile: no transfers (they're the account's, and Kids gets nothing).
        .overlay(alignment: .top) { if !app.isKidsActive { ReadyBanner() } }
        .overlay {
            if let prompt = router.resumePrompt {
                ResumePrompt(request: prompt) { choice in
                    router.resumePrompt = nil
                    if let choice {
                        launch(prompt, from: choice)
                    } else {
                        router.player = nil
                        // The next episode (autoplay) isn't starting after all: the one finished is asked about now.
                        PlayerCoordinator.askHeld(app: app, router: router)
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: router.resumePrompt?.id)
        .onChange(of: router.player?.id) { _, _ in
            guard let request = router.player, PlayerCoordinator.current?.request.id != request.id else { return }
            Task { await open(request) }
        }
        .onChange(of: router.tab, initial: true) { _, tab in visited.insert(tab) }
        .sheet(item: $router.versions, onDismiss: {
            // The next episode's versions (from the player) closed without playing one: the episode finished is asked
            // about now.
            PlayerCoordinator.askHeld(app: app, router: router)
        }) { request in
            // A Kids profile never searches releases, however the sheet was asked for.
            if app.isKidsActive { KidsUnavailableView() } else { VersionsSheet(request: request) }
        }
        .seasonQuestion($router.seasonQuestion) { asked, note in
            router.versions = VersionsRequest(query: asked.query, target: asked.target, playNow: [], note: note)
        }
        .sheet(item: $router.fixMatch) { request in
            // Fix Match searches the whole catalog: not in a Kids profile.
            if app.isKidsActive { KidsUnavailableView() } else { FixMatchSheet(request: request) }
        }
        .sheet(item: $router.ratingPrompt) { RatingCard(prompt: $0) }
        .task(id: router.ratingWaiting?.id) { await showWaitingRating() }
        // In a Kids profile Settings (and sign-out, the media servers, Profiles in it) is behind the parent PIN.
        .sheet(isPresented: $router.showSettings) { KidsPinGate(closesWhenKidsStarts: true) { SettingsView() } }
        .sheet(item: $router.addSource) { sheet in
            // Adding a server (Plex opens plex.tv) changes the whole account: the PIN too.
            KidsPinGate(closesWhenKidsStarts: true) {
                switch sheet {
                case .jellyfin: AddJellyfinView()
                case .plex: AddPlexView()
                case .webdav: AddWebDAVView()
                }
            }
        }
        .addFolderFlow(isPresented: $router.addingFolder)
        .fullScreenCover(isPresented: $router.showSurprise) { SurprisePage() }
        .fullScreenCover(isPresented: $router.showBlast) { SurprisePage(mode: .blast) }
        // Leaving a Kids profile, and managing profiles from inside one, is behind the parent PIN.
        .fullScreenCover(isPresented: $router.showProfiles) {
            KidsPinGate {
                ProfilePicker(finish: { router.showProfiles = false }, close: { router.showProfiles = false })
            }
        }
        .task {
            KeyNav.shared.router = router
            KeyNav.shared.app = app
            wireEvents()
            // The saved library first, so Home and Library fill instantly; put.io is checked afterwards.
            await app.library.loadCached()
            Task {
                // The profile first (its positions and lists), then positions saved on other devices since last
                // time, without waiting for a library update. Applying the main profile already started that check.
                await app.startProfiles()
                DemoMode.seedRatings(app)
                await app.refreshContinueWatching(minInterval: 30)
            }
            await app.myList.load()
            await app.downloads.load()
            downloader.restore()
            DemoMode.apply(to: router)
            #if DEBUG
            if DemoMode.screen == "download-url" { await downloadAndPlayDemoFile() }
            if DemoMode.screen == "download-file" { await downloadDemoFile() }
            if DemoMode.screen == "download-queue" { await downloadDemoQueue() }
            #endif
            openPendingLink()
            await app.transfers.restore()
            // A play link that arrived before the library and transfers were read is tried again now.
            linksResolvable = true
            openPendingLink()
            // Before the library update, so it reads the merged folders.
            await mergeOldFolders()
            await app.refreshLibraryIfDue()
            await runAutoClean()
            await app.episodeAlerts.load()
            await EpisodeAlertScheduler.reschedule(app)
            await WidgetPublisher.publish(app)
        }
        .task {
            // While the app is open, update the library whenever the chosen interval has passed.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if UIApplication.shared.applicationState == .active { await app.refreshLibraryIfDue() }
            }
        }
        // A Kids profile shows no transfers on the Lock Screen either; they come back with another profile.
        .onChange(of: app.transfers.tracked) { _, tracked in liveActivities.sync(app.isKidsActive ? [] : tracked) }
        // put.io connected later (from Settings): its profiles start then.
        .onChange(of: app.putio != nil) { _, connected in
            if connected { Task { await app.startProfiles() } }
        }
        // Also when only a position changed (e.g. watched further on another device), or an Up Next card did.
        .onChange(of: WidgetPublisher.signature(app)) { _, _ in
            Task { await WidgetPublisher.publish(app) }
        }
        // A show's episode was just watched (here or elsewhere): what comes next, from TMDB, for its Up Next card.
        .task(id: app.library.upNextToFind()) { await app.findUpNext() }
        // Downloads saved by earlier builds pick up what the library now knows (e.g. a season-pack episode's number).
        .onChange(of: app.library.lastUpdated) { _, _ in Task { await app.downloads.adopt(app.library.entries) } }
        // Siri and Spotlight know your put.io and My List titles.
        .onChange(of: app.library.entries.count + app.myList.items.count) { _, _ in
            SpotlightIndexer.index(app)
        }
        // Into or out of a Kids profile: Siri, Spotlight, the widget and Live Activities follow what it may see.
        .onChange(of: app.isKidsActive) { _, kids in
            SpotlightIndexer.index(app)
            Task { await WidgetPublisher.publish(app) }
            liveActivities.sync(kids ? [] : app.transfers.tracked)
            Task { await EpisodeAlertScheduler.reschedule(app) }
        }
        .onOpenURL { url in open(DeepLink(url: url)) }
        // Links that came while Who's watching? was up open once a profile is picked.
        .onChange(of: pickerUp) { _, up in if !up { openPendingLink() } }
        // Controls (Control Center, Action button) leave the screen to open in the App Group.
        .onReceive(NotificationCenter.default.publisher(for: PendingLink.notification)) { _ in openPendingLink() }
        // IMDb's watchlist and watch history are read again every 15 minutes while the app is open.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: AppModel.imdbSyncEvery)
                await app.syncIMDb()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            app.appWillLeave { BackgroundSave.run($0, $1) }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            openPendingLink()
            if app.reloadSyncedTokens() { Task { await app.imdbWatchlist.load(force: true) } }
            // IMDb's watchlist and watch history, when they're 15 minutes old.
            Task { await app.syncIMDb() }
            // Profiles that couldn't start (put.io unreachable at launch) start now; once they have, put.io's are read
            // again (at most once a minute), for changes made on other devices.
            Task {
                await app.startProfiles()
                await app.refreshProfiles()
            }
            // Watched on another device meanwhile: Continue Watching shows it now, not at the next library update.
            Task { await app.refreshContinueWatching() }
            // Saved to or removed from My List on another device.
            Task { await app.myList.sync() }
            // Latest Movies / Shows (MyMoviz) are fetched every time the app opens.
            Task { await app.refreshLatestFeed(force: true) }
            // New-episode alerts follow TMDB's schedule, which changes: plan them again.
            Task { await EpisodeAlertScheduler.reschedule(app) }
        }
        // Not over Who's watching?: it waits for the pick. Never in a Kids profile (it lists the account's files).
        .sheet(item: Binding(get: { pickerUp || app.isKidsActive ? nil : router.cleanupReview.map(CleanupList.init) },
                             set: { if $0 == nil { router.cleanupReview = nil } })) { list in
            AutoCleanReview(entries: list.entries) {
                router.cleanupReview = nil
                var settings = app.settings
                settings.autoCleanConfirmed = true
                app.updateSettings(settings)
                Task { await clean(list.entries) }
            } onSkip: { router.cleanupReview = nil }
        }
        .nowOnTV(clearsTabBar: sizeClass == .compact && railEdge == nil)
        .overlay(alignment: .bottom) {
            if let toast = router.toast {
                Text(toast).font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).padding(.vertical, 12).glassCapsule()
                    .padding(.bottom, sizeClass == .compact && railEdge == nil ? 96 : 40)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: toast) {
                        // Longer messages (the folder merge) stay up long enough to read.
                        try? await Task.sleep(for: .seconds(max(4, Double(toast.count) / 18)))
                        withAnimation { router.toast = nil }
                    }
            }
        }
    }

    /// The side rail's strip: the safe-area inset on that edge (where the system draws the status bar).
    private func strip(_ edge: HorizontalEdge) -> CGFloat {
        edge == .leading ? safeInsets.leading : safeInsets.trailing
    }

    /// What the rail's space needs beyond the strip, should the strip be narrower; tab content keeps clear of that.
    private var railClearance: (edge: HorizontalEdge, width: CGFloat)? {
        guard let railEdge else { return nil }
        return (railEdge, statusColumn.space(railEdge, strip: strip(railEdge)) - strip(railEdge))
    }

    /// Where the centered top bar's leading end is (regular width, no rail), as wide as it is now (an update or a
    /// transfer pill widens it); nil with no top bar.
    private var barLayout: CGFloat? {
        guard railEdge == nil, sizeClass != .compact, barWidth > 0 else { return nil }
        return (barSpace - barWidth) / 2
    }

    /// In a narrow window (the open iPhone Duo held upright, an iPad mini with an update and a transfer showing) the
    /// centered top bar reaches the back button pushed pages put at their top left: then that button moves down below
    /// the bar (the pages don't move). On when the bar starts within 8 pt of the button's visible edge, off again only once it's 16 pt clear,
    /// so it doesn't flip back and forth at the line.
    static func backUnderBar(_ barLeading: CGFloat?, was: Bool) -> Bool {
        guard let barLeading else { return false }
        let edge = BackButton.visibleReach
        return was ? barLeading < edge + 16 : barLeading < edge + 8
    }

    /// Where the rail's space starts below the top of the safe area: under the status bar's column.
    private func railTop(_ edge: HorizontalEdge) -> CGFloat {
        max(0, statusColumn.bottom(edge) - safeInsets.top)
    }

    /// iPhone Duo: the rail centered in the status bar's strip, at its bottom (clear of the time and status icons at
    /// the top), above the home indicator.
    private func rail(on edge: HorizontalEdge) -> some View {
        let column = statusColumn.space(edge, strip: strip(edge))
        return SideRail()
            .frame(width: column)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .leading ? .bottomLeading : .bottomTrailing)
            // Into the strip: the overlay itself stays within the safe area.
            .padding(edge == .leading ? .leading : .trailing, -strip(edge))
            // Never up into the status bar: the rail gets only the height below it (and fits itself to that).
            .padding(.top, railTop(edge))
            .padding(.bottom, 4)
            .ignoresSafeArea(.keyboard)
    }

    private func path(for tab: AppTab, router: Bindable<Router>) -> Binding<[Route]> {
        switch tab {
        case .home: router.homePath
        case .movies: router.moviesPath
        case .tv: router.tvPath
        case .search: router.searchPath
        case .upcoming: router.upcomingPath
        case .library: router.libraryPath
        }
    }

    private func openPendingLink() {
        if let url = PendingLink.take() { open(DeepLink(url: url)) }
    }

    /// Who's watching? is up (the app asks, or it was opened from the avatar), or "Getting your profiles…" before it.
    private var pickerUp: Bool { Self.pickerUp(router: router, app: app) }

    private static func pickerUp(router: Router, app: AppModel) -> Bool {
        router.picking || router.showProfiles || app.needsPicker || app.showsProfilesLoading
    }

    /// "How was it?" asked while something else was presented over the app: shown once that has closed (and no player
    /// is open), to the profile it was asked for.
    private func showWaitingRating() async {
        while !Task.isCancelled, let waiting = router.ratingWaiting {
            guard RatingAsk.isStillFor(askedFor: waiting.profile, active: app.profiles.activeID) else {
                router.ratingWaiting = nil
                return
            }
            if PlayerCoordinator.canShowRatingNow(app: app, router: router) {
                router.ratingWaiting = nil
                // Turned off in Settings, or rated, while it waited: not asked.
                if app.shouldAskToRate(key: waiting.key) { router.ratingPrompt = waiting }
                return
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
    }

    /// Widget / Live Activity / Siri links.
    private func open(_ link: DeepLink?) {
        // Nothing opens over Who's watching?: a video would play as whoever was applied. The link waits for the pick.
        if let link, pickerUp {
            PendingLink.set(link.url.absoluteString)
            return
        }
        switch link {
        case let .play(fileID)? where app.isKidsActive:
            // A Kids profile plays a link only to a file whose title it may see; one whose rating isn't known yet
            // opens the title's page (which waits for it), and anything else says it isn't available.
            let entry = app.library.entries.first { $0.id == fileID }
            let ref = TitleRef(entry?.match)
            if let entry, app.kidsAccess(ref) == .allowed {
                router.play(entry, resumeFrom: app.library.resumeSeconds(for: entry))
            } else if let ref, app.kidsAccess(ref) == .checking, let match = entry?.match {
                router.tab = .home
                router.open(CatalogItem(tmdbID: ref.tmdbID, mediaType: ref.kind, title: match.title))
            } else if entry == nil, !linksResolvable {
                PendingLink.set(DeepLink.play(fileID: fileID).url.absoluteString)
            } else {
                withAnimation { router.toast = "Not available in this profile" }
            }
        case let .play(fileID)?:
            if let entry = app.library.entries.first(where: { $0.id == fileID }) {
                router.play(entry, resumeFrom: app.library.resumeSeconds(for: entry))
            } else if let transfer = app.transfers.tracked.first(where: { $0.playableFile?.id == fileID }) {
                router.play(transfer)
            } else if !linksResolvable {
                // Not known yet because nothing has been read: it waits for the library (see the first task).
                PendingLink.set(DeepLink.play(fileID: fileID).url.absoluteString)
            }
        case let .title(tmdbID, kind)?:
            router.tab = .home
            router.open(CatalogItem(tmdbID: tmdbID, mediaType: kind, title: ""))
        case .library?:
            router.tab = .library
        case .surprise?:
            router.showSurprise = true
        case nil:
            break
        }
    }

    /// The one-time move of AMDB/Movies and AMDB/TV into Movies and TV Series; says what it did.
    private func mergeOldFolders() async {
        guard let message = await app.mergeOldFoldersIfNeeded()?.message else { return }
        withAnimation { router.toast = message }
    }

    /// Opt-in auto-clean: the first time, show the list; afterwards delete silently and say so.
    private func runAutoClean() async {
        let due = await app.autoCleanCandidates(olderThanDays: app.settings.autoCleanDays)
        guard !due.isEmpty else { return }
        if app.settings.autoCleanConfirmed { await clean(due) } else { router.cleanupReview = due }
    }

    private func clean(_ entries: [LibraryEntry]) async {
        do {
            try await app.library.delete(entries)
            withAnimation { router.toast = "Cleaned up \(entries.count) finished movie\(entries.count == 1 ? "" : "s")" }
        } catch {
            withAnimation { router.toast = "Couldn't clean up put.io right now" }
        }
    }

    /// Plays a request: first asks put.io where it was left (it may have been watched on another device since), briefly,
    /// then offers to resume from the newest position, or starts.
    private func open(_ request: PlayerRequest) async {
        // The last check before anything plays: a Kids profile plays only a title rated for the child's age (never an
        // unmatched file), however it was asked for.
        if app.isKidsActive, app.kidsAccess(request.played.map { TitleRef(tmdbID: $0.tmdbID, kind: $0.kind) }) != .allowed {
            router.player = nil
            withAnimation { router.toast = "Not available in this profile" }
            return
        }
        var request = request
        if !request.exactStart {
            // Another copy of the title watched more recently (switching versions): from where that one was left.
            let match = request.played.map {
                LibraryMatch(tmdbID: $0.tmdbID, mediaType: $0.kind, season: request.season, episode: request.episode, confidence: 1)
            }
            let fresh = await app.library.freshResumeSeconds(forTitleOf: LibraryEntry(file: request.file, match: match, folderName: nil))
            // Closed or replaced while put.io was asked.
            guard router.player?.id == request.id, PlayerCoordinator.current?.request.id != request.id else { return }
            request.resumeFrom = fresh
        }
        if request.resumeFrom > 30 { router.resumePrompt = request } else { launch(request, from: 0) }
    }

    private func launch(_ request: PlayerRequest, from seconds: Int) {
        if let played = request.played { Task { await app.notePlayed(played) } }
        let useDownload = switch request.source {
        case .device: true
        case .stream: false
        case .automatic: app.settings.preferDownloads
        }
        let localURL = useDownload ? downloader.localURL(fileID: request.file.id) : nil
        // A finished download whose files were deleted outside the app: shown as removed from now on (it streams).
        if useDownload, localURL == nil, case .done? = app.downloads.record(fileID: request.file.id)?.state {
            Task { await downloader.checkFiles() }
        }
        // "Play from This Device" never falls back to streaming: offline that can only fail.
        if request.source == .device, localURL == nil {
            router.player = nil
            withAnimation { router.toast = "Removed from this device. Stream it, or download it again." }
            PlayerCoordinator.askHeld(app: app, router: router)
            return
        }
        PlayerPresenter.present(request, from: seconds, app: app, router: router, localURL: localURL)
    }

    #if DEBUG
    /// `-demoScreen download-url -demoPlayURL <url>`: downloads the test video for offline viewing (the original file,
    /// for a video Apple's player can't play), then plays the downloaded copy.
    private func downloadAndPlayDemoFile() async {
        guard let file = DemoMode.playFile else { return }
        router.tab = .library
        router.libraryPath = [.downloads]
        await downloader.start(LibraryEntry(file: file, match: nil, folderName: nil))
        for _ in 0..<120 {
            if case .done? = app.downloads.record(fileID: file.id)?.state { break }
            try? await Task.sleep(for: .seconds(1))
        }
        try? await Task.sleep(for: .seconds(2))
        var request = PlayerRequest(entry: LibraryEntry(file: file, match: nil, folderName: nil), title: file.name, resumeFrom: 0,
                                    played: nil, next: nil, exactStart: true)
        request.source = .device
        router.player = request
    }

    /// `-demoScreen download-file -demoPlayURL <url>`: Downloads, with the test video downloading (from scratch: what
    /// an earlier run remembered about it is forgotten). With `-demoStreamFails` it falls back to the original file.
    private func downloadDemoFile() async {
        guard let file = DemoMode.playFile else { return }
        app.playbackEngines.forget(fileID: file.id)
        OriginalFileDownloader.removeResumeData(file.id)
        router.tab = .library
        router.libraryPath = [.downloads]
        await downloader.start(LibraryEntry(file: file, match: nil, folderName: nil))
    }

    /// `-demoScreen download-queue -demoPlayURL <url>` (best with `-demoSlowDownloads`): Downloads, with five files
    /// asked for at once: three download, two wait their turn.
    private func downloadDemoQueue() async {
        router.tab = .library
        router.libraryPath = [.downloads]
        for id in DemoMode.queueFileIDs {
            // From scratch: what earlier runs remembered (the built-in player, a stopped download) is forgotten.
            app.playbackEngines.forget(fileID: id)
            OriginalFileDownloader.removeResumeData(id)
            guard let file = try? await app.putio?.file(id: id) else { continue }
            await downloader.start(LibraryEntry(file: file, match: nil, folderName: nil))
        }
    }
    #endif

    private func wireEvents() {
        app.library.onUpdated = { [router, app] change in
            // The very first fetch isn't news, nor files leaving because the library reads fewer folders now;
            // later ones say what changed.
            guard change.added != app.library.entries.count, !change.rescoped else { return }
            let message: String? = switch (change.added, change.removed) {
            case (0, 0): nil
            case let (added, 0): "Library updated · \(added) new"
            case let (0, removed): "Library updated · \(removed) removed"
            case let (added, removed): "Library updated · \(added) new, \(removed) removed"
            }
            if let message { withAnimation { router.toast = message } }
        }
        app.transfers.onEvent = { [router, app] event in
            let active = UIApplication.shared.applicationState == .active
            switch event {
            case let .ready(transfer):
                if active, router.activeTitle == transfer.pending.tmdbID, app.settings.autoPlayCountdown,
                   !Self.pickerUp(router: router, app: app) {
                    router.countdown = transfer
                } else {
                    withAnimation(.snappy) { router.banner = .ready(transfer) }
                }
                // Not on the Lock Screen while a Kids profile is in (the transfer is someone else's).
                if !active, !app.isKidsActive { Notifier.ready(transfer) }
            case let .failed(transfer):
                withAnimation(.snappy) { router.banner = .failed(transfer) }
            case let .madeRoom(made):
                withAnimation { router.toast = made.message }
            case .replaced:
                withAnimation { router.toast = "Replaced the old version. It's in put.io's Trash." }
            }
        }
    }
}

private struct TabStack: View {
    let tab: AppTab
    @Binding var path: [Route]
    /// iPhone Duo: the side rail's edge and how far past the safe area it reaches; nil with the bottom or top bar.
    let railClearance: (edge: HorizontalEdge, width: CGFloat)?
    /// How far pushed pages' back button moves down, below the top bar, when the bar would cover it (`backUnderBar`).
    let backButtonDrop: CGFloat
    @Environment(AppModel.self) private var app
    @Environment(\.horizontalSizeClass) private var sizeClass

    var body: some View {
        NavigationStack(path: $path) {
            root
                // Keeps content clear of the floating tab bar; full-bleed screens ignore it on purpose.
                .safeAreaInset(edge: sizeClass == .compact ? .bottom : .top, spacing: 0) {
                    Color.clear.frame(height: railClearance == nil ? Metrics.tabBarInset(sizeClass) : 0)
                }
                // iPhone Duo: clear of the side rail where it reaches past the status bar's strip. Always applied
                // (0 everywhere else) so the root keeps its identity, and its state, as the rail comes and goes
                // (the open Duo turned upright and back).
                .safeAreaPadding(railInsets)
                .navigationDestination(for: Route.self) { route in destination(route) }
        }
        // On the stack, not in the destinations: pages already pushed follow it too.
        .environment(\.backButtonDrop, backButtonDrop)
        .environment(\.keyNavTab, tab)
    }

    private var railInsets: EdgeInsets {
        guard let railClearance else { return EdgeInsets() }
        return railClearance.edge == .leading ? EdgeInsets(top: 0, leading: railClearance.width, bottom: 0, trailing: 0)
            : EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: railClearance.width)
    }

    @ViewBuilder private func destination(_ route: Route) -> some View {
        switch route {
        case let .title(item): TitleView(item: item)
        case let .episode(item, key): TitleView(item: item, focus: key)
        case let .chart(chart): ChartPage(chart: chart)
        case let .person(id): PersonPage(personID: id)
        case let .collection(id): CollectionPage(collectionID: id)
        case .myList: MyListPage()
        // put.io screens: a sign-in page instead without put.io (signed out on one of them, or only a
        // Jellyfin server connected).
        case .downloads where app.putio == nil, .files where app.putio == nil, .trash where app.putio == nil:
            SignInPage(title: "put.io", message: "Sign in with put.io to browse and manage your files, its Trash and your downloads.")
        case .downloads: DownloadsPage()
        // A Kids profile sees no files by name, only titles rated for the child's age.
        case .files where app.isKidsActive, .trash where app.isKidsActive: KidsUnavailableView().modifier(KidsGateChrome())
        case let .files(folder): FilesPage(folder: folder)
        case .trash: TrashPage()
        case .imdbWatchlist: IMDbWatchlistPage()
        case let .mdbLists(kind): MDBListsPage(kind: kind)
        case let .mdbChart(chart, kind): MDBChartPage(chart: chart, kind: kind)
        case let .mdbList(list): MDBListPage(list: list)
        }
    }

    @ViewBuilder private var root: some View {
        switch tab {
        case .home: HomeView()
        case .movies: BrowseView(kind: .movie)
        case .tv: BrowseView(kind: .tv)
        case .search: SearchView()
        case .upcoming: ComingUpView()
        case .library: LibraryView()
        }
    }
}

/// iPhone Duo: measures the status bar's column from a view behind the tabs that ignores the safe area.
private struct StatusColumnReader: View {
    @Binding var column: StatusColumn

    var body: some View {
        Color.clear
            .ignoresSafeArea()
            .onGeometryChange(for: StatusColumn.self) { StatusColumn.measure($0) } action: { column = $0 }
    }
}

private struct CleanupList: Identifiable {
    let entries: [LibraryEntry]
    var id: String { entries.map { String($0.id) }.joined(separator: ",") }
}
