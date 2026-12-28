import AMDBCore
import AMDBKit
import SwiftUI

/// Signed out: the put.io code screen (or add a Jellyfin, Plex or WebDAV server). Signed in to any source: tabs across the
/// top, each with its own navigation.
struct TVRootView: View {
    /// Height of the collapsed sidebar (the pill at the top left).
    static let sidebarInset: CGFloat = 90

    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    @State private var username: String?
    /// Who's at the top of the sidebar: the put.io account, or the first other source (Jellyfin, Plex) without put.io.
    private var accountName: String {
        if app.putio == nil { return app.registry.servers.first?.userName ?? app.registry.plexAccount?.username ?? "Media Servers" }
        return username ?? "Account"
    }

    /// The welcome flow was finished on this TV.
    @AppStorage("amdb.tv.welcomed") private var welcomed = false
    /// The demo's welcome (`-demoOnboarding`) was finished in this launch.
    @State private var demoWelcomeDone = false
    /// Whether a library was there when the app started: a TV that had one before this version never sees the welcome.
    @MainActor private static var signedInAtLaunch: Bool?

    /// A profile was picked in the launch picker and the switch is under way.
    @State private var switchingHere = false
    /// A Top Shelf link that came while Who's watching? was up: opened after the pick.
    @State private var parkedLink: DeepLink?

    /// Who's watching? at launch, over the tabs (which keep loading behind it); links wait for the pick while it's up
    /// (the sidebar's Switch Profile page is a page like any other: links open over it). Before put.io's profiles are read
    /// `needsPicker` goes by this TV's copies (shown once "Getting your profiles…" is done), so Top Shelf links don't open
    /// as whoever watched last.
    private var launchPicker: Bool { router.picking || app.needsPicker }

    /// What's up over the tabs at launch: "Getting your profiles…" while put.io's profiles are read (`showsProfilesLoading`;
    /// "Couldn't load your profiles." when they can't be), then Who's watching?.
    private var launchCover: Bool { launchPicker || app.showsProfilesLoading }


    private var showsWelcome: Bool {
        if Self.signedInAtLaunch == nil { Self.signedInAtLaunch = app.isSignedIn }
        if DemoMode.showsOnboarding { return !demoWelcomeDone }
        if !app.isSignedIn { return true }
        return !welcomed && Self.signedInAtLaunch == false
    }

    var body: some View {
        @Bindable var router = router
        Group {
            // First launch (or no library): the welcome flow; then the app.
            if showsWelcome {
                TVWelcomeFlow(finish: {
                    welcomed = true
                    demoWelcomeDone = true
                })
            } else {
                ZStack {
                    tabs
                        // Behind Who's watching? nothing takes focus (Left from the first avatar would reach the sidebar).
                        .disabled(launchCover)
                        .accessibilityHidden(launchCover)
                    if launchPicker && !app.showsProfilesLoading {
                        TVProfilePicker(asks: true, finish: {
                            switchingHere = false
                            // Still needed (the profile picked went away meanwhile): it stays.
                            guard !app.needsPicker else { return }
                            router.picking = false
                        }, switching: {
                            switchingHere = true
                            // A "How was it?" waiting behind Who's watching? was asked of whoever watched before.
                            router.ratingWaiting = nil
                            // Up until the switch is done, also when picked before put.io's profiles were read.
                            router.picking = true
                        })
                        .transition(.opacity)
                        .zIndex(1)
                    }
                    // When the profiles can't be read, "Continue as Guest" opens the app as Guest.
                    if app.showsProfilesLoading {
                        TVProfilesLoadingView(continueAsGuest: { Task { await app.continueAsGuest() } })
                            .transition(.opacity)
                            .zIndex(2)
                    }
                }
                // Not `withAnimation` where `picking` changes (see RootView on iPhone and iPad): a change to `picking`
                // right after `switchingHere` changed was sometimes never shown.
                .animation(.easeInOut(duration: 0.35), value: router.picking)
                .animation(.easeInOut(duration: 0.35), value: app.showsProfilesLoading)
                .onChange(of: app.needsPicker, initial: true) { _, needed in
                    // Shown until the switch is done (needsPicker turns false as soon as it starts).
                    if needed {
                        router.picking = true
                    } else if !switchingHere {
                        // Picked on the Switch Profile page, which was on screen under this one.
                        router.picking = false
                    }
                }
                .onChange(of: app.profiles.isEnabled) { _, enabled in
                    guard !enabled else { return }
                    router.picking = false
                    // Signed out of put.io on the Switch Profile page: it's gone from the sidebar.
                    if router.tab == .profiles { router.tab = .home }
                }
                // Links that came while Who's watching? was up open once a profile is picked.
                .onChange(of: launchCover) { _, up in
                    if !up, let link = parkedLink {
                        parkedLink = nil
                        Task { await open(link) }
                    }
                }
            }
        }
        .preferredColorScheme(.dark)
        // Leaving the app: make sure the Top Shelf shows what you were just watching.
        .onChange(of: scenePhase) { _, phase in
            // Back in the app, Switch Profile and Settings ask for the PIN again (in a Kids profile).
            if phase == .background { router.pinUnlocked = [] }
            if phase != .active, app.isSignedIn {
                TVTopShelfPublisher.publish(app, force: true)
                app.appWillLeave { BackgroundSave.run($0, $1) }
            }
            // Saved to or removed from My List on another device.
            if phase == .active { Task { await app.myList.sync() } }
            // Back in the app: Latest Movies / Shows are fetched every time it opens, and the library is checked.
            if phase == .active, app.isSignedIn {
                Task {
                    // Connections made on the iPhone (IMDb, ratings) reach the TV through iCloud Keychain.
                    if app.reloadSyncedTokens() { await app.imdbWatchlist.load(force: true) }
                    // IMDb's watchlist and watch history, when they're 15 minutes old.
                    Task { await app.syncIMDb() }
                    // Profiles that couldn't start (put.io unreachable at launch) start now; once they have, put.io's
                    // are read again (at most once a minute), for changes made on other devices.
                    Task {
                        await app.startProfiles()
                        await app.refreshProfiles()
                    }
                    // Watched on another device meanwhile: Continue Watching shows it now, not at the next update.
                    Task { await app.refreshContinueWatching() }
                    await app.refreshLatestFeed(force: true)
                    await app.refreshLibraryIfDue()
                }
            }
        }
        // IMDb's watchlist and watch history are read again every 15 minutes while the app is open.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: AppModel.imdbSyncEvery)
                await app.syncIMDb()
            }
        }
        // Search sources: read from put.io at launch and after signing in, and at most hourly on coming back.
        .task(id: app.putio != nil) { if app.putio != nil { await app.reloadSearchSources() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active, app.putio != nil { Task { await app.reloadSearchSources() } }
        }
        // Top Shelf items: play resumes, select opens the title.
        .onOpenURL { url in Task { await open(DeepLink(url: url)) } }
        // The last check before anything plays, however it was asked for: a Kids profile plays only a title rated for
        // the child's age (never an unmatched file). Anything else isn't put up at all, and says so.
        .onChange(of: router.player?.id, initial: true) { _, _ in
            guard let request = router.player, !mayPlay(request) else { return }
            router.player = nil
            withAnimation(.snappy) { router.notice = "Not available in this profile" }
        }
        // The cover stays up when one episode hands over to the next; only the player inside is replaced.
        .fullScreenCover(isPresented: Binding(get: { router.player.map(mayPlay) ?? false }, set: { if !$0 { router.player = nil } }),
                         onDismiss: { router.playerCoverUp = false }) {
            if let request = router.player, mayPlay(request) {
                TVPlayerView(request: request).id(request.id).ignoresSafeArea()
                    .onAppear { router.playerCoverUp = true }
            }
        }
        .fullScreenCover(isPresented: $router.showSignIn) { TVSignInView() }
        // "How was it?" once the player has gone (asked as it closed: `ratingWaiting`).
        .fullScreenCover(item: $router.ratingPrompt) { TVRatingCard(prompt: $0) }
        .task(id: router.ratingWaiting?.id) { await showWaitingRating() }
        // Signed in to any source (put.io, Jellyfin or Plex) from the sign-in screen: it closes by itself.
        .onChange(of: app.isSignedIn) { _, signedIn in if signedIn { router.showSignIn = false } }
        .onChange(of: app.putio != nil) { _, signedIn in if signedIn { router.showSignIn = false } }
    }

    /// The sidebar and its pages, with the app's launch work and the notices. Only `sidebar` is built again into or out
    /// of a Kids profile: the launch work here (`startUp`, put.io's account) runs once, never restarted by a switch.
    private var tabs: some View {
        ZStack {
            sidebar
        }
        .overlay(alignment: .topTrailing) { readyNotice }
        .overlay(alignment: .topTrailing) { messageNotice }
        .task { await startUp() }
        .task(id: app.putio == nil) {
            // Signed in later: its profiles start then (at launch, `startUp` already started them).
            if app.putio != nil { Task { await app.startProfiles() } }
            username = try? await app.putio?.accountInfo().username
        }
        .onChange(of: app.library.entries) { _, _ in TVTopShelfPublisher.publish(app) }
        // Also when only a position changed (e.g. watched further on the iPhone), or an Up Next card did; and into or
        // out of a Kids profile, or as its ratings come in.
        .onChange(of: TVTopShelfPublisher.signature(app)) { _, _ in
            TVTopShelfPublisher.publish(app)
        }
        // A page opened with the parent PIN locks again once another one is chosen.
        .onChange(of: router.tab) { old, new in if old != new { router.pinUnlocked = [] } }
        // Into a Kids profile on a tab it doesn't have (IMDb Watchlist, Files, Downloading): Home.
        .onChange(of: app.isKidsActive, initial: true) { was, kids in
            if kids, [.imdb, .files, .transfers].contains(router.tab) { router.select(.home) }
            // A "Ready to watch" card is the account's download: not carried into or out of a Kids profile.
            if was != kids { router.ready = nil }
        }
        // Into Guest on My List or IMDb Watchlist (neither is Guest's): Home.
        .onChange(of: app.isGuest) { _, guest in
            if guest, [.myList, .imdb].contains(router.tab) { router.select(.home) }
        }
        // A show's episode was just watched (here or elsewhere): what comes next, from TMDB, for its Up Next card.
        .task(id: app.library.upNextToFind()) { await app.findUpNext() }
    }

    /// A sidebar on the left, as in Apple's TV app: it slides away while you browse.
    private var sidebar: some View {
        TabView(selection: Binding(get: { router.tab }, set: { router.select($0) })) {
            mainTabs
            listsSection
            browseSection
        }
        .tabViewStyle(.sidebarAdaptable)
        .modifier(TVSidebarAccountHeader(name: accountName, profile: activeProfile,
                                         photo: activeProfile.flatMap { app.profiles.photos[$0.id] }))
        // Into or out of a Kids profile the sidebar is built again: tvOS's sidebar sometimes keeps a tab that was
        // taken out of a section while it was up (Files stayed after IMDb Watchlist and Downloading had gone).
        .id(app.isKidsActive)
    }

    /// "How was it?" asked as a player closed: shown once its cover has gone, when nothing else is up (Who's watching?
    /// at launch or on the Switch Profile page, the sign-in screen), to the profile it was asked for.
    private func showWaitingRating() async {
        while !Task.isCancelled, let waiting = router.ratingWaiting {
            guard RatingAsk.isStillFor(askedFor: waiting.profile, active: app.profiles.activeID) else {
                router.ratingWaiting = nil
                return
            }
            let somethingUp = launchCover || router.tab == .profiles || router.showSignIn || router.ratingPrompt != nil
            if RatingAsk.canShowNow(somethingPresented: somethingUp, playerOpen: router.player != nil || router.playerCoverUp) {
                router.ratingWaiting = nil
                // Turned off in Settings, or rated (here or on another device), while it waited: not asked.
                if app.shouldAskToRate(key: waiting.key) { router.ratingPrompt = waiting }
                return
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    /// Who's watching, at the top of the sidebar (nil: profiles are off, or nobody's picked yet).
    private var activeProfile: Profile? { app.profiles.isEnabled ? app.profiles.active : nil }

    // MARK: Sidebar

    @TabContentBuilder<TVTab> private var mainTabs: some TabContent<TVTab> {
        @Bindable var router = router
        // Who's watching? as a page rather than a cover: Menu leads back to the sidebar as on every page, and no tab is
        // left selected under a cover it never showed. Picked: Home, as the one now watching. Out of reach from the
        // player, so never a switch while a video plays.
        // In a Kids profile both ask for the parent PIN first (`TVKidsPinGate`); Cancel goes Home.
        if app.profiles.isEnabled {
            Tab("Switch Profile", systemImage: "person.2.fill", value: TVTab.profiles) {
                TVKidsPinGate(tab: .profiles, cancel: { router.select(.home) }) {
                    TVProfilePicker(finish: { router.select(.home) })
                }
            }
        }
        // Your put.io account (opens Settings), like the profile at the top of Apple's TV app. The gate is outside the
        // navigation: locked again, the pages opened inside Settings go with it.
        Tab(Self.hasSidebarHeader ? "Settings" : accountName, systemImage: Self.hasSidebarHeader ? "gearshape" : "person.crop.circle.fill",
            value: TVTab.settings) {
            TVKidsPinGate(tab: .settings, cancel: { router.select(.home) }) {
                NavigationStack { TVSettingsView().safeAreaPadding(.top, Self.sidebarInset) }
            }
        }
        Tab("Search", systemImage: "magnifyingglass", value: TVTab.search) {
            stack($router.searchPath) { TVSearchView() }
        }
        Tab("Home", systemImage: "house", value: TVTab.home) {
            stack($router.homePath) { TVHomeView() }
        }
        Tab("Movies", systemImage: "film", value: TVTab.movies) {
            stack($router.moviesPath) { TVBrowseView(kind: .movie) }
        }
        Tab("TV Shows", systemImage: "tv", value: TVTab.tv) {
            stack($router.tvPath) { TVBrowseView(kind: .tv) }
        }
        Tab("Coming Up", systemImage: "calendar", value: TVTab.upcoming) {
            stack($router.upcomingPath) { TVComingUpView() }
        }
        Tab("Top 250", systemImage: "star", value: TVTab.top250) {
            stack($router.topPath) { TVChartView() }
        }
        Tab("Library", systemImage: "square.stack.fill", value: TVTab.library) {
            stack($router.libraryPath) { TVLibraryView() }
        }
    }

    @TabContentBuilder<TVTab> private var listsSection: some TabContent<TVTab> {
        @Bindable var router = router
        TabSection("Your Lists") {
            // Guest keeps no list (its My List buttons are hidden too).
            if !app.isGuest {
                Tab("My List", systemImage: "plus.circle", value: TVTab.myList) {
                    stack($router.listsPath) { TVMyListView() }
                }
            }
            // A Kids profile has none of these: the IMDb account is the parent's, put.io's folders list files by name,
            // and the downloads are the account's. Guest has no IMDb link.
            if !app.isKidsActive, !app.isGuest {
                Tab("IMDb Watchlist", systemImage: "bookmark", value: TVTab.imdb) {
                    stack($router.listsPath) { TVIMDbWatchlistView() }
                }
            }
            // Files is put.io's: not listed for someone with only a Jellyfin server (demo mode has a sample put.io).
            if app.putio != nil, !app.isKidsActive {
                Tab("Files", systemImage: "folder", value: TVTab.files) {
                    stack($router.listsPath) { TVFilesView(folder: .root) }
                }
            }
            if !app.isKidsActive {
                // How many are on their way, in the title (tvOS sidebars have no badges).
                Tab(activeTransfers > 0 ? "Downloading · \(activeTransfers)" : "Downloading", systemImage: "arrow.down.circle",
                    value: TVTab.transfers) {
                    stack($router.listsPath) { TVTransfersView() }
                }
            }
        }
    }

    @TabContentBuilder<TVTab> private var browseSection: some TabContent<TVTab> {
        @Bindable var router = router
        TabSection("Browse") {
            ForEach(TVGenre.all) { genre in
                Tab(genre.name, systemImage: genre.symbol, value: TVTab.genre(genre.id)) {
                    stack($router.listsPath) { TVGenreView(genre: genre) }
                }
            }
            Tab("Surprise Me", systemImage: "dice", value: TVTab.surprise) {
                stack($router.listsPath) { TVSurpriseView() }
            }
        }
    }

    /// tvOS 27 shows the account above the sidebar's tabs; earlier versions show it as the first tab instead.
    static var hasSidebarHeader: Bool {
        if #available(tvOS 27.0, *) { return true }
        return false
    }

    private var activeTransfers: Int { app.transfers.tracked.filter { $0.playableFile == nil }.count }

    /// Outside a Kids profile anything plays; inside, only a file whose title is rated for the child's age.
    private func mayPlay(_ request: TVPlayRequest) -> Bool {
        !app.isKidsActive || app.kidsAccess(TitleRef(request.entry.match)) == .allowed
    }

    private func stack<Content: View>(_ path: Binding<[TVRoute]>, @ViewBuilder root: () -> Content) -> some View {
        NavigationStack(path: path) {
            // Room for the sidebar's pill at the top left; pages with full-screen art ignore it and run under it.
            root().safeAreaPadding(.top, Self.sidebarInset).navigationDestination(for: TVRoute.self) { route in
                Group { destination(route) }
                    .safeAreaPadding(.top, Self.sidebarInset)
                    // Back goes back exactly one page, wherever focus is on it (e.g. while a list is still loading).
                    // Only on pushed pages: on a tab's first page Back must stay the system's (it opens the sidebar).
                    .onExitCommand { router.goBack() }
            }
        }
    }

    @ViewBuilder private func destination(_ route: TVRoute) -> some View {
                switch route {
                case let .title(item): TVTitleView(item: item)
                // A Kids profile never searches releases, sees files by name or searches the catalog to fix a match,
                // however the page was asked for.
                case .versions where app.isKidsActive, .organize where app.isKidsActive, .files where app.isKidsActive,
                     .trash where app.isKidsActive, .fixMatch where app.isKidsActive:
                    TVKidsUnavailablePage()
                case let .versions(request):
                    TVVersionsView(request: request)
                        // The next episode's versions (from the player) left without playing one: the episode
                        // finished is asked about now.
                        .onDisappear { TVPlaybackCoordinator.askHeld(app: app, router: router) }
                case .myList: TVMyListView()
                case let .person(id): TVPersonView(personID: id)
                case let .collection(id): TVCollectionView(collectionID: id)
                case .surprise: TVSurpriseView()
                case .blast: TVSurpriseView(mode: .blast)
                case .movieNight: TVMovieNightView()
                // put.io pages: the sign-in card instead without put.io (only a Jellyfin, Plex or WebDAV server).
                case .organize where app.putio == nil, .files where app.putio == nil, .trash where app.putio == nil:
                    TVSignInPage(title: "Files", message: "Sign in with put.io to browse and manage your files and its Trash.")
                case .organize: TVOrganizeView()
                case let .files(folder): TVFilesView(folder: folder)
                case .trash: TVTrashView()
                case let .fixMatch(request): TVFixMatchView(request: request)
                case let .mdbLists(kind): TVMDBListsView(kind: kind)
                case let .mdbChart(chart, kind): TVMDBChartView(chart: chart, kind: kind)
                case let .mdbList(list): TVMDBListView(list: list)
                }
    }

    /// A transfer finished on put.io: a quiet card in the corner with Play.
    @ViewBuilder private var readyNotice: some View {
        // Not in a Kids profile: the transfer is the account's.
        if let transfer = router.ready, transfer.playableFile != nil, !app.isKidsActive {
            HStack(spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Ready to watch").font(.system(size: 19, weight: .semibold)).foregroundStyle(TVMetrics.secondaryText)
                    Text(transfer.pending.title).font(.system(size: 26, weight: .semibold)).lineLimit(1)
                }
                .frame(maxWidth: 520, alignment: .leading)
                Button { router.ready = nil; router.playTransfer(transfer) } label: { Label("Play", systemImage: "play.fill") }
                    .tvPill()
                    .layoutPriority(1)
            }
            .padding(.leading, 30).padding(.trailing, 14).padding(.vertical, 14)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.top, 40).padding(.trailing, 60)
            .transition(.move(edge: .top).combined(with: .opacity))
            .task(id: transfer.id) {
                try? await Task.sleep(for: .seconds(12))
                withAnimation { if router.ready?.id == transfer.id { router.ready = nil } }
            }
        }
    }

    /// A message (what the folder merge moved): the same quiet card, without a button.
    @ViewBuilder private var messageNotice: some View {
        // (A Kids profile shows no ready card, so a waiting one doesn't hold this back.)
        if router.ready == nil || app.isKidsActive, let notice = router.notice {
            Text(notice)
                .font(.system(size: 24, weight: .semibold))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: 760, alignment: .leading)
                .padding(.horizontal, 34).padding(.vertical, 22)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30))
                .padding(.top, 40).padding(.trailing, 60)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: notice) {
                    try? await Task.sleep(for: .seconds(12))
                    withAnimation { if router.notice == notice { router.notice = nil } }
                }
        }
    }

    private func open(_ link: DeepLink?) async {
        guard let link, app.isSignedIn else { return }
        // Nothing opens over Who's watching?: a video would play as whoever was applied. The link waits for the pick.
        guard !launchCover else {
            parkedLink = link
            return
        }
        if app.library.entries.isEmpty { await app.library.loadCached() }
        // Up meanwhile (profiles started while the library was read).
        guard !launchCover else {
            parkedLink = link
            return
        }
        switch link {
        case let .play(fileID) where app.isKidsActive:
            // A Kids profile plays a link only to a file whose title it may see; one whose rating isn't known yet opens
            // the title's page (which waits for it), and anything else says it isn't available.
            let entry = app.library.entries.first { $0.id == fileID }
            let ref = TitleRef(entry?.match)
            if let entry, app.kidsAccess(ref) == .allowed {
                router.play(entry, from: app.library.resumeSeconds(for: entry))
            } else if let ref, app.kidsAccess(ref) == .checking, let match = entry?.match {
                router.tab = .home
                router.homePath = [.title(CatalogItem(tmdbID: ref.tmdbID, mediaType: ref.kind, title: match.title))]
            } else {
                withAnimation(.snappy) { router.notice = "Not available in this profile" }
            }
        case let .play(fileID):
            if let entry = app.library.entries.first(where: { $0.id == fileID }) {
                router.play(entry, from: app.library.resumeSeconds(for: entry))
            }
        case let .title(tmdbID, kind):
            guard let catalog = app.catalog, let item = try? await catalog.item(kind, id: tmdbID) else { return }
            router.tab = .home
            router.homePath = [.title(item)]
        case .library:
            router.tab = .library
        case .surprise:
            router.tab = .home
            router.homePath = [.surprise]
        }
    }

    /// Saved library first (instant), then put.io when due — same as the iPhone app.
    private func startUp() async {
        app.transfers.onEvent = { [router] event in
            switch event {
            case let .ready(transfer): withAnimation(.snappy) { router.ready = transfer }
            case let .madeRoom(made): withAnimation { router.notice = made.message }
            case .replaced: withAnimation { router.notice = "Replaced the old version. It's in put.io's Trash." }
            case .failed: break
            }
        }
        switch DemoMode.screen {
        case "title": router.homePath = [.title(DemoCatalog.movies[0])]
        case "title-resume": router.homePath = [.title(DemoCatalog.movies[2])]
        case "show": router.homePath = [.title(DemoCatalog.shows[0])]
        case "person": router.homePath = [.person(900)]
        case "collection": router.homePath = [.collection(8945)]
        case "surprise": router.homePath = [.surprise]
        case "blast": router.homePath = [.blast]
        case "movie-night": router.homePath = [.movieNight]
        case "chart": router.tab = .top250
        case "upcoming": router.tab = .upcoming
        case "library": router.tab = .library
        case "downloads": router.tab = .transfers
        case "files":
            router.tab = .library
            router.open(.files(.root))
        case "imdb": router.tab = .imdb
        case "search": router.tab = .search
        case "settings": router.tab = .settings
        // (`profile-edit`, with `-demoProfiles`: the launch picker opens the editor itself.)
        case "profiles": router.tab = .profiles
        case "movies": router.tab = .movies
        case "tvshows": router.tab = .tv
        case "player-episode":
            router.player = TVPlayRequest(entry: LibraryEntry(
                file: PutioFile(id: 2, name: "Severance.S02E04.1080p.WEB.H264-NTb.mkv", fileType: "VIDEO", size: 2_000_000_000),
                match: LibraryMatch(tmdbID: DemoCatalog.shows[0].tmdbID, mediaType: .tv, season: 2, episode: 4, confidence: 1,
                                    title: "Severance"),
                folderName: nil), resumeFrom: 1745, exactStart: true)
        case "player":
            router.player = TVPlayRequest(entry: LibraryEntry(
                file: PutioFile(id: 2, name: "Severance.S02E04.1080p.WEB.H264-NTb.mkv", fileType: "VIDEO", size: 2_000_000_000),
                match: LibraryMatch(tmdbID: 95396, mediaType: .tv, season: 2, episode: 4, confidence: 1, title: "Severance"),
                folderName: nil), resumeFrom: 0, exactStart: true)
        case "player-url":
            // `-demoPlayURL <url>`: a test video played through the player routing (see DemoMode.playURL).
            // With `-demoIntro`, it plays as an episode (Severance S1 E1): Skip Intro is for episodes only.
            if let file = DemoMode.playFile {
                let match = DemoMode.introRange == nil ? nil
                    : LibraryMatch(tmdbID: DemoCatalog.shows[0].tmdbID, mediaType: .tv, season: 1, episode: 1, confidence: 1,
                                   title: "Severance")
                router.player = TVPlayRequest(entry: LibraryEntry(file: file, match: match, folderName: nil), resumeFrom: 0, exactStart: true)
            }
        case "player-new":
            // A download that just finished, which the library hasn't seen yet (it isn't in the demo put.io's folders).
            let arrival = DemoCatalog.movies[6]
            router.player = TVPlayRequest(entry: LibraryEntry(
                file: PutioFile(id: 100_001, name: "Arrival.2016.1080p.BluRay.x264.mkv", fileType: "VIDEO", size: 9_000_000_000,
                                createdAt: "2026-10-14T10:00:00"),
                match: LibraryMatch(tmdbID: arrival.tmdbID, mediaType: .movie, season: nil, episode: nil, confidence: 1,
                                    title: arrival.title, posterPath: arrival.posterPath, backdropPath: arrival.backdropPath),
                folderName: nil), resumeFrom: 0, exactStart: true)
        default: break
        }
        await app.library.loadCached()
        TVTopShelfPublisher.publish(app)
        Task {
            // The profiles first ("Who's watching?" picks one), then positions saved on other devices since last
            // time, without waiting for a library update.
            await app.startProfiles()
            DemoMode.seedRatings(app)
            await app.refreshContinueWatching(minInterval: 30)
        }
        await app.myList.load()
        await app.transfers.restore()
        Task { await app.refreshLatestFeed(force: true) }
        // The one-time move of AMDB/Movies and AMDB/TV into Movies and TV Series, before the library update reads them.
        if let message = await app.mergeOldFoldersIfNeeded()?.message {
            withAnimation(.snappy) { router.notice = message }
        }
        await app.refreshLibraryIfDue()
    }
}
