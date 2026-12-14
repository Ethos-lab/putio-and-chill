import AMDBCore
import Foundation
import Observation

public struct ServiceFactory: Sendable {
    public var makePutio: @Sendable (String) -> any PutioService
    public var makeCatalog: @Sendable (String) -> any CatalogService
    /// A search source from the user's sources file.
    public var makeProvider: @Sendable (SourceRecipe) -> (any SourceProvider)?
    public var makeRatings: @Sendable (String) -> any RatingsService
    public var makeLists: @Sendable (String) -> any ListsService
    public var makeCharts: @Sendable (String) -> any ChartsService
    public var trailers: any TrailerService
    public var episodeRatings: any EpisodeRatingsService
    /// Community intro times for TV episodes (TheIntroDB), asked while an episode plays.
    public var introTimes: any IntroTimesService
    public var makeSubtitles: @Sendable (String) -> any SubtitleService
    /// Latest movie / show lists that need no account (MyMoviz).
    public var latestLists: [any LatestTitlesSource]
    public var imdbLists: any IMDbListService
    /// The user's IMDb ratings and check-ins (what they've watched).
    public var imdbHistory: any IMDbHistoryService
    /// Reads torrents' file lists to catch fakes (see `ReleaseAggregator`).
    public var fileLists: FileListInspector
    /// A Jellyfin client for a server address and the device's identity (and token, once signed in).
    public var makeJellyfin: @Sendable (URL, JellyfinAuth) -> JellyfinClient
    /// plex.tv (PIN sign-in, the account, its servers) for the device's identity (and the account's token, once signed in).
    public var makePlex: @Sendable (PlexAuth) -> PlexClient
    /// A Plex Media Server at one of its addresses, with the server's token and the device's identity.
    public var makePlexServer: @Sendable (URL, String, PlexAuth) -> PlexServerClient
    /// A WebDAV server at an address, signed in with the credentials (or not).
    public var makeWebDAV: @Sendable (URL, WebDAVCredentials?) -> WebDAVClient

    public init(makePutio: @escaping @Sendable (String) -> any PutioService,
                makeCatalog: @escaping @Sendable (String) -> any CatalogService,
                makeProvider: @escaping @Sendable (SourceRecipe) -> (any SourceProvider)?,
                makeRatings: @escaping @Sendable (String) -> any RatingsService = {
                    RatingsClient(apiKey: $0, transport: URLSessionTransport())
                },
                makeLists: @escaping @Sendable (String) -> any ListsService = {
                    MDBListClient(apiKey: $0, transport: URLSessionTransport())
                },
                makeCharts: @escaping @Sendable (String) -> any ChartsService = {
                    TraktClient(clientID: $0, transport: URLSessionTransport())
                },
                trailers: any TrailerService = IMDbTrailerClient(transport: URLSessionTransport()),
                episodeRatings: any EpisodeRatingsService = IMDbEpisodeRatingsClient(transport: URLSessionTransport()),
                introTimes: any IntroTimesService = TheIntroDBClient(transport: URLSessionTransport()),
                makeSubtitles: @escaping @Sendable (String) -> any SubtitleService = {
                    OpenSubtitlesClient(apiKey: $0, transport: URLSessionTransport())
                },
                latestLists: [any LatestTitlesSource] = [MyMovizClient(kind: .movie, transport: URLSessionTransport()),
                                                         MyMovizClient(kind: .tv, transport: URLSessionTransport())],
                imdbLists: any IMDbListService = IMDbWatchlistClient(transport: URLSessionTransport()),
                imdbHistory: any IMDbHistoryService = IMDbWatchlistClient(transport: URLSessionTransport()),
                fileLists: FileListInspector = FileListInspector(transport: URLSessionTransport()),
                makeJellyfin: @escaping @Sendable (URL, JellyfinAuth) -> JellyfinClient = {
                    JellyfinClient(baseURL: $0, auth: $1, transport: URLSessionTransport(session: UncachedSession.shared))
                },
                makePlex: @escaping @Sendable (PlexAuth) -> PlexClient = {
                    PlexClient(auth: $0, transport: URLSessionTransport(session: UncachedSession.shared))
                },
                makePlexServer: @escaping @Sendable (URL, String, PlexAuth) -> PlexServerClient = {
                    PlexServerClient(baseURL: $0, token: $1, auth: $2, transport: URLSessionTransport(session: UncachedSession.shared))
                },
                makeWebDAV: @escaping @Sendable (URL, WebDAVCredentials?) -> WebDAVClient = {
                    WebDAVClient(baseURL: $0, credentials: $1, transport: URLSessionTransport(session: UncachedSession.shared))
                }) {
        self.imdbLists = imdbLists
        self.imdbHistory = imdbHistory
        self.fileLists = fileLists
        self.makeWebDAV = makeWebDAV
        self.makeJellyfin = makeJellyfin
        self.makePlex = makePlex
        self.makePlexServer = makePlexServer
        self.makePutio = makePutio
        self.makeCatalog = makeCatalog
        self.makeProvider = makeProvider
        self.makeRatings = makeRatings
        self.makeLists = makeLists
        self.makeCharts = makeCharts
        self.trailers = trailers
        self.episodeRatings = episodeRatings
        self.introTimes = introTimes
        self.makeSubtitles = makeSubtitles
        self.latestLists = latestLists
    }

    public static let live: ServiceFactory = {
        let transport = URLSessionTransport()
        // TMDB, MDBList, Trakt and IMDb, and put.io: each on connections that are replaced when they stop answering,
        // so one silently dead connection can't leave every title page blank until the app restarts.
        let metadata = RenewingTransport()
        let putio = RenewingTransport { URLSessionTransport(session: URLSession(configuration: .default)) }
        // Jellyfin: the token rides in its URLs and headers, so nothing is kept on disk (no URL cache); a server that
        // doesn't answer fails its request without a second try (`JellyfinSource.reachTimeout` bounds the library read).
        let jellyfin = RenewingTransport(retries: false) { URLSessionTransport(session: UncachedSession.make()) }
        // Plex: the same (tokens ride in its headers and URLs), with a shorter wait; picking a server's address bounds
        // each try itself (`PlexSource.defaultProbeTimeout`).
        let plex = RenewingTransport(retries: false) { URLSessionTransport(session: UncachedSession.make(timeout: 15)) }
        // WebDAV: the password rides in each listing's Authorization header, so nothing is kept (no cache, cookies or
        // credentials); `WebDAVSource.reachTimeout` bounds the first listing.
        let webdav = RenewingTransport(retries: false) { URLSessionTransport(session: UncachedSession.make()) }
        return ServiceFactory(
            makePutio: { PutioClient(token: $0, transport: putio) },
            makeCatalog: { CatalogClient(accessToken: $0, transport: metadata) },
            makeProvider: { recipe in
                switch recipe.type {
                case .json, .html:
                    // `redirects: false` requests (a site that redirects pages it won't serve to its home page) use a
                    // session that doesn't follow them.
                    return RecipeProvider(recipe: recipe, transport: transport, noRedirects: URLSessionTransport(session: .noRedirects))
                case .torznab:
                    return TorznabProvider(recipe: recipe, transport: transport)
                }
            },
            makeRatings: { RatingsClient(apiKey: $0, transport: metadata) },
            makeLists: { MDBListClient(apiKey: $0, transport: metadata) },
            makeCharts: { TraktClient(clientID: $0, transport: metadata) },
            trailers: IMDbTrailerClient(transport: metadata),
            episodeRatings: IMDbEpisodeRatingsClient(transport: metadata),
            introTimes: TheIntroDBClient(transport: metadata),
            makeSubtitles: { OpenSubtitlesClient(apiKey: $0, transport: transport) },
            makeJellyfin: { JellyfinClient(baseURL: $0, auth: $1, transport: jellyfin) },
            makePlex: { PlexClient(auth: $0, transport: plex) },
            makePlexServer: { PlexServerClient(baseURL: $0, token: $1, auth: $2, transport: plex) },
            makeWebDAV: { WebDAVClient(baseURL: $0, credentials: $1, transport: webdav) })
    }()
}

@Observable @MainActor
public final class AppModel {
    public private(set) var putio: (any PutioService)?
    public private(set) var catalog: (any CatalogService)?
    public internal(set) var settings: AppSettings
    public private(set) var hasRatings = false
    /// OpenSubtitles search is available: the user added their own OpenSubtitles API key (the app ships none).
    public private(set) var hasSubtitleSearch = false
    /// True when the app ships an OpenSubtitles API key.
    public let usesBundledOpenSubtitles: Bool
    /// True when the app ships an MDBList API key, so nobody has to add one.
    public let usesBundledMDBList: Bool
    /// Signed-in OpenSubtitles username, if any.
    public private(set) var openSubtitlesUser: String?
    /// Account level and daily limit from the last sign-in this session.
    public var openSubtitlesAccount: OpenSubtitlesLogin? { openSubtitlesLogin }
    /// OpenSubtitles refused the account in put.io's settings.json (wrong username or password): Settings says so. The
    /// file stays; signing in here replaces the account in it.
    public private(set) var openSubtitlesFileRejected = false
    /// True when the app ships a TMDB token, so users never have to enter one.
    public let usesBundledTMDB: Bool
    /// IMDb Top 250 charts are available (a Trakt client ID is built in).
    public var hasCharts: Bool { chartsService != nil }
    public let library: LibraryIndex
    public let transfers: TransferMonitor
    /// The connected Jellyfin servers and the Plex account.
    public let registry: SourceRegistry
    public let store: LocalStore
    public let myList: MyList
    /// Where each show's credits start as learned on this device (not per profile).
    public let creditsMemory: CreditsMemory
    /// TheIntroDB's answers, kept per episode (`IntroTracker`).
    public let introCache: IntroCache
    /// TheIntroDB, for `IntroTracker`.
    public var introTimes: any IntroTimesService { factory.introTimes }
    /// MDBList charts and lists for the Movies and TV tabs.
    public let lists = MDBLists()
    public let downloads: DownloadsIndex
    /// Latest Movies / Latest Shows rows (MyMoviz's newest, matched to TMDB).
    public let latestFeed: LatestFeed
    /// put.io's used / free space and trash size.
    public let storage = PutioStorage()
    /// The user's public IMDb watchlist, matched to TMDB.
    public let imdbWatchlist: IMDbWatchlistModel
    /// What the user has watched on IMDb (Surprise Me skips it, Blast from the Past picks from it).
    public let watchHistory: WatchHistory
    /// Age ratings for Kids profiles (looked up from TMDB, kept on the device).
    public let certifications: CertificationStore
    /// Shows that notify about new episodes.
    public let episodeAlerts: EpisodeAlerts
    /// put.io MP4 conversions of videos Apple devices can't play as they are.
    public let conversions = VideoConversions()
    /// Which player worked for each file (Apple's or the built-in one), so the next play goes straight there.
    public let playbackEngines: PlaybackEngineMemory
    /// Recent plays shared with the user's other Apple devices through iCloud Keychain (off in demo mode and tests).
    public let watchLog: WatchLogSync
    /// The household's profiles (stored in put.io); see `AppModel+Profiles`.
    public let profiles: Profiles
    /// The applied profile's own ratings by `TitleMarks.key` (`AppModel+Ratings`): replaced when another profile is
    /// applied, captured into its file like `seen`.
    public internal(set) var ratings: [String: TitleRating] = [:]
    /// Bumped when `ratings` change here or from elsewhere (the 30-second check's `ProfileChangeMark`).
    @ObservationIgnored var ratingsVersion = 0
    /// The ratings made without put.io (`LocalState.signedOutRatings`): the app's while signed out, and only then;
    /// the first main profile made from this device's data takes them.
    @ObservationIgnored var signedOutRatings: [String: TitleRating] = [:]
    /// Per profile id, the titles this device already asked to rate (`LocalState.ratingAsks`).
    @ObservationIgnored var ratingAsks: [String: [String: Date]] = [:]
    /// The last write of `ratings` and `ratingAsks` to the local store (each waits for the one before).
    @ObservationIgnored var ratingsKept: Task<Void, Never>?
    /// The profile save a rating started.
    @ObservationIgnored var ratingsSave: Task<Void, Never>?
    /// Profiles were read and one picked (or the picker is up) since put.io was connected.
    var profilesStarted = false
    /// The start of profiles as "Getting your profiles…" shows it (`showsProfilesLoading`).
    public internal(set) var profileLoading: ProfileLoading = .idle
    /// How far the start under way got (`profileLoading`'s progress).
    @ObservationIgnored var profileLoadingSteps = ProfileLoadingSteps()
    /// Someone chose the profile on this device (this launch on Apple TV, ever on iPhone, iPad and Mac): no
    /// "Who's watching?". Set at the pick, so a start still reading put.io keeps it.
    var profilePicked = false
    /// This device's watch state and lists from before profiles that no profile has yet: a device that joined an
    /// account which already had profiles. The first pick gives them to a profile (`claimHistory`); until then they
    /// stay out of put.io and out of every profile.
    public internal(set) var hasUnclaimedHistory = false
    /// The history was given to a profile this session (`claimHistoryNow`): a start still running doesn't hold it again.
    @ObservationIgnored var historyClaimed = false
    /// Who's watching? at every launch (Apple TV), not only the first time on the device.
    #if os(tvOS)
    @ObservationIgnored public var asksWhoIsWatchingEveryLaunch = true
    #else
    @ObservationIgnored public var asksWhoIsWatchingEveryLaunch = false
    #endif
    /// Who's watching? also with one profile (so a second person is invited to add theirs). Off in the demo without
    /// `-demoProfiles`, whose screens and tests open straight into the app.
    @ObservationIgnored public var asksWithOneProfile = true
    /// How long "Getting your profiles…" waits for put.io (its account, then the profiles) before it goes on from this
    /// device's copies, or says it couldn't load them (Apple TV with no connection would otherwise wait for put.io's
    /// requests to fail).
    @ObservationIgnored public var profilesLoadLimit: Duration = .seconds(15)
    /// The profile whose watch state, lists and settings the app holds (nil: none yet, the app's own data). Kept
    /// across launches with `appliedIsMain`, so the app starts as that profile before put.io is read.
    @ObservationIgnored var appliedProfileID: String?
    @ObservationIgnored var appliedIsMain = true
    /// The applied profile was a Kids profile when it was applied (kept across launches with `appliedProfileID`): while
    /// its copy isn't here, the app stays a Kids profile aged 0 (`activeKids`), never an unrestricted one.
    @ObservationIgnored var appliedIsKids = false
    /// The applied profile as last applied or saved to put.io: the 30-second check saves when the app differs.
    @ObservationIgnored var lastSavedProfile: Profile?
    /// What the app showed when its state last went into the profile's local copy (`ProfileBaseline`).
    @ObservationIgnored var profileBaseline: ProfileBaseline?
    /// Bumped when a profile is applied: a capture that spanned one is thrown away.
    @ObservationIgnored var profileGeneration = 0
    /// Shows (TMDB ids) being marked watched while TMDB lists their episodes (`setWatched`): their menus show it.
    public internal(set) var markingTitles: Set<Int> = []
    /// Profiles being applied right now (their lists not all in place yet): nothing is captured meanwhile.
    @ObservationIgnored var applyingProfile = 0
    /// Bumped when put.io is connected, disconnected or another account: profile work for the old one stops.
    @ObservationIgnored var profilesAccountGeneration = 0
    @ObservationIgnored var profilesStart: Task<Void, Never>?
    @ObservationIgnored var profileSaveLoop: Task<Void, Never>?
    /// put.io's watch log account (`WatchLog.account(for:)`), the main profile's; another profile's adds its id.
    @ObservationIgnored var watchLogBase: String?
    /// The account profiles are kept under (`profilesAccountKey(token:defaults:)`); nil without put.io.
    @ObservationIgnored var profilesAccountKey: String?
    /// The last reset to one person (`resetToMainOrDefaults`), until its lists are in place.
    @ObservationIgnored var profileReset: Task<Void, Never>?
    @ObservationIgnored var positionsCheck: Task<Void, Never>?
    /// The last 30-second check's `ProfileChangeMark` (nil: capture at the next one).
    @ObservationIgnored var lastProfileMark: ProfileChangeMark?
    /// When the applied profile was last saved (playback saves it at most once a minute).
    @ObservationIgnored var lastProfileSaveAt: Date?
    /// When put.io's profiles were last read after the start (`refreshProfiles`).
    @ObservationIgnored var lastProfilesRefresh: Date?
    /// Captures so far (tests: a check with nothing new captures nothing).
    @ObservationIgnored var profileCaptures = 0
    /// Sending the main profile's positions put.io wasn't sent yet while another profile is the app's (`mainUnsent`).
    @ObservationIgnored var mainUnsentSend: Task<Void, Never>?
    @ObservationIgnored var lastPositionsCheck: Date?
    @ObservationIgnored private var upNextLookups: Set<EpisodeKey> = []
    @ObservationIgnored private var filesChangedRefresh: Task<Void, Never>?
    /// Whether the one-time merge of the old AMDB folders runs (off in demo mode, which has no real put.io).
    @ObservationIgnored public var mergesOldFolders = true
    @ObservationIgnored private var oldFolderMergeRunning = false
    @ObservationIgnored private var lastTokens: [TokenKey: String] = [:]
    /// The services were built once (at launch): a put.io token differing after that is an account change.
    @ObservationIgnored private var hasBuilt = false

    @ObservationIgnored let tokens: any TokenStore
    @ObservationIgnored let userDefaults: UserDefaults
    @ObservationIgnored let factory: ServiceFactory
    @ObservationIgnored private var searcher: any ReleaseSearching = ReleaseAggregator(providers: [])
    /// The user's search sources, from search-sources.json in their put.io.
    public let searchSources: SourcesFileLoader
    /// The searcher in use has at least one source.
    @ObservationIgnored private var searcherHasSources = false
    /// A test's searcher stands in for the sources file (Get is offered with it).
    private var searcherOverridden = false
    @ObservationIgnored private var ratingsService: (any RatingsService)?
    @ObservationIgnored private let bundledTMDBToken: String?
    @ObservationIgnored private let ratingsCache: RatingsCache
    @ObservationIgnored private let chartsService: (any ChartsService)?
    @ObservationIgnored private var chartCache: [IMDbChart: [ChartEntry]] = [:]
    @ObservationIgnored private var episodeRatingsCache: [String: [Int: EpisodeRating]] = [:]
    @ObservationIgnored private var subtitleService: (any SubtitleService)?
    @ObservationIgnored private let bundledOpenSubtitlesKey: String?
    @ObservationIgnored private let bundledMDBListKey: String?
    @ObservationIgnored private var openSubtitlesLogin: OpenSubtitlesLogin?
    /// The read of put.io's settings.json under way (`readAccountSettings`), and the account generation it's for.
    @ObservationIgnored var accountSettingsRead: Task<Void, Never>?
    @ObservationIgnored private var accountSettingsReadAccount: Int?
    /// Writes to settings.json, one after another (each waits for the one before).
    @ObservationIgnored var accountSettingsWrites: Task<Void, Never>?
    /// Bumped by every OpenSubtitles change made here: a read of the file that spanned one doesn't undo it.
    @ObservationIgnored private var openSubtitlesChanges = 0
    /// Bumped by every write queued: only the last one marks the change as sent.
    @ObservationIgnored private var openSubtitlesSends = 0
    /// The file's account OpenSubtitles refused this session (a hash), so it isn't tried again at every refresh.
    @ObservationIgnored private var rejectedOpenSubtitlesAccount: Int?
    @ObservationIgnored private let subtitleCache: SubtitleFileCache

    public init(tokens: any TokenStore, defaults: UserDefaults = .standard, store: LocalStore, factory: ServiceFactory = .live,
                bundledTMDBToken: String? = nil, ratingsCache: RatingsCache = RatingsCache(fileURL: nil),
                introCache: IntroCache = IntroCache(fileURL: nil),
                bundledTraktClientID: String? = nil, bundledOpenSubtitlesKey: String? = nil, bundledMDBListKey: String? = nil,
                subtitleCache: SubtitleFileCache = SubtitleFileCache(directory: nil),
                libraryCache: LibraryCache = LibraryCache(fileURL: nil), latestFeedURL: URL? = nil, watchHistoryURL: URL? = nil, certificationsURL: URL? = nil,
                watchLogStore: (any WatchLogStore)? = nil, deviceName: String = "This device",
                searchSourcesTransport: any HTTPTransport = URLSessionTransport(),
                folderAccess: (any FolderAccessing)? = nil, profilesDirectory: URL? = StorageLocation.directory) {
        self.tokens = tokens
        watchLog = WatchLogSync(store: watchLogStore, deviceName: deviceName)
        profiles = Profiles(defaults: defaults, directory: profilesDirectory)
        self.userDefaults = defaults
        playbackEngines = PlaybackEngineMemory(defaults: defaults)
        self.store = store
        self.factory = factory
        let bundled = bundledTMDBToken?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bundledTMDBToken = (bundled?.isEmpty ?? true) ? nil : bundled
        self.usesBundledTMDB = self.bundledTMDBToken != nil
        self.ratingsCache = ratingsCache
        self.introCache = introCache
        let subtitlesKey = bundledOpenSubtitlesKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bundledOpenSubtitlesKey = (subtitlesKey?.isEmpty ?? true) ? nil : subtitlesKey
        self.usesBundledOpenSubtitles = self.bundledOpenSubtitlesKey != nil
        let mdblistKey = bundledMDBListKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.bundledMDBListKey = (mdblistKey?.isEmpty ?? true) ? nil : mdblistKey
        self.usesBundledMDBList = self.bundledMDBListKey != nil
        self.subtitleCache = subtitleCache
        let trakt = bundledTraktClientID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.chartsService = (trakt?.isEmpty ?? true) ? nil : trakt.map(factory.makeCharts)
        // A folder picked as the old AMDB/Movies or AMDB/TV goes back to the default (those are merged away).
        let loaded = AppSettings.load(from: defaults)
        let current = loaded.withoutOldFolderPicks()
        if current != loaded { current.save(to: defaults) }
        settings = current
        library = LibraryIndex(store: store, cache: libraryCache)
        // The app starts as the profile it held when it was last open (its lists and positions are what's kept here),
        // when that was one of this put.io account's.
        let account = tokens.read(.putio).map { Self.profilesAccountKey(token: $0, defaults: defaults) }
        let record = Self.appliedRecord(in: defaults)
        let applied = record.flatMap { $0.account == account ? $0 : nil }
        profilesAccountKey = account
        appliedProfileID = applied?.id
        appliedIsMain = applied?.isMain ?? true
        appliedIsKids = applied != nil && Self.appliedRecordIsKids(in: defaults)
        if !appliedIsMain { library.adoptWatchState(ProfileWatchState(), followsShared: false) }
        // The ratings kept here are the held profile's of this account only (a launch as another one, or as another
        // account's, starts without them); signed out, this device's own.
        signedOutRatings = store.initialSignedOutRatings
        if account == nil {
            ratings = signedOutRatings
        } else if let held = store.initialHeldRatings, held.account == account, held.profileID == applied?.id {
            ratings = held.ratings
        }
        ratingAsks = store.initialRatingAsks
        transfers = TransferMonitor(store: store)
        registry = SourceRegistry(
            tokens: tokens, store: store, defaults: defaults, factory: factory, library: library, deviceName: deviceName,
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0",
            folderAccess: folderAccess)
        myList = MyList(store: store, synced: watchLogStore,
                        account: applied.map { Self.myListAccount(profileID: $0.id, isMain: $0.isMain) } ?? MyListLog.account)
        downloads = DownloadsIndex(store: store)
        creditsMemory = CreditsMemory(store: store)
        latestFeed = LatestFeed(fileURL: latestFeedURL)
        imdbWatchlist = IMDbWatchlistModel(store: store)
        watchHistory = WatchHistory(fileURL: watchHistoryURL)
        certifications = CertificationStore(fileURL: certificationsURL)
        episodeAlerts = EpisodeAlerts(store: store)
        searchSources = SourcesFileLoader(defaults: defaults, transport: searchSourcesTransport)
        registry.onChange = { [weak self] in self?.sourcesChanged() }
        profiles.onForget = { [weak self] id in self?.forgetRatingAsks(of: id) }
        registry.migrateTokensToDeviceOnly()
        rebuild()
        resetStaleProfileAtLaunch(record: record, account: account)
        // Still nobody's since the last launch: held back from put.io before its profiles start, too.
        if account != nil, appliedProfileID == nil, defaults.bool(forKey: Self.unclaimedHistoryKey) { holdUnclaimedHistory() }
        // Opening as the main profile (no apply at launch): what this device gave another profile stays out of view.
        hideGivenHistory(showingMain: appliedIsMain, main: profiles.all.first(where: \.isMain))
    }

    /// The sources searched: the file's, without the ones switched off in Settings.
    public var enabledSearchSources: [SourceRecipe] {
        (searchSources.file?.sources ?? []).filter { settings.isSourceEnabled($0.id) }
    }

    /// Reads search-sources.json from put.io again (at most once an hour unless `force`), and searches with what it
    /// says from then on.
    public func reloadSearchSources(force: Bool = false) async {
        if await searchSources.load(putio: putio, force: force) { rebuildSearcher() }
    }

    private func rebuildSearcher() {
        let providers = enabledSearchSources.compactMap { factory.makeProvider($0) }
        searcherHasSources = !providers.isEmpty
        searcher = ReleaseAggregator(providers: providers, inspector: factory.fileLists) { [store] in
            await store.snapshot.badReleases
        }
    }

    public var isReady: Bool { catalog != nil && isSignedIn }

    /// The routing for one playback (see PlaybackPlan): put.io's codec info and conversion status, the setting, and
    /// what this device can do.
    public func playbackPlan(fileID: Int64, builtInAvailable: Bool, hardwareVP9: Bool, hardwareAV1: Bool) -> PlaybackPlan {
        let putio = putio
        let conversions = conversions
        return PlaybackPlan(fileID: fileID,
                            options: .init(preference: settings.unsupportedVideoPlayer, builtInAvailable: builtInAvailable,
                                           hardwareVP9: hardwareVP9, hardwareAV1: hardwareAV1),
                            memory: playbackEngines,
                            mediaInfo: { id in SourceID.isPutio(id) ? try? await putio?.mediaInfo(fileID: id) : nil },
                            needsConversion: { id in await conversions.needsConversion(fileID: id) })
    }
    /// Get & Watch, Versions, Get Whole Season, Get Next Episode and Smart Get are offered: put.io is connected, its
    /// search-sources.json was read, and at least one of its sources is switched on; never in a Kids profile. Observed
    /// by every screen.
    public var canGet: Bool {
        guard activeKids == nil else { return false }
        guard putio != nil else { return false }
        if searcherOverridden { return true }
        return !enabledSearchSources.isEmpty
    }

    public var releaseSearcher: any ReleaseSearching { searcher }
    /// At least one search source is set up and switched on.
    public var hasSearchSources: Bool { searcherHasSources }

    /// Signed in to put.io or Plex, or connected to another source. Everything else (browsing, title pages, My List,
    /// trailers) works without one.
    public var isSignedIn: Bool { putio != nil || library.isConnected || registry.plexAccount != nil }

    /// Saves the token put.io's sign-in page returned and reads the library and free space right away, so Home and
    /// Library fill in without a relaunch.
    public func signInToPutio(token: String) async {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return }
        setToken(token, for: .putio)
        async let library: Void = library.refresh()
        async let storage: Void = storage.refresh()
        _ = await (library, storage)
    }

    /// Forgets the put.io token and the library read with it; the app keeps working for browsing.
    public func signOutOfPutio() {
        setToken(nil, for: .putio)
    }

    public func token(_ key: TokenKey) -> String? { tokens.read(key) }

    public func setToken(_ value: String?, for key: TokenKey) {
        tokens.write(value, for: key)
        rebuild()
        // An OpenSubtitles key goes to put.io's settings.json too, for every device.
        if key == .opensubtitles { openSubtitlesChanged(.key) }
    }

    /// Saves the settings (Settings applies each change as it's made). Services are built from the tokens, not the
    /// settings, so nothing is rebuilt: a rebuild would stop a library update under way at every tap. What reads the
    /// settings at build time follows them (`applySettings`); the rest reads them where it's used.
    public func updateSettings(_ newSettings: AppSettings) {
        let old = settings
        settings = newSettings
        newSettings.save(to: userDefaults)
        guard hasBuilt else { return rebuild() }
        if newSettings.sources != old.sources { rebuildSearcher() }
        applySettings()
    }

    /// The parts set from the settings: where downloads go and what the library reads, Make Room, Keep One Version.
    private func applySettings() {
        transfers.layout = FolderLayout(settings: settings)
        transfers.room.isEnabled = settings.makeRoom
        transfers.keepOneVersion = settings.keepOneVersion
        library.scope = LibraryScope(layout: transfers.layout)
    }

    /// Files changed in put.io (file manager, trash, deletes): free space now, the library once the changes settle
    /// (a burst of moves refreshes it once).
    public func putioFilesChanged(settle: Duration = .seconds(2)) {
        Task { await storage.refresh() }
        filesChangedRefresh?.cancel()
        filesChangedRefresh = Task { [weak self] in
            try? await Task.sleep(for: settle)
            guard let self, !Task.isCancelled else { return }
            await library.refresh()
            await storage.refresh()
        }
    }

    /// Moves what older builds saved in AMDB/Movies and AMDB/TV into Movies and TV Series (`OldFolderMerge`), once
    /// per put.io account on this device, then reads the library again. Returns what it did (its `message` is for
    /// the user); nil when it already ran for this account, is running, or couldn't reach put.io.
    public func mergeOldFoldersIfNeeded() async -> OldFolderMergeReport? {
        guard mergesOldFolders, let putio, !oldFolderMergeRunning else { return nil }
        oldFolderMergeRunning = true
        defer { oldFolderMergeRunning = false }
        guard let account = try? await putio.accountInfo() else { return nil }
        let key = Self.oldFolderMergeKey(account)
        guard !userDefaults.bool(forKey: key) else { return nil }
        let report = await OldFolderMerge.run(putio: putio)
        // Folders picked in Settings that are the old ones go back to the defaults (they're merged, then removed).
        let known = await store.snapshot.folderIDs
        let oldIDs = report.oldFolderIDs.union([known["AMDB/Movies"], known["AMDB/TV"]].compactMap { $0 })
        let migrated = settings.withoutOldFolderPicks(oldIDs: oldIDs)
        if migrated != settings { updateSettings(migrated) }
        // Done for this account once nothing is left to merge; until then it runs again at the next launch.
        if report.finished { userDefaults.set(true, forKey: key) }
        if report.changedPutio {
            await FolderResolver.forgetAll(store: store)
            await library.refresh(afterChanges: true)
        }
        return report
    }

    /// Remembered per put.io account, so another account signing in on this device gets its own merge.
    static func oldFolderMergeKey(_ account: PutioAccount) -> String {
        "amdb.oldFoldersMerged." + (account.userId.map(String.init) ?? account.username.lowercased())
    }

    /// Connects a public IMDb watchlist from a link the user pasted. Returns what's wrong, or nil when it worked.
    public func connectIMDb(_ link: String, now: Date = Date()) async -> String? {
        // Guest keeps no IMDb link (and never touches main's).
        guard !isGuest else { return "Guest has no IMDb link." }
        guard let ref = IMDbListRef.parse(link) else {
            return "That doesn't look like an IMDb profile, watchlist or list link."
        }
        do {
            _ = try await factory.imdbLists.titles(ref, limit: 1)
        } catch IMDbWatchlistError.privateOrMissing {
            return "IMDb didn't share that watchlist. Make it public on imdb.com (Watchlist → Edit → Privacy: Public)."
        } catch {
            return "Couldn't reach IMDb. Try again in a moment."
        }
        let link = link.trimmingCharacters(in: .whitespacesAndNewlines)
        if !appliedIsMain, appliedProfileID != nil {
            guard var profile = appliedOtherProfile else { return "Couldn't save the link to this profile. Try again in a moment." }
            // Another profile's own watchlist: the main profile's link (the synced token) stays as it is.
            profile.imdbLink = link
            profile.imdbLinkAt = ProfileFile.rounded(now)
            await saveProfileLink(profile)
        } else {
            tokens.write(link, for: .imdb)
            rebuild()
        }
        await imdbWatchlist.load(force: true)
        Task { await loadWatchHistory(force: true) }
        return nil
    }

    /// Everything the user has watched: IMDb ratings and check-ins, and what they played here.
    public func watchedTitles() -> [WatchedTitle] {
        watchHistory.titles(played: library.playedTitles, seen: library.seenTitlesNotInLibrary)
    }

    /// Reads the IMDb watch history again when it's stale (or always, with `force`).
    public func loadWatchHistory(force: Bool = false) async {
        await watchHistory.load(played: library.playedTitles + library.seenTitlesNotInLibrary, force: force)
    }

    /// The IMDb watchlist and watch history, read again once they're 15 minutes old (or always, with `force`: Sync
    /// Now in Settings). The apps call it on coming back and every 15 minutes while open.
    public func syncIMDb(force: Bool = false) async {
        guard imdbWatchlist.isConnected else { return }
        await imdbWatchlist.load(force: force)
        await loadWatchHistory(force: force)
    }

    /// How often the apps call `syncIMDb` while open.
    public static let imdbSyncEvery: Duration = .seconds(15 * 60)

    public func disconnectIMDb() {
        // Guest has no link to remove: main's token is never touched from it.
        guard !isGuest else { return }
        if var profile = appliedOtherProfile {
            profile.imdbLink = nil
            profile.imdbLinkAt = ProfileFile.rounded(Date())
            // Gone at once; the upload follows.
            profiles.keep(profile)
            configureIMDb()
            Task { await saveProfileLink(profile) }
            return
        }
        tokens.write(nil, for: .imdb)
        rebuild()
    }

    /// The IMDb watchlist and history follow the link in use (`imdbLink`).
    func configureIMDb() {
        imdbWatchlist.configure(link: imdbLink, service: factory.imdbLists, catalog: catalog)
        watchHistory.configure(link: imdbLink, service: factory.imdbHistory, catalog: catalog)
    }

    /// Updates the library from put.io when automatic updates are on and it's older than the chosen interval
    /// (or always, when `force`). Returns whether it ran.
    @discardableResult
    public func refreshLibraryIfDue(force: Bool = false, now: Date = Date()) async -> Bool {
        // A video copied into (or the last one out of) the Documents folder meanwhile: On This iPhone comes or goes.
        await registry.checkDocuments()
        guard library.isConnected else { return false }
        let due = library.isStale(maxAge: TimeInterval(settings.libraryUpdateMinutes * 60), now: now)
        // Also when what the library reads changed (a new build, or a folder picked in Settings).
        guard force || (settings.libraryAutoUpdate && due) || library.lastUpdated == nil || library.needsRescan else { return false }
        // Asked for by the user: also retry files that had no TMDB match.
        await library.refresh(retryUnmatched: force, now: now)
        return true
    }

    /// Brings positions and Continue Watching up to date without a full library update (launch, the app coming back,
    /// Home appearing): sends positions put.io didn't get, reads what the user's other Apple devices played, then asks
    /// put.io for the current position of the files that matter (`LibraryIndex.positionCandidates`). Skipped when the
    /// last check was under `minInterval` seconds ago; a check already running is waited for instead.
    public func refreshContinueWatching(minInterval: TimeInterval = 0, now: Date = Date()) async {
        guard let task = continueWatchingCheck(minInterval: minInterval, now: now) else { return }
        await task.value
        if positionsCheck == task { positionsCheck = nil }
    }

    /// The check `refreshContinueWatching` waits for: the one running, or a new one (nil when it's not due).
    func continueWatchingCheck(minInterval: TimeInterval, now: Date) -> Task<Void, Never>? {
        // put.io's steps skip themselves without put.io; Up Next works for every source.
        guard library.isConnected else { return nil }
        // A device holding no profile yet, while its profiles start: whether what it has is the main profile's (and
        // its unsent positions go to put.io) or waits for a pick isn't known yet. The start's own check follows.
        if profilesStart != nil, appliedProfileID == nil { return nil }
        if let running = positionsCheck { return running }
        if let last = lastPositionsCheck, now.timeIntervalSince(last) < minInterval { return nil }
        lastPositionsCheck = now
        let task = Task {
            await library.sendPending()
            // Another profile is the app's: the main profile's positions still owed to put.io go now.
            if !appliedIsMain { await sendMainUnsent() }
            await syncWatchLog()
            await library.checkPositions(library.positionCandidates(log: watchLog.entries), now: now)
            await findUpNext(now: now)
        }
        positionsCheck = task
        return task
    }

    /// Asks TMDB what comes after each show's just-watched episode, for Continue Watching's Up Next cards (until it
    /// answers, the next file in put.io stands in). Episodes already being looked up are skipped.
    public func findUpNext(now: Date = Date()) async {
        for key in library.upNextToFind(now: now) where !upNextLookups.contains(key) {
            upNextLookups.insert(key)
            let found = await NextUpFinder.lookup(tmdbID: key.tmdbID, season: key.season, episode: key.episode,
                                                  catalog: catalog, library: library, today: now)
            upNextLookups.remove(key)
            library.noteUpNext(found, after: key, now: now)
        }
    }

    /// Reads the shared list of recent plays (and writes back what only this device had). It's kept per put.io
    /// account and per profile (`profileWatchLogAccount`), so the account is looked up first.
    public func syncWatchLog() async {
        guard watchLog.isEnabled, let putio else { return }
        if watchLog.account == nil {
            if watchLogBase == nil {
                guard let info = try? await putio.accountInfo() else { return }
                watchLogBase = WatchLog.account(for: info)
            }
            // Looked up after the wait: a profile applied meanwhile gets its own log, never the one before it.
            guard watchLog.account == nil, let base = watchLogBase else { return }
            watchLog.use(account: profileWatchLogAccount(base: base))
        }
        library.noteOtherDevices(watchLog.pull())
    }

    /// Players open now (the app's players tell: `playerOpened` / `playerClosed`).
    @ObservationIgnored var openPlayers: Set<ObjectIdentifier> = []

    /// A player opened (`player`: its identity). While one is open, the app's profile never changes under it.
    public func playerOpened(_ player: ObjectIdentifier) {
        openPlayers.insert(player)
    }

    /// The player closed, after its last save of the position.
    public func playerClosed(_ player: ObjectIdentifier) {
        openPlayers.remove(player)
        // Its last position is saved: nothing plays here any more.
        if openPlayers.isEmpty { library.notePlaybackEnded() }
    }

    /// A player is open, or one saved a position in the last two minutes.
    func isPlaying(now: Date = Date()) -> Bool {
        !openPlayers.isEmpty || library.isPlayingNow(now: now)
    }

    /// The app is leaving the screen: anything the shared list didn't get yet is written now, and the profile is saved.
    /// `keepAlive` runs the save as work the system lets finish once the app is in the background (the app passes
    /// `BackgroundSave.run`); by default it's a plain task.
    public func appWillLeave(keepAlive: (String, @escaping @MainActor () async -> Void) -> Void = { _, work in Task { await work() } }) {
        watchLog.flush()
        keepAlive("Save profile") { [weak self] in await self?.saveActiveProfileIfChanged() }
    }

    /// What "Organize library" would move, using `layout` (the Settings being edited).
    public func planOrganize(layout: FolderLayout) async throws -> OrganizePlan {
        guard let putio else { throw AppError.unauthorized(service: "putio") }
        if library.folderTree.isEmpty { await library.refresh() }
        return try await LibraryOrganizer.plan(entries: library.entries, layout: layout, putio: putio, store: store,
                                               tree: library.folderTree)
    }

    /// Moves the planned items, then re-reads the library so the new locations show up. Returns how many moved.
    public func applyOrganize(_ plan: OrganizePlan, layout: FolderLayout) async throws -> Int {
        guard let putio else { throw AppError.unauthorized(service: "putio") }
        let moved = try await LibraryOrganizer.apply(plan, layout: layout, putio: putio, store: store)
        await library.refresh()
        return moved
    }

    /// Saves the subtitle look without rebuilding services (safe mid-playback).
    public func updateSubtitleStyle(_ style: SubtitleStyle) {
        settings.subtitleStyle = style
        settings.save(to: userDefaults)
    }

    public func validateTMDB(_ token: String) async throws {
        try await factory.makeCatalog(token).validate()
    }

    /// Searches every source, picks by the Smart Get rule, and sends the winner to put.io. For an episode that's
    /// missing or weak (`SeasonFallback`), its season is searched too: when the pack is better, nothing is sent and
    /// the caller asks (`.seasonOffer`). `seasonEpisodes` (TMDB's count) sets the pack's size limit.
    public func smartGet(_ query: MediaQuery, target: TransferTarget, seasonEpisodes: Int? = nil) async -> SmartGetResult {
        guard activeKids == nil else { return .failed(.transport("Not available in this profile")) }
        let found = await smartPick(query, rule: settings.smartGet)
        if case let .episode(imdbID, title, season, episode) = query, SeasonFallback.isWeak(found.release) {
            let pack = await smartPick(.season(imdbID: imdbID, title: title, season: season),
                                       rule: SeasonFallback.packRule(settings.smartGet, episodes: seasonEpisodes))
            if let release = pack.release, SeasonFallback.prefersPack(release, over: found.release) {
                return .seasonOffer(SeasonOffer(pack: release, episode: found.release, season: season, episodeNumber: episode))
            }
            if found.release == nil {
                var reason = found.reason
                reason.seasonChecked = true
                return .noMatch(reason)
            }
        }
        guard let release = found.release else { return .noMatch(found.reason) }
        return await send(release, target: target)
    }

    /// The best release for `query` by `rule`, or why there's none.
    private func smartPick(_ query: MediaQuery, rule: SmartGetRule) async -> (release: Release?, reason: NoMatchReason) {
        var latest = ReleaseSnapshot()
        for await snapshot in searcher.stream(for: query) {
            latest = snapshot
            if snapshot.isComplete { break }
        }
        let fileLists = factory.fileLists
        let bad = await store.snapshot.badReleases
        let picked = await SmartPicker.pickChecked(latest.releases, rule: rule) { candidate in
            if ReleaseAggregator.isBlocked(candidate, bad) { return .knownBad }
            return await fileLists.rejection(for: candidate)
        }
        var leftovers = SmartPicker.leftovers(latest.releases, rule: rule)
        leftovers.fakes += picked.rejected + latest.hiddenCount
        var reason = NoMatchReason(subject: NoMatchReason.subject(of: query), found: latest.releases.count + latest.hiddenCount,
                                   leftovers: leftovers, unanswered: latest.failures.map(\.providerID), limitGB: rule.maxSizeGB)
        reason.noSources = !searcherHasSources
        return (picked.release, reason)
    }

    /// Sends a release Smart Get found (or offered) to put.io.
    public func send(_ release: Release, target: TransferTarget) async -> SmartGetResult {
        guard activeKids == nil else { return .failed(.transport("Not available in this profile")) }
        do {
            try await transfers.send(release, target: target)
            return .sent(release)
        } catch let already as AlreadyAdded {
            return .already(already)
        } catch let error as AppError {
            return .failed(error)
        } catch {
            return .failed(.transport(error.localizedDescription))
        }
    }

    /// Test seam: replace the release searcher built from settings.
    func overrideReleaseSearcher(_ searcher: any ReleaseSearching) {
        self.searcher = searcher
        searcherHasSources = true
        searcherOverridden = true
    }

    public func validateMDBList(_ key: String) async throws {
        try await factory.makeRatings(key).validate()
    }

    /// Whether title pages can show any outside scores: MDBList's (with a key) or Trakt's (bundled client ID).
    public var canFetchRatings: Bool { hasRatings || chartsService != nil }

    /// IMDb / Rotten Tomatoes / Metacritic / Letterboxd scores from MDBList plus Trakt's own, each served from the
    /// on-device cache when fresh. `imdbID` may be nil (TMDB has none for many shows): lookups then go by TMDB id.
    /// Nil when neither source is set up or answers.
    public func ratings(imdbID: String?, tmdbID: Int, kind: MediaKind) async -> Ratings? {
        async let mdblist = mdblistRatings(imdbID: imdbID, tmdbID: tmdbID, kind: kind)
        async let trakt = traktRatings(imdbID: imdbID, tmdbID: tmdbID, kind: kind)
        let (found, traktFound) = await (mdblist, trakt)
        guard let found else { return traktFound }
        return traktFound.map { found.merged(with: $0) } ?? found
    }

    private func mdblistRatings(imdbID: String?, tmdbID: Int, kind: MediaKind) async -> Ratings? {
        guard let ratingsService else { return nil }
        let key = RatingsCache.key(source: "mdblist", imdbID: imdbID, tmdbID: tmdbID, kind: kind)
        if let cached = await ratingsCache.fresh(key) { return cached }
        guard let fetched = try? await ratingsService.ratings(imdbID: imdbID, tmdbID: tmdbID, kind: kind) else { return nil }
        await ratingsCache.store(fetched, for: key)
        return fetched
    }

    private func traktRatings(imdbID: String?, tmdbID: Int, kind: MediaKind) async -> Ratings? {
        guard let chartsService else { return nil }
        let key = RatingsCache.key(source: "trakt", imdbID: imdbID, tmdbID: tmdbID, kind: kind)
        if let cached = await ratingsCache.fresh(key) { return cached }
        let fetched: Ratings
        do {
            fetched = Ratings(trakt: try await chartsService.rating(imdbID: imdbID, tmdbID: tmdbID, kind: kind))
        } catch {
            return nil
        }
        await ratingsCache.store(fetched, for: key)
        return fetched
    }

    /// IMDb chart entries, fetched once per app session.
    public func chart(_ chart: IMDbChart) async throws -> [ChartEntry] {
        if let cached = chartCache[chart] { return cached }
        guard let chartsService else { return [] }
        let entries = try await chartsService.chart(chart)
        chartCache[chart] = entries
        return entries
    }

    /// Last weekend's box office (Trakt); empty without a Trakt client ID.
    public func boxOffice() async throws -> [BoxOfficeEntry] {
        guard let chartsService else { return [] }
        return try await chartsService.boxOffice()
    }

    /// A natively playable trailer from IMDb, or nil (caller falls back to YouTube).
    public func trailer(imdbID: String) async -> TrailerVideo? {
        try? await factory.trailers.trailer(imdbID: imdbID)
    }

    /// IMDb score per episode for one season, cached for the app session. Empty on failure.
    public func episodeRatings(seriesIMDbID: String, season: Int) async -> [Int: EpisodeRating] {
        let key = "\(seriesIMDbID)-\(season)"
        if let cached = episodeRatingsCache[key] { return cached }
        guard let fetched = try? await factory.episodeRatings.ratings(seriesIMDbID: seriesIMDbID, season: season) else { return [:] }
        if !fetched.isEmpty { episodeRatingsCache[key] = fetched }
        return fetched
    }

    /// Subtitle search for one video, wired to the signed-in OpenSubtitles account and the file's hash.
    /// `includePutio` false: put.io's tracks are left to the player (Apple TV shows them in its own menu).
    /// - Parameter entry: what's playing; for another source's entry (a Jellyfin server's), that source's tracks are
    ///   listed and its original file is hashed for OpenSubtitles.
    public func subtitleFinder(for context: SubtitleContext, fileSize: Int64?, includePutio: Bool = true,
                               entry: LibraryEntry? = nil) -> SubtitleFinder {
        let language = settings.subtitleLanguages.first ?? Locale.current.language.languageCode?.identifier ?? "en"
        if let entry, !entry.isPutio {
            let source = library.source(for: entry)
            // The source's subtitle and file URLs carry its token: nothing of them is kept in the shared URL cache.
            let transport = URLSessionTransport(session: UncachedSession.shared)
            let tracks = source.flatMap { source in
                includePutio ? PutioSubtitleSource.tracks(of: source, entry: entry, fetch: { url in
                    let data = try await HTTPRequester(service: "subtitles", transport: transport).data(URLRequest(url: url))
                    return SubtitleText.decode(data)
                }) : nil
            }
            return SubtitleFinder(context: context, service: subtitleService, putio: tracks, store: store, cache: subtitleCache,
                                  language: language, preferredLanguages: settings.subtitleLanguages,
                                  signedIn: openSubtitlesUser != nil, session: { [weak self] in await self?.openSubtitlesSession() },
                                  hasher: source.flatMap { PutioSubtitleSource.hasher(of: $0, entry: entry, transport: transport) },
                                  sourceName: source?.displayName ?? "the server", remembersChoices: !isGuest)
        }
        // put.io's subtitles and file only for put.io's files.
        let putio = SourceID.isPutio(context.fileID) ? putio : nil
        let hasher: (@Sendable () async -> String?)? = putio.flatMap { putio in
            guard let size = fileSize else { return nil }
            return {
                guard let url = try? await putio.originalURL(fileID: context.fileID) else { return nil }
                return try? await OpenSubtitlesHash.compute(url: url, size: size, transport: URLSessionTransport())
            }
        }
        let source = putio.flatMap { putio in includePutio ? putio : nil }.map { putio in
            PutioSubtitleSource(list: { try await putio.subtitles(fileID: context.fileID) },
                                text: { try await putio.subtitleText(fileID: context.fileID, key: $0) })
        }
        return SubtitleFinder(context: context, service: subtitleService, putio: source, store: store, cache: subtitleCache,
                              language: language, preferredLanguages: settings.subtitleLanguages,
                              signedIn: openSubtitlesUser != nil, session: { [weak self] in await self?.openSubtitlesSession() },
                              hasher: hasher, remembersChoices: !isGuest)
    }

    /// The subtitles a download starts with: the active profile's languages (none: Off) and what finds the file.
    public func offlineSubtitleState(fileName: String?, fileSize: Int64?) -> OfflineSubtitleState {
        OfflineSubtitleState(languages: OfflineSubtitleState.languages(profile: settings.subtitleLanguages),
                             fileName: fileName, fileSize: fileSize)
    }

    private static let quotaDayKey = "openSubtitlesQuotaReachedAt"
    @ObservationIgnored private var savingSubtitles: Set<Int64> = []
    @ObservationIgnored private let openSubtitlesGate = OpenSubtitlesGate()

    /// A finished download's subtitles, saved next to it (`OfflineSubtitleSaver`): put.io's track in each of the
    /// languages it was started with, else the best OpenSubtitles match. `retry` is the launch pass, which looks
    /// again only when something is missing, and at most once a day per download; the first run (`retry` false) is
    /// when the download finishes. OpenSubtitles isn't asked on a day it said the daily downloads are used up.
    public func saveOfflineSubtitles(fileID: Int64, retry: Bool = false, now: Date = Date()) async {
        guard !savingSubtitles.contains(fileID), let record = downloads.record(fileID: fileID),
              case .done = record.state, let state = record.subtitles, SourceID.isPutio(fileID),
              !state.languages.isEmpty else { return }
        let missing = OfflineSubtitleSaver.missing(state.languages, fileID: fileID, cache: subtitleCache)
        // A language nobody has is looked for on a few days only.
        let wanted = OfflineSubtitlePlan.stillTried(missing, tries: state.tries)
        guard !wanted.isEmpty else { return }
        if retry { guard OfflineSubtitlePlan.mayRetry(triedAt: state.triedAt, now: now) else { return } }
        savingSubtitles.insert(fileID)
        defer { savingSubtitles.remove(fileID) }
        // Today is this download's day before the run starts: a run cut short (the app closed) isn't repeated at every launch.
        await downloads.update(fileID: fileID) { $0.subtitles?.triedAt = now }
        let hasher: (@Sendable () async -> String?)? = putio.flatMap { putio in
            guard let size = state.fileSize else { return nil }
            return {
                guard let url = try? await putio.originalURL(fileID: fileID) else { return nil }
                return try? await OpenSubtitlesHash.compute(url: url, size: size, transport: URLSessionTransport())
            }
        }
        let source = putio.map { putio in
            PutioSubtitleSource(list: { try await putio.subtitles(fileID: fileID) },
                                text: { try await putio.subtitleText(fileID: fileID, key: $0) })
        }
        let saver = OfflineSubtitleSaver(putio: source, service: subtitleService,
                                         session: { [weak self] in await self?.openSubtitlesSession() }, hasher: hasher,
                                         cache: subtitleCache, store: store, gate: openSubtitlesGate,
                                         remembersChoices: { [weak self] in !(self?.isGuest ?? false) })
        let context = SubtitleContext(fileID: fileID, fileName: state.fileName ?? record.title, title: record.title,
                                      tmdbID: record.tmdbID, kind: record.kind, season: record.season, episode: record.episode)
        let defaults = userDefaults
        // Still a finished download of this device: removed or cancelled meanwhile, nothing may be left behind.
        let wantedStill: @MainActor () -> Bool = { [weak self] in
            guard let record = self?.downloads.record(fileID: fileID), case .done = record.state else { return false }
            return true
        }
        let outcome = await saver.save(
            context, languages: wanted,
            mayAskOpenSubtitles: { OfflineSubtitlePlan.mayAskOpenSubtitles(quotaReachedAt: defaults.object(forKey: Self.quotaDayKey) as? Date, now: now) },
            isWanted: wantedStill, onQuotaReached: { defaults.set(now, forKey: Self.quotaDayKey) })
        guard wantedStill() else {
            subtitleCache.removePutio(fileID: fileID)
            return
        }
        // A try counts for a language only when OpenSubtitles answered its search; nothing missing: nothing more to try.
        await downloads.update(fileID: fileID) {
            for language in outcome.answered where outcome.missing.contains(where: { OfflineSubtitlePlan.key($0) == language }) {
                $0.subtitles?.tries[language, default: 0] += 1
            }
            if outcome.missing.isEmpty { $0.subtitles?.triedAt = nil }
        }
    }

    /// At launch: finished downloads still missing subtitle languages get another try (once a day each).
    public func retryOfflineSubtitles(now: Date = Date()) async {
        for record in downloads.finished where record.subtitles != nil {
            await saveOfflineSubtitles(fileID: record.fileID, retry: true, now: now)
        }
    }

    /// Deletes the put.io subtitles saved for a file's offline copy (the copy was deleted outside the app).
    public func removeOfflineSubtitles(fileID: Int64) {
        subtitleCache.removePutio(fileID: fileID)
    }

    /// Signs in to OpenSubtitles and saves the account in put.io's settings.json, so every device uses it (the
    /// Keychain keeps a copy; without put.io, only there).
    public func signInToOpenSubtitles(username: String, password: String) async throws -> OpenSubtitlesLogin {
        guard let subtitleService else { throw OpenSubtitlesError.badCredentials }
        let login = try await subtitleService.login(username: username, password: password)
        tokens.write(username, for: .opensubtitlesUsername)
        tokens.write(password, for: .opensubtitlesPassword)
        openSubtitlesUser = username
        openSubtitlesLogin = login
        openSubtitlesFileRejected = false
        rejectedOpenSubtitlesAccount = nil
        noteSubtitleTokens()
        openSubtitlesChanged(.account)
        return login
    }

    /// Signs out here and removes the account from put.io's settings.json (the key and anything else in it stay).
    public func signOutOfOpenSubtitles() {
        tokens.write(nil, for: .opensubtitlesUsername)
        tokens.write(nil, for: .opensubtitlesPassword)
        openSubtitlesUser = nil
        openSubtitlesLogin = nil
        openSubtitlesFileRejected = false
        noteSubtitleTokens()
        openSubtitlesChanged(.account)
    }

    // MARK: OpenSubtitles in put.io's settings.json

    /// The parts of the OpenSubtitles settings a change here touched (and put.io may not have yet).
    enum OpenSubtitlesPart: String, CaseIterable, Sendable { case key, account }

    /// Per device: the parts changed here that put.io's settings.json didn't get yet (its write failed).
    static let openSubtitlesUnsentKey = "amdb.openSubtitles.unsent"

    private var unsentOpenSubtitles: Set<OpenSubtitlesPart> {
        get { Set((userDefaults.stringArray(forKey: Self.openSubtitlesUnsentKey) ?? []).compactMap(OpenSubtitlesPart.init)) }
        set { userDefaults.set(newValue.isEmpty ? nil : newValue.map(\.rawValue).sorted(), forKey: Self.openSubtitlesUnsentKey) }
    }

    /// A change made here goes to put.io's settings.json.
    private func openSubtitlesChanged(_ part: OpenSubtitlesPart) {
        openSubtitlesChanges += 1
        sendOpenSubtitles([part])
    }

    /// Writes this device's OpenSubtitles parts (as the Keychain has them now) into put.io's settings.json, after the
    /// writes before it. Not sent (put.io failed): marked, and sent before the next read takes the file's. Without
    /// put.io (media servers only) there's no file: the Keychain alone keeps them.
    private func sendOpenSubtitles(_ parts: Set<OpenSubtitlesPart>) {
        guard let putio, !parts.isEmpty else { return }
        unsentOpenSubtitles.formUnion(parts)
        openSubtitlesSends += 1
        let send = openSubtitlesSends
        let account = profilesAccountGeneration
        let (key, username, password) = (tokens.read(.opensubtitles), tokens.read(.opensubtitlesUsername),
                                         tokens.read(.opensubtitlesPassword))
        let previous = accountSettingsWrites
        accountSettingsWrites = Task { [weak self] in
            await previous?.value
            let sent = (try? await ProfileStore(putio: putio).updateAccountSettings { settings in
                if parts.contains(.key) { settings.openSubtitles.apiKey = key }
                if parts.contains(.account) {
                    settings.openSubtitles.username = username
                    settings.openSubtitles.password = password
                }
            }) != nil
            // A newer change queued meanwhile is still to be sent.
            guard sent, let self, account == self.profilesAccountGeneration, send == self.openSubtitlesSends else { return }
            self.unsentOpenSubtitles = []
        }
    }

    /// Reads put.io's settings.json (the profiles starting or refreshing; nothing waits for it) and puts its
    /// OpenSubtitles key and account in place. One read at a time per put.io account.
    func readAccountSettings() {
        guard let putio else { return }
        let account = profilesAccountGeneration
        if accountSettingsRead != nil, accountSettingsReadAccount == account { return }
        accountSettingsReadAccount = account
        accountSettingsRead = Task { [weak self] in
            await self?.loadAccountSettings(putio: putio, account: account)
            if let self, self.accountSettingsReadAccount == account { self.accountSettingsRead = nil }
        }
    }

    /// When put.io answers, the file wins over the Keychain copy; when it doesn't, the Keychain copy stands. No file
    /// yet: what this device has (from before the file) starts it.
    private func loadAccountSettings(putio: any PutioService, account: Int) async {
        // What changed here goes first, so the file read after has it.
        await accountSettingsWrites?.value
        if !unsentOpenSubtitles.isEmpty {
            sendOpenSubtitles(unsentOpenSubtitles)
            await accountSettingsWrites?.value
            guard unsentOpenSubtitles.isEmpty else { return }
        }
        let changes = openSubtitlesChanges
        let read: AccountSettings?
        do { read = try await ProfileStore(putio: putio).accountSettings() } catch { return }
        guard account == profilesAccountGeneration, changes == openSubtitlesChanges else { return }
        guard let read else {
            var parts: Set<OpenSubtitlesPart> = []
            if tokens.read(.opensubtitles) != nil { parts.insert(.key) }
            if tokens.read(.opensubtitlesUsername) != nil, tokens.read(.opensubtitlesPassword) != nil { parts.insert(.account) }
            sendOpenSubtitles(parts)
            return
        }
        await adoptOpenSubtitles(read.openSubtitles, changes: changes)
    }

    /// The file's OpenSubtitles key and account become this device's (the Keychain keeps a copy). A new account is
    /// signed in to at once, so search and offline subtitles use it without a relaunch; one OpenSubtitles refuses is
    /// said in Settings (`openSubtitlesFileRejected`), and the file stays.
    private func adoptOpenSubtitles(_ file: AccountSettings.OpenSubtitles, changes: Int) async {
        if tokens.read(.opensubtitles) != file.apiKey {
            // None in the file: the bundled key, when the app has one.
            tokens.write(file.apiKey, for: .opensubtitles)
            rebuildSubtitles()
        }
        guard let username = file.username, let password = file.password else {
            tokens.write(nil, for: .opensubtitlesUsername)
            tokens.write(nil, for: .opensubtitlesPassword)
            openSubtitlesUser = nil
            openSubtitlesLogin = nil
            openSubtitlesFileRejected = false
            noteSubtitleTokens()
            return
        }
        let same = tokens.read(.opensubtitlesUsername) == username && tokens.read(.opensubtitlesPassword) == password
        var hasher = Hasher()
        hasher.combine(username)
        hasher.combine(password)
        let fingerprint = hasher.finalize()
        // Already this device's (signed in when next needed), or refused already this session.
        guard !same, fingerprint != rejectedOpenSubtitlesAccount else { return noteSubtitleTokens() }
        tokens.write(username, for: .opensubtitlesUsername)
        tokens.write(password, for: .opensubtitlesPassword)
        openSubtitlesUser = username
        openSubtitlesLogin = nil
        openSubtitlesFileRejected = false
        noteSubtitleTokens()
        guard let subtitleService else { return }
        do {
            let login = try await subtitleService.login(username: username, password: password)
            guard changes == openSubtitlesChanges, openSubtitlesUser == username else { return }
            openSubtitlesLogin = login
        } catch OpenSubtitlesError.badCredentials {
            guard changes == openSubtitlesChanges, openSubtitlesUser == username else { return }
            rejectedOpenSubtitlesAccount = fingerprint
            tokens.write(nil, for: .opensubtitlesUsername)
            tokens.write(nil, for: .opensubtitlesPassword)
            openSubtitlesUser = nil
            openSubtitlesFileRejected = true
            noteSubtitleTokens()
        } catch {
            // OpenSubtitles couldn't be reached: the account stays, signed in to when next needed.
        }
    }

    /// The OpenSubtitles keys were written here: the iCloud Keychain check (`reloadSyncedTokens`) doesn't take them
    /// for keys that arrived from another device.
    private func noteSubtitleTokens() {
        for key in [TokenKey.opensubtitles, .opensubtitlesUsername, .opensubtitlesPassword] { lastTokens[key] = tokens.read(key) }
    }

    /// The OpenSubtitles client for the key in use (the Keychain's, else the bundled one).
    private func rebuildSubtitles() {
        subtitleService = (tokens.read(.opensubtitles) ?? bundledOpenSubtitlesKey).map(factory.makeSubtitles)
        hasSubtitleSearch = subtitleService != nil
        openSubtitlesUser = tokens.read(.opensubtitlesUsername)
        openSubtitlesLogin = nil
    }

    /// Signed-in session for downloads; signs in again with the saved account when needed. Nil when signed out.
    func openSubtitlesSession() async -> OpenSubtitlesLogin? {
        if let openSubtitlesLogin { return openSubtitlesLogin }
        guard let subtitleService, let username = tokens.read(.opensubtitlesUsername),
              let password = tokens.read(.opensubtitlesPassword),
              let login = try? await subtitleService.login(username: username, password: password) else { return nil }
        openSubtitlesLogin = login
        return login
    }

    /// MyMoviz's latest lists for the Movies / TV Shows tabs; at most every six hours unless forced.
    public func refreshLatestFeed(force: Bool = false) async {
        await latestFeed.load(sources: factory.latestLists, catalog: catalog, force: force)
    }

    public func notePlayed(_ title: PlayedTitle) async {
        // The built-in Guest keeps nothing.
        guard !isGuest else { return }
        await store.update { $0.lastPlayed = title }
    }

    /// Lowercased infohashes of finished put.io transfers, used to pin "already in put.io" versions.
    public func completedHashes() async -> Set<String> {
        guard let putio, let transfers = try? await putio.transfers() else { return [] }
        return Set(transfers.compactMap { transfer in
            guard case .completed = TransferPhase(transfer) else { return nil }
            return transfer.hash?.lowercased()
        })
    }

    /// Keys and links that arrived through iCloud Keychain since launch (e.g. IMDb connected on the iPhone, read on
    /// the Apple TV): rebuilds the services when any changed. Returns whether something changed.
    @discardableResult
    public func reloadSyncedTokens() -> Bool {
        guard currentTokens() != lastTokens else { return false }
        rebuild()
        return true
    }

    private func currentTokens() -> [TokenKey: String] {
        var values: [TokenKey: String] = [:]
        for key in TokenKey.allCases { values[key] = tokens.read(key) }
        return values
    }

    /// A Jellyfin server or the Plex account was added or removed (or a Plex server hidden): only the library's sources change (nothing else is rebuilt: an
    /// OpenSubtitles session, conversions, storage and the watchlist stay), and the library is read again at once, not
    /// after an update that was already running for the old sources (`LibraryIndex.refresh`).
    private func sourcesChanged() {
        library.configure(sources: registry.sources(putio: putio), putio: putio, catalog: catalog)
        Task { await library.refresh() }
    }

    private func rebuild() {
        // Another put.io account (or none): its own list of recent plays, looked up again by the next check.
        let putioChanged = hasBuilt && lastTokens[.putio] != tokens.read(.putio)
        let putioTokenChanged = lastTokens[.putio] != tokens.read(.putio)
        if putioTokenChanged {
            // Its own search sources too (read again once the app is ready); not at launch, when the copy kept is theirs.
            if !lastTokens.isEmpty { searchSources.forgetFile() }
            watchLog.use(account: nil)
            lastPositionsCheck = nil
            // A check still asking the old account about its files would write their positions into the new one's.
            positionsCheck?.cancel()
            positionsCheck = nil
        }
        lastTokens = currentTokens()
        putio = tokens.read(.putio).map(factory.makePutio)
        catalog = (tokens.read(.tmdb) ?? bundledTMDBToken).map(factory.makeCatalog)
        let lookup: (@Sendable (TitleRef) async throws -> AgeRating?)? = catalog.map { catalog in
            { @Sendable ref in try await catalog.ageRating(ref.kind, id: ref.tmdbID) }
        }
        certifications.configure(lookup: lookup)
        ratingsService = (tokens.read(.mdblist) ?? bundledMDBListKey).map(factory.makeRatings)
        rebuildSubtitles()
        hasRatings = ratingsService != nil
        lists.use((tokens.read(.mdblist) ?? bundledMDBListKey).map(factory.makeLists))
        rebuildSearcher()
        // Before the library drops the old account's files: the profile's last changes are kept, and another
        // profile's state gives way to the main one's.
        if putioChanged { leaveProfiles() }
        // Another put.io account's settings.json: nothing of the old one's is still to be sent or said.
        if putioChanged {
            unsentOpenSubtitles = []
            rejectedOpenSubtitlesAccount = nil
            openSubtitlesFileRejected = false
        }
        library.configure(sources: registry.sources(putio: putio), putio: putio, catalog: catalog,
                          putioAccountChanged: putioChanged)
        hasBuilt = true
        storage.configure(putio: putio)
        conversions.configure(putio: putio)
        episodeAlerts.configure(catalog: catalog)
        // Only when put.io itself changed: settings saves (a profile being applied among them) leave profiles alone.
        if putioTokenChanged { configureProfiles(accountChanged: putioChanged) }
        configureIMDb()
        transfers.configure(putio: putio, library: library)
        transfers.room.watchLog = { [weak self] in self?.watchLog.entries ?? [] }
        applySettings()
    }
}
