import AMDBCore
import AMDBKit
import Foundation

/// `-demo` swaps in fake services so every screen can be exercised without credentials.
/// `-demoScreen title|title-resume|show|versions|search|library|movies|player|profiles` opens a screen at launch
/// (also `profile-add`; Apple TV also `profile-edit`). `-demoProfiles`: the demo put.io holds three profiles (on Apple TV,
/// Who's watching? at launch). `-demoWhoIsWatching`: Who's watching? with the demo's one profile too (without it the
/// demo opens straight into the app). `-demoUnclaimedHistory`: this device's history waits for a profile, so Add
/// Profile offers "Start with this device's watch history". `-demoKids`: the demo's Kids profile is a Kids profile
/// (13), the parent PIN is 1234, and it implies `-demoProfiles`. `-demoKidsNoPin`: the same, but no PIN was ever set
/// (a Kids profile made on another device or by an older build). `-demoManyProfiles`: five more profiles (P4–P8).
/// `-demoProfiles <n>`: `n` profiles in all (the demo's three, then P4…Pn; up to `Profiles.maxProfiles`), Guest after.
enum DemoMode {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("-demo") }

    static var screen: String? { value(after: "-demoScreen") }

    /// `-demoFull`: put.io has only 1.5 GB free and a Movies folder with two movies, so Get & Watch offers to make room.
    static var isFull: Bool { ProcessInfo.processInfo.arguments.contains("-demoFull") }

    /// `-demoFailed`: three movies are being got and each fails the first time (with `-demoFull`, the last two for lack
    /// of space); tried again, they download.
    static var hasFailures: Bool { ProcessInfo.processInfo.arguments.contains("-demoFailed") }

    /// `-demoSeasonGet [N]`: Severance's Season N (2 by default) is downloading as one pack (slowly), so the season
    /// line and the episodes' clocks show.
    static var getsSeason: Bool { ProcessInfo.processInfo.arguments.contains("-demoSeasonGet") }
    static var seasonGot: Int { value(after: "-demoSeasonGet").flatMap(Int.init) ?? 2 }

    /// `-demoUpdating`: the library-update indicator stays up (as while put.io is being read), to check where it fits.
    static var showsLibraryUpdate: Bool { isEnabled && ProcessInfo.processInfo.arguments.contains("-demoUpdating") }

    /// `-demoNoSourcesFile`: the demo put.io has no search-sources.json, so Get & Watch and Versions don't show.
    static var hasNoSourcesFile: Bool { ProcessInfo.processInfo.arguments.contains("-demoNoSourcesFile") }

    /// `-demoNoEpisodes`: sources have whole seasons but no single episodes, so Get asks about the season.
    static var hasNoEpisodes: Bool { ProcessInfo.processInfo.arguments.contains("-demoNoEpisodes") }

    /// `-demoManyVersions`: a popular title's long list of versions, named the ways sources name them.
    static var hasManyVersions: Bool { ProcessInfo.processInfo.arguments.contains("-demoManyVersions") }

    /// `-demoUpNextGet`: Severance S2 E4 is watched to the end and S2 E5 isn't in put.io, so the show's page offers
    /// "Get S2 E5" (and the whole season beside it).
    static var upNextGet: Bool { ProcessInfo.processInfo.arguments.contains("-demoUpNextGet") }

    /// `-demoOnboarding`: the first-launch setup screen, though the demo accounts are connected (iPhone and iPad).
    static var showsOnboarding: Bool { isEnabled && ProcessInfo.processInfo.arguments.contains("-demoOnboarding") }

    /// `-demoPlayURL <url>` (with `-demoScreen player-url`): a test video (e.g. from a local server) played through
    /// the app's player routing as a demo file: put.io's "stream" and its original file are both this URL, so a file
    /// Apple's player can't play falls back to the built-in player. `-demoCodecs mpeg4,mp3` makes put.io report its
    /// codecs (and that it needs converting), which sends it straight to the built-in player.
    static var playURL: URL? { value(after: "-demoPlayURL").flatMap(URL.init(string:)) }
    static var playCodecs: [String]? { value(after: "-demoCodecs").map { $0.split(separator: ",").map(String.init) } }
    static let playFileID: Int64 = 7777
    /// `-demoLinkPort <port>`: Now on TV between an Apple TV simulator and an iPhone one, without looking on the network.
    static var linkPort: UInt16? { isEnabled ? value(after: "-demoLinkPort").flatMap(UInt16.init) : nil }
    static let linkTVID = "demo-tv"
    /// `-demoLights`: House Lights sees a pretend home.
    static var hasLights: Bool { isEnabled && ProcessInfo.processInfo.arguments.contains("-demoLights") }

    /// `-demoSubtitleLanguages fr,en`: the preferred subtitle languages at launch.
    static var subtitleLanguages: [String]? { value(after: "-demoSubtitleLanguages").map { $0.split(separator: ",").map(String.init) } }

    private static func value(after flag: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let index = args.firstIndex(of: flag), index + 1 < args.count else { return nil }
        return args[index + 1]
    }

    /// `-demoCreditsAt <seconds>`: where the demo's server says the credits start (a Plex or Jellyfin marker), for
    /// the demo episode's Next Episode card.
    static var creditsAt: Double? { isEnabled ? value(after: "-demoCreditsAt").flatMap(Double.init) : nil }

    /// `-demoIntro <start>-<end>` (e.g. `5-40`, in seconds): where the demo's server says the playing episode's intro
    /// is (a Plex or Jellyfin marker), for Skip Intro. Episodes only, as everywhere (`-demoScreen player-episode`; on
    /// Apple TV also `player`, and `player-url`, which plays as an episode when this is given).
    static var introRange: ClosedRange<Double>? {
        guard isEnabled, let text = value(after: "-demoIntro") else { return nil }
        let parts = text.split(separator: "-").compactMap { Double($0) }
        guard parts.count == 2, parts[0] < parts[1] else { return nil }
        return parts[0]...parts[1]
    }

    /// `-demoSkipIntros`: Settings → Skip intros automatically is on at launch.
    static var skipsIntros: Bool { isEnabled && ProcessInfo.processInfo.arguments.contains("-demoSkipIntros") }

    /// `-demoStream`: `-demoScreen player-episode` plays put.io's stream in Apple's player, not the demo's download of
    /// the episode (which the built-in player plays).
    static var playsStream: Bool { isEnabled && ProcessInfo.processInfo.arguments.contains("-demoStream") }

    /// `-demoSlowStart`: Apple's player seeks to the starting point 3 s after the stream is ready, as on a slow
    /// connection (playing from 0:00 until then), so a UI test sees what happens before a resume lands.
    static var slowStartSeek: Bool { isEnabled && ProcessInfo.processInfo.arguments.contains("-demoSlowStart") }

    /// `-demoStreamFails`: the pretend stream download (the Simulator can't make real ones) fails part-way, so the
    /// download falls back to the original file.
    static var streamFails: Bool { isEnabled && ProcessInfo.processInfo.arguments.contains("-demoStreamFails") }
    /// `-demoRemovedDownload`: the seeded Severance download's files were deleted outside the app.
    static var removesDownload: Bool { isEnabled && ProcessInfo.processInfo.arguments.contains("-demoRemovedDownload") }
    /// Where the seeded finished download says it is (nothing is there; demo downloads play the demo stream).
    static let seededDownloadPath = "Library/demo.movpkg"
    /// The size a seeded demo download reports (about 1.2 GB).
    static let seededDownloadSize: Int64 = 1_200_000_000
    /// `-demoSecondCopy`: a second copy of Severance S2 E4 (the downloaded episode) is in the demo put.io.
    static var hasSecondCopy: Bool { isEnabled && ProcessInfo.processInfo.arguments.contains("-demoSecondCopy") }
    static let secondCopyID: Int64 = 8
    /// `-demoDownloadGroups`: finished downloads of one movie (Heat) and three episodes of Severance, plus a waiting
    /// one that the Library row leaves out.
    static var hasDownloadGroups: Bool { isEnabled && ProcessInfo.processInfo.arguments.contains("-demoDownloadGroups") }
    /// `-demoSlowDownloads`: the pretend stream downloads take about a minute (2% a second), so the queue, Pause and
    /// Resume can be watched.
    static var slowDownloads: Bool { isEnabled && ProcessInfo.processInfo.arguments.contains("-demoSlowDownloads") }
    /// `-demoScreen download-queue` (with `-demoPlayURL`, so the Simulator offers downloads): these five files are
    /// asked for at once, in this order, and the Downloads page opens (3 download, 2 wait).
    static let queueFileIDs: [Int64] = [1, 3, 4, 5, 6]

    static var playFile: PutioFile? {
        playURL.map { PutioFile(id: playFileID, name: $0.lastPathComponent, fileType: "VIDEO", size: 50_000_000) }
    }

    /// -demoKids: the demo's "Kids" profile is a Kids profile, 13 this month, and the parent PIN is 1234 (implies -demoProfiles).
    static var hasKids: Bool { ProcessInfo.processInfo.arguments.contains("-demoKids") || hasKidsWithoutPin }

    /// -demoKidsNoPin: -demoKids with no parent PIN set.
    static var hasKidsWithoutPin: Bool { ProcessInfo.processInfo.arguments.contains("-demoKidsNoPin") }

    /// -demoManyProfiles: five more profiles (P4–P8) beside the demo's three (implies -demoProfiles).
    static var hasManyProfiles: Bool { ProcessInfo.processInfo.arguments.contains("-demoManyProfiles") }

    static var hasProfiles: Bool { ProcessInfo.processInfo.arguments.contains("-demoProfiles") || hasKids || hasManyProfiles }

    /// How many profiles the demo put.io holds: `-demoProfiles <n>` (3 to `Profiles.maxProfiles`), else 8 with
    /// `-demoManyProfiles`, else the demo's three.
    static var profileCount: Int {
        if let count = value(after: "-demoProfiles").flatMap(Int.init) { return min(max(count, 3), Profiles.maxProfiles) }
        return hasManyProfiles ? 8 : 3
    }

    static var asksWithOneProfile: Bool { ProcessInfo.processInfo.arguments.contains("-demoWhoIsWatching") }

    /// `-demoSlowProfiles`: put.io's profiles folder takes 1.5 s to list and each profile file 1.5–3.5 s to read, so
    /// "Getting your profiles…" and its bar can be watched (with `-demoProfiles` or `-demoManyProfiles`).
    static var slowProfiles: Bool { isEnabled && ProcessInfo.processInfo.arguments.contains("-demoSlowProfiles") }
    /// `-demoProfilesFail`: put.io's profiles folder can't be read for the first `profilesFailFor` seconds after launch
    /// (with `-demoProfiles`), so "Couldn't load your profiles." shows, and Try Again works after that.
    static var profilesFail: Bool { isEnabled && ProcessInfo.processInfo.arguments.contains("-demoProfilesFail") }
    static let profilesFailFor: TimeInterval = 8
    static var hasUnclaimedHistory: Bool { ProcessInfo.processInfo.arguments.contains("-demoUnclaimedHistory") }
    /// `-demoSubtitlesFile`: the demo put.io's profiles folder has a settings.json with an OpenSubtitles account
    /// ("tester", as another device saved it), so the app signs in to it by itself. `-demoSubtitlesFileWrong`: its
    /// password is one OpenSubtitles refuses ("Wrong username or password." in Settings).
    static var subtitlesFile: AccountSettings? {
        let args = ProcessInfo.processInfo.arguments
        guard isEnabled, args.contains("-demoSubtitlesFile") || args.contains("-demoSubtitlesFileWrong") else { return nil }
        var settings = AccountSettings()
        settings.openSubtitles.username = "tester"
        settings.openSubtitles.password = args.contains("-demoSubtitlesFileWrong") ? DemoSubtitles.wrongPassword : "pw"
        return settings
    }

    /// `-demoNextResume`: Severance S2 E5 has a saved position, so the episode autoplay starts asks where to start.
    static var nextResumes: Bool { ProcessInfo.processInfo.arguments.contains("-demoNextResume") }

    /// `-demoRatings`: the profile has rated the first demo movie 8 (its page shows "★ 8 Your rating"). Once the
    /// profile is applied (`startProfiles`): a rating belongs to it.
    @MainActor static func seedRatings(_ app: AppModel) {
        guard isEnabled, ProcessInfo.processInfo.arguments.contains("-demoRatings"),
              let key = TitleMarks.key(tmdbID: DemoCatalog.movies[0].tmdbID, kind: .movie, season: nil, episode: nil),
              app.ratings[key] == nil else { return }
        app.rate(key: key, value: 8)
    }

    @MainActor static func makeModel() -> AppModel {
        // `-demoResetSettings`: the demo's saved settings start over (a UI test's first launch).
        if ProcessInfo.processInfo.arguments.contains("-demoResetSettings") {
            UserDefaults(suiteName: "amdb.demo")?.removePersistentDomain(forName: "amdb.demo")
        }
        let putio = DemoPutio()
        if hasProfiles {
            let now = Date(timeIntervalSince1970: 1_793_000_000)
            // Stable ids, and UUIDs: put.io's profile files are only read under a UUID name.
            // Sam differs from Alex: Past Lives in My List, and Interstellar half watched.
            var sam = Profile(id: "d3e00000-0000-4000-8000-000000000002", name: "Sam", icon: .moon, isMain: false, settings: AppSettings.defaults.personal, now: now)
            if let pastLives = DemoCatalog.movies.first(where: { $0.title == "Past Lives" }) {
                sam.myList = [MyListChange(title: SavedTitle(pastLives), at: now, removed: false)]
            }
            sam.watch.positions[1] = WatchProgress(seconds: 4_000, at: Date(), source: .device, watchedAt: Date())
            var alex = Profile(id: "d3e00000-0000-4000-8000-000000000001", name: "Alex", icon: .popcorn, isMain: true, settings: AppSettings.defaults.personal, now: now)
            var kids = Profile(id: "d3e00000-0000-4000-8000-000000000003", name: "Kids", icon: .paw, isMain: false, settings: AppSettings.defaults.personal, now: now)
            if hasKids {
                let calendar = Calendar(identifier: .gregorian)
                kids.kids = KidsInfo(birthYear: calendar.component(.year, from: Date()) - 13,
                                     birthMonth: calendar.component(.month, from: Date()))
                if !hasKidsWithoutPin { alex.kidsPin = KidsPin.make("1234", now: now) }
            }
            // UUID ids too (…004 on), one second apart so they keep their order.
            let more = profileCount > 3 ? (4...profileCount).map { number in
                Profile(id: String(format: "d3e00000-0000-4000-8000-%012d", number), name: "P\(number)",
                        icon: ProfileIcon.allCases[number % ProfileIcon.allCases.count], isMain: false,
                        settings: AppSettings.defaults.personal, now: now.addingTimeInterval(Double(number)))
            } : []
            putio.seedProfiles([alex, sam, kids] + more)
        }
        if let file = subtitlesFile, let data = try? AccountSettingsFile.encode(file) { putio.seedAccountSettings(data) }
        let factory = ServiceFactory(
            makePutio: { _ in putio },
            // `-liveCatalog`: the demo account with TMDB's real titles, to look at what a search finds.
            makeCatalog: { _ in
                if ProcessInfo.processInfo.arguments.contains("-liveCatalog"),
                   let token = Bundle.main.object(forInfoDictionaryKey: "TMDBReadToken") as? String, !token.isEmpty {
                    return CatalogClient(accessToken: token, transport: URLSessionTransport())
                }
                return DemoCatalog()
            },
            makeProvider: { recipe in DemoProvider(id: recipe.id, tag: recipe.tag) },
            makeCharts: { _ in DemoCharts() },
            episodeRatings: DemoEpisodeRatings(),
            // Never TheIntroDB: the demo's intros come from `-demoIntro` only.
            introTimes: DemoIntroTimes(),
            makeSubtitles: { _ in DemoSubtitles() },
            latestLists: [DemoLatest(kind: .movie), DemoLatest(kind: .tv)],
            imdbLists: DemoIMDbList(),
            imdbHistory: DemoIMDbHistory(),
            // Never a real server: the form's Save is off in the demo, and this answers nothing anyway.
            makeWebDAV: { WebDAVClient(baseURL: $0, credentials: $1, transport: DemoWebDAVTransport()) })
        // `-demoIMDb` starts with an IMDb watchlist connected.
        var tokens: [TokenKey: String] = [.putio: "demo", .tmdb: "demo"]
        if ProcessInfo.processInfo.arguments.contains("-demoIMDb") { tokens[.imdb] = "https://www.imdb.com/user/ur12345678/watchlist" }
        let model = AppModel(tokens: InMemoryTokenStore(tokens),
                             defaults: UserDefaults(suiteName: "amdb.demo") ?? .standard,
                             store: LocalStore(fileURL: nil), factory: factory, bundledTraktClientID: "demo",
                             bundledOpenSubtitlesKey: "demo", searchSourcesTransport: DemoSourcesFile(),
                             // Profiles live in memory only: the demo never leaves files behind.
                             profilesDirectory: nil)
        // The demo put.io has no AMDB folder anyway; never move anything in it.
        model.mergesOldFolders = false
        model.asksWithOneProfile = hasProfiles || asksWithOneProfile || hasUnclaimedHistory
        if hasUnclaimedHistory { model.showsUnclaimedHistoryForDemo() }
        // One finished and one running download, so the Downloads screens have something to show.
        Task {
            // The demo catalog's ids (Severance 200, Heat 107), so the downloads are of the demo library's titles.
            await model.downloads.upsert(DownloadRecord(fileID: 2, title: "Severance", posterPath: DemoCatalog.shows[0].posterPath, tmdbID: DemoCatalog.shows[0].tmdbID,
                                                        kind: .tv, season: 2, episode: 4,
                                                        // `-demoQueueOnlyDownloads`: nothing finished, only running ones.
                                                        state: ProcessInfo.processInfo.arguments.contains("-demoQueueOnlyDownloads")
                                                            ? .downloading(progress: 0.3) : .done(relativePath: seededDownloadPath)))
            // The queue screen asks for Heat itself (one of its five).
            guard screen != "download-queue" else { return }
            if hasDownloadGroups {
                let show = DemoCatalog.shows[0].tmdbID
                await model.downloads.upsert(DownloadRecord(fileID: 4, title: "Heat", posterPath: DemoCatalog.movies[7].posterPath, tmdbID: DemoCatalog.movies[7].tmdbID,
                                                            kind: .movie, season: nil, episode: nil, state: .done(relativePath: seededDownloadPath)))
                for (id, episode) in [(Int64(21), 5), (22, 6)] {
                    await model.downloads.upsert(DownloadRecord(fileID: id, title: "Severance", posterPath: DemoCatalog.shows[0].posterPath, tmdbID: show, kind: .tv,
                                                                season: 2, episode: episode, state: .done(relativePath: seededDownloadPath)))
                }
                await model.downloads.upsert(DownloadRecord(fileID: 23, title: "Severance", posterPath: DemoCatalog.shows[0].posterPath, tmdbID: show, kind: .tv,
                                                            season: 2, episode: 7, state: .queued))
                return
            }
            await model.downloads.upsert(DownloadRecord(fileID: 4, title: "Heat", posterPath: DemoCatalog.movies[7].posterPath, tmdbID: DemoCatalog.movies[7].tmdbID,
                                                        kind: .movie, season: nil, episode: nil, state: .downloading(progress: 0.42)))
        }
        if hasFailures {
            Task {
                // Not the two in `-demoFull`'s Movies folder: what's being got is never deleted for room.
                let movies = DemoCatalog.movies.filter { !["Arrival", "Oppenheimer", "Interstellar"].contains($0.title) }.dropFirst(2).prefix(3)
                for (index, movie) in movies.enumerated() {
                    let target = TransferTarget(tmdbID: movie.tmdbID, kind: .movie, title: movie.title, posterPath: movie.posterPath,
                                                backdropPath: movie.backdropPath, season: nil, episode: nil)
                    let release = Release(name: "\(movie.title).1080p.WEB.H264", link: "magnet:?xt=urn:btih:" + String(repeating: "\(index + 6)", count: 40),
                                          seeders: 12, sources: [SourceTag(.direct, "Sample Source A")])
                    for _ in 0..<30 {
                        if (try? await model.transfers.send(release, target: target, checkingSpace: false)) != nil { break }
                        try? await Task.sleep(for: .seconds(1))
                    }
                }
            }
        }
        if getsSeason {
            Task {
                let target = TransferTarget(tmdbID: DemoCatalog.shows[0].tmdbID, kind: .tv, title: "Severance", posterPath: nil, backdropPath: nil,
                                            season: seasonGot, episode: nil)
                let pack = Release(name: "Severance.S0\(seasonGot).1080p.WEB.H264-NTb", link: "magnet:?xt=urn:btih:" + String(repeating: "5", count: 40),
                                   seeders: 120, sources: [SourceTag(.direct, "Sample Source A")])
                // Once put.io is connected (the app connects it while starting up).
                for _ in 0..<30 {
                    try? await Task.sleep(for: .seconds(1))
                    if (try? await model.transfers.send(pack, target: target, checkingSpace: false)) != nil { break }
                }
            }
        }
        // Lengths the player would have learned, so watched bars show (Interstellar, Severance S2 E4, Heat).
        for (fileID, seconds) in [(Int64(1), 10_140), (2, 3_300), (4, 10_200)] { model.library.noteDuration(fileID: fileID, seconds: seconds) }
        if let list = subtitleLanguages { var s = model.settings; s.subtitleLanguages = list; model.updateSettings(s) }
        if skipsIntros { var s = model.settings; s.skipIntros = true; model.updateSettings(s) }
        return model
    }

    /// The demo's WebDAV transport: every request fails without leaving the device.
    private struct DemoWebDAVTransport: HTTPTransport {
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            throw AppError.transport("WebDAV isn't available in the demo")
        }
    }

    #if os(iOS)
    @MainActor static func apply(to router: Router) {
        switch screen {
        case "title": router.homePath = [.title(DemoCatalog.movies[0])]
        case "title-resume":
            // Interstellar, partly watched in the demo put.io.
            router.homePath = [.title(DemoCatalog.movies[2])]
        case "show":
            // After the demo library has loaded, so the page opens on the season being watched (Season 2).
            Task {
                try? await Task.sleep(for: .seconds(2))
                router.homePath = [.title(DemoCatalog.shows[0])]
            }
        case "versions":
            router.homePath = [.title(DemoCatalog.movies[0])]
            router.versions = VersionsRequest(query: .movie(imdbID: "tt0", title: DemoCatalog.movies[0].title, year: 2024),
                                              target: nil, playNow: [])
        case "search": router.tab = .search
        case "profiles":
            // Once the demo put.io's profiles have started.
            Task {
                try? await Task.sleep(for: .seconds(2))
                router.showProfiles = true
            }
        case "library": router.tab = .library
        case "files":
            router.tab = .library
            router.libraryPath = [.files(.root)]
        case "trash":
            router.tab = .library
            router.libraryPath = [.files(.root), .trash]
        case "downloads":
            router.tab = .library
            router.libraryPath = [.downloads]
        case "movies": router.tab = .movies
        case "upcoming": router.tab = .upcoming
        case "person": router.homePath = [.person(900)]
        case "collection": router.homePath = [.collection(8945)]
        case "surprise": router.showSurprise = true
        case "blast": router.showBlast = true
        case "settings": router.showSettings = true
        case "chart":
            router.tab = .movies
            router.moviesPath = [.chart(.top250Movies)]
        case "player":
            router.player = PlayerRequest(entry: LibraryEntry(file: PutioFile(id: 1, name: "Interstellar.2014.1080p.BluRay.x264.mkv", fileType: "VIDEO"), match: nil, folderName: nil),
                                          title: "Interstellar", resumeFrom: 4360, played: nil, next: nil, exactStart: true)
        case "player-convert":
            // A video put.io has to convert for Apple devices first.
            router.player = PlayerRequest(entry: LibraryEntry(file: PutioFile(id: 5, name: "Home.Video.2019.mov", fileType: "VIDEO"), match: nil, folderName: nil),
                                          title: "Home Video", resumeFrom: 0, played: nil, next: nil, exactStart: true)
        case "player-url":
            guard let file = playFile else { break }
            router.player = PlayerRequest(entry: LibraryEntry(file: file, match: nil, folderName: nil), title: file.name, resumeFrom: 0, played: nil, next: nil, exactStart: true)
        case "player-episode":
            // Severance S2 E4, a few seconds before the credits, to show the Next Episode card.
            var request = PlayerRequest(entry: LibraryEntry(file: PutioFile(id: 2, name: "Severance.S02E04.1080p.WEB.H264-NTb.mkv", fileType: "VIDEO"), match: nil, folderName: nil),
                                        title: "Severance", resumeFrom: 1745,
                                        played: PlayedTitle(tmdbID: DemoCatalog.shows[0].tmdbID, kind: .tv, title: "Severance"),
                                        next: nil, season: 2, episode: 4, exactStart: true)
            if playsStream { request.source = .stream }
            router.player = request
        default: break
        }
    }
    #endif
}

struct DemoCatalog: CatalogService {
    /// Real TMDB artwork (poster, backdrop, logo) so demo screens look like the real thing.
    static let art: [String: (poster: String, backdrop: String, logo: String?)] = [
        "Furiosa: A Mad Max Saga": ("/iADOJ8Zymht2JPMoy3R7xceZprc.jpg", "/raph7qjAGTMXaIjVxt6ZDSXRzUr.jpg", "/z1wMCU7yPf6YELf46S2ml8XFDdR.png"),
        "Dune: Part Two": ("/6izwz7rsy95ARzTR3poZ8H6c5pp.jpg", "/eZ239CUp1d6OryZEBPnO2n87gMG.jpg", "/eYvF1LhPKuoBxOAmWjFTAK7EPWl.png"),
        "Interstellar": ("/yQvGrMoipbRoddT0ZR8tPoR7NfX.jpg", "/8sNiAPPYU14PUepFNeSNGUTiHW.jpg", "/4Hu4w5p0mwL2Wvyk3gqu2JRDGHl.png"),
        "Past Lives": ("/k3waqVXSnvCZWfJYNtdamTgTtTA.jpg", "/7HR38hMBl23lf38MAN63y4pKsHz.jpg", "/jzdqCuDygikoTJfYdRRTJp0xYsd.png"),
        "Oppenheimer": ("/8Gxv8gSFCU0XGDykEGv7zR1n2ua.jpg", "/neeNHeXjMF5fXoCJRsOmkNGC7q.jpg", "/b07VisHvZb0WzUpA8VB77wfMXwg.png"),
        "Blade Runner 2049": ("/gajva2L0rPYkEWjzgFlBXCAVBE5.jpg", "/gNdLJU9TxrpGx4dkZidjys3fyy0.jpg", "/gUoDt6GggEFXVzdyDTyF8ggrEm8.png"),
        "Arrival": ("/pEzNVQfdzYDzVK0XqxERIw2x2se.jpg", "/8MUZz7oPXQftFTslZpRP3CVMOoq.jpg", "/rcPtxYkZ2mXmKdD0NKLzjsHxL3V.png"),
        "Heat": ("/umSVjVdbVwtx5ryCA2QXL44Durm.jpg", "/uI22JkEMediWyiRqhllNqeeGtW0.jpg", nil),
        "Parasite": ("/7IiTTgloJzvGI1TAYymCfbfl3vT.jpg", "/TU9NIjwzjoKPwQHoHshkFcQUCG.jpg", "/eEGZWCv0OYbMLCaNsDl1cgrvnWR.png"),
        "Everything Everywhere All at Once": ("/u68AjlvlutfEIcpmbYpKcdi09ut.jpg", "/fIwiFha3WPu5nHkBeMQ4GzEk0Hv.jpg", "/6rpxXCCaVtj5u4dWANfdRoVgDQV.png"),
        "Severance": ("/pPHpeI2X1qEd1CS1SeyrdhZ4qnT.jpg", "/ixgFmf1X59PUZam2qbAfskx2gQr.jpg", "/yyS1tALk7t3YdTNMOvR5gsnXINA.png"),
        "Shōgun": ("/7O4iVfOMQmdCSxhOg1WnzG1AgYT.jpg", "/bwSmgmd90hCWwqOKQYTEraeOZhJ.jpg", "/eqWtUYYsmW7cPkXzxAF8idOPEX8.png"),
        "The Bear": ("/eKfVzzEazSIjJMrw9ADa2x8ksLz.jpg", "/aJtG4txtmiRHwAAqENQHZvBs6kY.jpg", "/8ZTz2Wj0lE5WoSOqRG8GarhhnY4.png"),
        "Andor": ("/khZqmwHQicTYoS7Flreb9EddFZC.jpg", "/quCeAmVQHfsdcYkicbxZWVauCVb.jpg", "/2vyPbpZVYkYAzU8QqyGi6EmawB5.png"),
        "Slow Horses": ("/AdYr4DjOgXvDUMwu6vEhZy1Rnxk.jpg", "/gPQppUnLx9vqPDLz3WwZ2HJsNbt.jpg", "/peE0Gab2MWjXPlAYhakxjHciNPr.png"),
        "The Last of Us": ("/dmo6TYuuJgaYinXBPjrgG9mB5od.jpg", "/lY2DhbA7Hy44fAKddr06UrXWWaQ.jpg", "/msYtgZbEo8tAOJ37T50kgqulpKf.png"),
    ]
    static let cast: [CastMember] = [
        CastMember(name: "Anya Taylor-Joy", character: "Furiosa", profilePath: "/yZpghhtKM2VZHDx6JGAZqAVU4PL.jpg", id: 1397778),
        CastMember(name: "Chris Hemsworth", character: "Dementus", profilePath: "/piQGdoIQOF3C1EI5cbYZLAW1gfj.jpg", id: 74568),
        CastMember(name: "Tom Burke", character: "Praetorian Jack", profilePath: "/4IHlAZ9bJ82VAd6HUOWFgo81SDq.jpg", id: 52891),
        CastMember(name: "Alyla Browne", character: "Young Furiosa", profilePath: "/h9qYvAqEZS6HTQhE8zLA0q3u52n.jpg", id: 2431565),
        CastMember(name: "George Shevtsov", character: "The History Man", profilePath: "/cuOoCZShfvNrOvrWqH2dPyBfrZS.jpg", id: 148899),
        CastMember(name: "Lachy Hulme", character: "Immortan Joe", profilePath: "/z6ZEqpIkh1LYQXgSNMcc8akW3ZR.jpg", id: 75122),
    ]

    static let movies: [CatalogItem] = [
        ("Furiosa: A Mad Max Saga", 2024, "As the world fell, young Furiosa is snatched from the Green Place of Many Mothers."),
        ("Dune: Part Two", 2024, "Paul Atreides unites with Chani and the Fremen while on a path of revenge."),
        ("Interstellar", 2014, "A team of explorers travel through a wormhole in space."),
        ("Past Lives", 2023, "Two childhood friends reunite in New York for one fateful week."),
        ("Oppenheimer", 2023, "The story of J. Robert Oppenheimer and the atomic bomb."),
        ("Blade Runner 2049", 2017, "A new blade runner unearths a long-buried secret."),
        ("Arrival", 2016, "A linguist works with the military to communicate with alien lifeforms."),
        ("Heat", 1995, "A group of high-end professional thieves start to feel the heat from the LAPD."),
        ("Parasite", 2019, "Greed and class discrimination threaten a newly formed symbiotic relationship."),
        ("Everything Everywhere All at Once", 2022, "A middle-aged immigrant is swept up in an insane adventure."),
    ].enumerated().map { index, entry in
        CatalogItem(tmdbID: 100 + index, mediaType: .movie, title: entry.0, overview: entry.2,
                    posterPath: art[entry.0]?.poster, backdropPath: art[entry.0]?.backdrop, year: entry.1, voteAverage: 7.4 + Double(index % 5) / 5)
    }

    static let shows: [CatalogItem] = [
        ("Severance", 2022), ("Shōgun", 2024), ("The Bear", 2022), ("Andor", 2022), ("Slow Horses", 2022), ("The Last of Us", 2023),
    ].enumerated().map { index, entry in
        CatalogItem(tmdbID: 200 + index, mediaType: .tv, title: entry.0, overview: "A prestige series everyone keeps recommending.",
                    posterPath: art[entry.0]?.poster, backdropPath: art[entry.0]?.backdrop, year: entry.1, voteAverage: 8.4)
    }

    private static var everything: [CatalogItem] { movies + shows }

    func validate() async throws {}
    func searchMulti(_ query: String) async throws -> [CatalogItem] {
        try await Task.sleep(for: .milliseconds(120))
        return Self.everything.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }
    func searchMulti(_ query: String, page: Int) async throws -> CatalogPage {
        CatalogPage(items: page == 1 ? try await searchMulti(query) : [], page: page, totalPages: 1)
    }
    func trending(_ kind: MediaKind?) async throws -> [CatalogItem] { Array(Self.movies.prefix(4)) + Array(Self.shows.prefix(3)) }
    func popular(_ kind: MediaKind) async throws -> [CatalogItem] { kind == .tv ? Self.shows : Self.movies }
    func topRated(_ kind: MediaKind) async throws -> [CatalogItem] { (kind == .tv ? Self.shows : Self.movies).reversed() }
    func discover(_ kind: MediaKind, genreID: Int) async throws -> [CatalogItem] {
        let pool = kind == .tv ? Self.shows : Self.movies
        let shift = genreID % pool.count
        return Array(pool[shift...] + pool[..<shift])
    }
    func detail(_ kind: MediaKind, id: Int) async throws -> TitleDetail {
        guard let item = Self.everything.first(where: { $0.tmdbID == id }) else { throw AppError.http(service: "tmdb", status: 404) }
        let cast = Self.cast
        let seasons = kind == .tv ? (1...2).map { SeasonSummary(number: $0, name: "Season \($0)", episodeCount: 8, posterPath: nil) } : []
        // Furiosa uses its real IMDb id so demo mode exercises real IMDb trailers.
        let imdbID = item.title.hasPrefix("Furiosa") ? "tt12037194" : "tt\(id)"
        return TitleDetail(item: item, imdbID: imdbID, runtimeMinutes: kind == .tv ? 55 : 148,
                           genres: kind == .tv ? ["Drama", "Mystery"] : ["Action", "Adventure", "Science Fiction"],
                           cast: cast, trailerYouTubeKey: "zSWdZVtXT7E", logoPath: Self.art[item.title]?.logo,
                           recommendations: Array(Self.movies.shuffled().prefix(8)), seasons: seasons,
                           collection: item.title.hasPrefix("Furiosa")
                               ? CollectionRef(id: 8945, name: "Mad Max Collection", posterPath: "/tRxkZboyyXnFgCthoViWBwISZ0r.jpg",
                                               backdropPath: "/zI0q2ENcQOLECbe0gAEGlncVh2j.jpg") : nil,
                           ageRating: Self.ageRating(of: item))
    }
    func ageRating(_ kind: MediaKind, id: Int) async throws -> AgeRating? {
        try await Task.sleep(for: .milliseconds(150))
        return Self.everything.first { $0.tmdbID == id && $0.mediaType == kind }.flatMap(Self.ageRating(of:))
    }
    /// US certifications for the demo titles. Everything Everywhere All at Once has none, so the demo has an
    /// unrated title (a Kids profile hides it).
    static let certifications: [String: String] = [
        "Furiosa: A Mad Max Saga": "R", "Dune: Part Two": "PG-13", "Interstellar": "PG-13", "Past Lives": "PG-13",
        "Oppenheimer": "R", "Blade Runner 2049": "R", "Arrival": "PG-13", "Heat": "R", "Parasite": "R",
        "Severance": "TV-MA", "Shōgun": "TV-MA", "The Bear": "TV-MA", "Andor": "TV-14", "Slow Horses": "TV-MA",
        "The Last of Us": "TV-MA",
    ]
    static func ageRating(of item: CatalogItem) -> AgeRating? {
        certifications[item.title].map { AgeRating(certification: $0, country: "US") }
    }
    func season(tvID: Int, number: Int) async throws -> [Episode] {
        (1...8).map { Episode(number: $0, name: "Episode \($0)", overview: "Things get complicated at Lumon.",
                              stillPath: Self.art["Severance"]?.backdrop, runtimeMinutes: 50 + $0, airDate: "2025-0\(min($0, 9))-01") }
    }
    func person(id: Int) async throws -> PersonDetail {
        PersonDetail(id: id, name: "Anya Taylor-Joy",
                     biography: "An actress known for intense, transformative roles across film and television.",
                     profilePath: "/yZpghhtKM2VZHDx6JGAZqAVU4PL.jpg", department: "Acting", birthday: "1996-04-16", placeOfBirth: "Miami, Florida, USA",
                     credits: Self.movies, knownFor: Array(Self.movies.prefix(5)))
    }
    func collection(id: Int) async throws -> CollectionDetail {
        CollectionDetail(id: id, name: "Mad Max Collection", overview: "A post-apocalyptic saga of survival on the Fury Road.",
                         posterPath: "/tRxkZboyyXnFgCthoViWBwISZ0r.jpg", backdropPath: "/zI0q2ENcQOLECbe0gAEGlncVh2j.jpg", parts: Array(Self.movies.prefix(5)))
    }
    private static func day(_ offset: Int) -> String { CuratedList.day(Date(), plus: offset) }
    func upcomingMovies(region: String) async throws -> [DatedItem] {
        Self.movies.suffix(5).enumerated().map { DatedItem(item: $0.element, date: Self.day(4 + $0.offset * 9)) }
    }
    func discoverDated(_ kind: MediaKind, query: DiscoverQuery) async throws -> [DatedItem] {
        (kind == .tv ? Self.shows : Self.movies).reversed().enumerated().map { DatedItem(item: $0.element, date: Self.day(2 + $0.offset * 5)) }
    }
    func nextEpisode(tvID: Int) async throws -> UpcomingEpisode? {
        guard let index = Self.shows.firstIndex(where: { $0.tmdbID == tvID }) else { return nil }
        return UpcomingEpisode(show: Self.shows[index], season: 2, episode: 5 + index, name: "The Next One",
                               airDate: Self.day(index), stillPath: nil)
    }
    func discover(_ kind: MediaKind, genreIDs: [Int], minRating: Double, minVotes: Int, page: Int) async throws -> CatalogPage {
        CatalogPage(items: kind == .tv ? Self.shows : Self.movies, page: page, totalPages: 1)
    }
    /// Demo IMDb ids are "tt" + the TMDB id.
    func findByIMDb(_ imdbID: String) async throws -> CatalogItem? {
        guard let id = Int(imdbID.dropFirst(2)) else { return nil }
        return Self.everything.first { $0.tmdbID == id }
    }
    func item(_ kind: MediaKind, id: Int) async throws -> CatalogItem {
        guard let item = Self.everything.first(where: { $0.tmdbID == id }) else { throw AppError.http(service: "tmdb", status: 404) }
        return item
    }
    /// `-demoSlowLibrary` makes matching slow, to see the first-launch loading row.
    private func slowIfAsked() async {
        if ProcessInfo.processInfo.arguments.contains("-demoSlowLibrary") { try? await Task.sleep(for: .seconds(4)) }
    }
    func searchMovie(title: String, year: Int?) async throws -> [CatalogItem] {
        await slowIfAsked()
        return Self.movies.filter { LibraryMatcher.normalize($0.title) == LibraryMatcher.normalize(title) }
    }
    func searchTV(title: String, year: Int?) async throws -> [CatalogItem] {
        await slowIfAsked()
        return Self.shows.filter { LibraryMatcher.normalize($0.title) == LibraryMatcher.normalize(title) }
    }
}

final class DemoPutio: PutioService, @unchecked Sendable {
    private let lock = NSLock()
    /// When the demo put.io was made (`-demoProfilesFail` fails for a while after).
    private let madeAt = Date()
    private var nextID: Int64 = 9000
    private var uploadClock = 0
    private var transfersStarted: [Int64: Date] = [:]
    private var extraFiles: [Int64: PutioFile] = [:]
    private var contents: [Int64: Data] = [:]

    private let rootFiles: [PutioFile] = [
        PutioFile(id: 1, name: "Interstellar.2014.1080p.BluRay.x264.mkv", fileType: "VIDEO", size: 9_000_000_000,
                  createdAt: "2026-10-10T10:00:00", updatedAt: "2026-10-12T21:00:00", startFrom: 4360),
        PutioFile(id: 2, name: "Severance.S02E04.1080p.WEB.H264-NTb.mkv", fileType: "VIDEO", size: 2_000_000_000,
                  createdAt: "2026-10-11T10:00:00", updatedAt: "2026-10-12T22:00:00", startFrom: DemoMode.upNextGet ? 3290 : 1250),
        PutioFile(id: 3, name: "Past.Lives.2023.1080p.WEB.mkv", fileType: "VIDEO", size: 3_000_000_000,
                  createdAt: "2026-10-09T10:00:00", startFrom: 0),
        PutioFile(id: 4, name: "Heat.1995.REMASTERED.1080p.BluRay.mkv", fileType: "VIDEO", size: 11_000_000_000,
                  createdAt: "2026-10-01T10:00:00", updatedAt: "2026-10-03T10:00:00", startFrom: 600),
        PutioFile(id: 5, name: "Home.Video.2019.mov", fileType: "VIDEO", size: 300_000_000, createdAt: "2026-09-01T10:00:00"),
        PutioFile(id: 6, name: "Severance.S02E05.1080p.WEB.H264-NTb.mkv", fileType: "VIDEO", size: 2_000_000_000,
                  createdAt: "2026-08-20T10:00:00", startFrom: DemoMode.nextResumes ? 600 : nil),
    ].filter { !(DemoMode.upNextGet && $0.id == 6) } + (DemoMode.hasSecondCopy ? [
        PutioFile(id: DemoMode.secondCopyID, name: "Severance.S02E04.720p.WEB.H264-GRP.mkv", fileType: "VIDEO", size: 900_000_000,
                  createdAt: "2026-10-11T12:00:00"),
    ] : [])

    /// search-sources.json at the top of the demo put.io (`-demoNoSourcesFile`: none, so there's no Get).
    static var sourcesFile: [PutioFile] {
        DemoMode.hasNoSourcesFile ? [] : [PutioFile(id: 60, name: SourcesFile.fileName, fileType: "TEXT", size: 900, parentId: 0,
                                                    createdAt: "2026-11-03T10:00:00")]
    }

    /// The rest of the demo put.io: a couple of folders with non-video files, for the file manager.
    private lazy var tree: [Int64: [PutioFile]] = [
        0: rootFiles + DemoPutio.fullRoot + DemoPutio.sourcesFile + [
                                             PutioFile(id: 50, name: "Downloads", fileType: "FOLDER", size: 52_000_000, parentId: 0,
                                  createdAt: "2026-09-12T10:00:00"),
                        PutioFile(id: 51, name: "Archive", fileType: "FOLDER", size: 0, parentId: 0, createdAt: "2026-06-02T10:00:00")],
        50: [PutioFile(id: 52, name: "Severance.Poster.jpg", fileType: "IMAGE", size: 2_400_000, parentId: 50,
                       createdAt: "2026-09-12T10:00:00"),
             PutioFile(id: 53, name: "Release.Notes.txt", fileType: "TEXT", size: 4_000, parentId: 50, createdAt: "2026-09-13T10:00:00"),
             PutioFile(id: 54, name: "Soundtrack.zip", fileType: "ARCHIVE", size: 49_600_000, parentId: 50,
                       createdAt: "2026-09-14T10:00:00")],
        51: [],
    ].merging(DemoPutio.fullTree) { first, _ in first }

    /// `-demoFull`'s Movies folder: Arrival in its own folder, Oppenheimer loose.
    private static var fullRoot: [PutioFile] {
        DemoMode.isFull ? [PutioFile(id: 70, name: "Movies", fileType: "FOLDER", size: 6_500_000_000, parentId: 0,
                                     createdAt: "2026-01-01T10:00:00")] : []
    }
    private static var fullTree: [Int64: [PutioFile]] {
        guard DemoMode.isFull else { return [:] }
        return [
            70: [PutioFile(id: 71, name: "Arrival (2016)", fileType: "FOLDER", size: 4_000_000_000, parentId: 70,
                           createdAt: "2026-05-01T10:00:00"),
                 PutioFile(id: 73, name: "Oppenheimer.2023.1080p.BluRay.mkv", fileType: "VIDEO", size: 2_500_000_000, parentId: 70,
                           createdAt: "2026-06-01T10:00:00")],
            71: [PutioFile(id: 72, name: "Arrival.2016.1080p.BluRay.mkv", fileType: "VIDEO", size: 4_000_000_000, parentId: 71,
                           createdAt: "2026-05-01T10:00:00")],
        ]
    }
    /// `-demoFailed`'s transfers and why each fails until it's retried.
    private var failing: [Int64: String] = [:]
    private var retried: Set<Int64> = []
    /// What `-demoFull` deletions freed.
    private var freed: Int64 = 0
    private var trashed: [PutioTrashFile] = [
        PutioTrashFile(id: 60, name: "Old.Movie.2001.720p.mkv", fileType: "VIDEO", size: 4_200_000_000,
                       deletedAt: "2026-10-12T10:00:00", expirationDate: "2026-11-11T10:00:00"),
    ]

    func accountInfo() async throws -> PutioAccount {
        let (trash, freed) = lock.withLock { (trashed.reduce(0) { $0 + ($1.size ?? 0) }, freed) }
        if DemoMode.isFull {
            let avail = 1_500_000_000 + freed
            return PutioAccount(username: "demo", disk: .init(avail: avail, size: 1_000_000_000_000, used: 1_000_000_000_000 - avail),
                                trashSize: trash)
        }
        return PutioAccount(username: "demo", disk: .init(avail: 640_000_000_000, size: 1_000_000_000_000, used: 360_000_000_000),
                            trashSize: trash)
    }

    func deleteFiles(ids: [Int64]) async throws {
        lock.withLock {
            for (parent, files) in tree {
                for file in files where ids.contains(file.id) {
                    if DemoMode.isFull { freed += file.size ?? 0 }
                    trashed.insert(PutioTrashFile(id: file.id, name: file.name, fileType: file.fileType, size: file.size,
                                                  deletedAt: "2026-10-14T10:00:00", expirationDate: "2026-11-13T10:00:00"), at: 0)
                }
                tree[parent] = files.filter { !ids.contains($0.id) }
            }
        }
    }

    /// Profiles already in put.io before the app starts (`-demoProfiles`), as `ProfileStore` keeps them.
    func seedProfiles(_ profiles: [Profile]) {
        lock.withLock {
            let folder = seededFolder()
            for profile in profiles {
                guard let data = try? ProfileFile.encode(profile) else { continue }
                nextID += 1
                let file = PutioFile(id: nextID, name: "\(profile.id).json", fileType: "TEXT", size: Int64(data.count),
                                     parentId: folder.id, createdAt: "2026-10-14T10:00:00", updatedAt: "2026-10-14T10:00:00")
                tree[folder.id, default: []].append(file)
                contents[file.id] = data
            }
        }
    }

    /// settings.json already in put.io's profiles folder (`-demoSubtitlesFile`), as another device saved it.
    func seedAccountSettings(_ data: Data) {
        lock.withLock {
            let folder = seededFolder()
            nextID += 1
            let file = PutioFile(id: nextID, name: AccountSettingsFile.fileName, fileType: "TEXT", size: Int64(data.count),
                                 parentId: folder.id, createdAt: "2026-10-14T10:00:00", updatedAt: "2026-10-14T10:00:00")
            tree[folder.id, default: []].append(file)
            contents[file.id] = data
        }
    }

    /// The profiles folder, made the first time (inside the lock).
    private func seededFolder() -> PutioFile {
        if let folder = tree[0]?.first(where: { $0.isFolder && $0.name == ProfileStore.folderName }) { return folder }
        nextID += 1
        let folder = PutioFile(id: nextID, name: ProfileStore.folderName, fileType: "FOLDER", size: 0, parentId: 0,
                               createdAt: "2026-10-14T10:00:00")
        tree[0, default: []].append(folder)
        return folder
    }

    func uploadFile(_ data: Data, name: String, parentID: Int64) async throws -> PutioFile {
        lock.withLock {
            nextID += 1
            uploadClock += 1
            // Increasing stamps so "newest" comparisons are deterministic.
            let stamp = String(format: "2026-11-09T10:%02d:%02d", (uploadClock / 60) % 60, uploadClock % 60)
            let file = PutioFile(id: nextID, name: name, fileType: name.hasSuffix(".jpg") ? "IMAGE" : "TEXT",
                                 size: Int64(data.count), parentId: parentID, createdAt: stamp, updatedAt: stamp)
            tree[parentID, default: []].append(file)
            contents[file.id] = data
            return file
        }
    }

    func fileData(id: Int64, maxBytes: Int64) async throws -> Data {
        if DemoMode.slowProfiles, let folder = profilesFolderID,
           lock.withLock({ tree[folder]?.contains { $0.id == id } ?? false }) {
            try await Task.sleep(for: .seconds(1.5 + Double(id % 3)))
        }
        guard let data = lock.withLock({ contents[id] }) else { throw AppError.http(service: "putio", status: 404) }
        guard Int64(data.count) <= maxBytes else { throw AppError.decoding(service: "putio", detail: "too big") }
        return data
    }

    func moveFiles(ids: [Int64], to parentID: Int64) async throws {
        lock.withLock {
            var moving: [PutioFile] = []
            for (parent, files) in tree {
                moving += files.filter { ids.contains($0.id) }
                tree[parent] = files.filter { !ids.contains($0.id) }
            }
            tree[parentID, default: []] += moving
        }
    }

    // Home.Video.2019.mov (id 5) needs converting for Apple devices: it takes ~8 seconds once started.
    private var conversionStarted: Date?
    private func mp4(_ fileID: Int64) -> PutioMp4Status {
        guard fileID == 5 else { return PutioMp4Status(status: .completed, percentDone: 100) }
        guard let started = lock.withLock({ conversionStarted }) else { return PutioMp4Status(status: .notAvailable) }
        let elapsed = Date().timeIntervalSince(started)
        return elapsed < 8 ? PutioMp4Status(status: .converting, percentDone: Int(elapsed / 8 * 100))
            : PutioMp4Status(status: .completed, percentDone: 100)
    }
    func fileStatus(id: Int64) async throws -> PutioFile {
        let file = try await file(id: id)
        return PutioFile(id: file.id, name: file.name, fileType: file.fileType, size: file.size, createdAt: file.createdAt,
                         needConvert: id == 5 || needsConvertPlayFile(id), isMp4Available: mp4(id).status == .completed)
    }
    func mediaInfo(fileID: Int64) async throws -> PutioMediaInfo {
        if fileID == DemoMode.playFileID, let codecs = DemoMode.playCodecs {
            let audio: Set<String> = ["aac", "mp3", "ac3", "eac3", "dts", "truehd", "flac", "opus", "vorbis", "mp2", "pcm_s16le", "wmav2"]
            return PutioMediaInfo(videoCodecs: codecs.filter { !audio.contains($0) }, audioCodecs: codecs.filter(audio.contains),
                                  needConvert: true, isMp4Available: false)
        }
        return PutioMediaInfo(needConvert: fileID == 5 || needsConvertPlayFile(fileID), isMp4Available: mp4(fileID).status == .completed)
    }
    /// The demo test video needs converting unless it's an MP4 (put.io streams those).
    private func needsConvertPlayFile(_ id: Int64) -> Bool {
        guard id == DemoMode.playFileID, let url = DemoMode.playURL else { return false }
        return !["mp4", "m4v", "mov"].contains(url.pathExtension.lowercased())
    }
    func mp4Status(fileID: Int64) async throws -> PutioMp4Status { mp4(fileID) }
    func convertToMp4(fileID: Int64) async throws -> PutioMp4Status {
        lock.withLock { if conversionStarted == nil { conversionStarted = Date() } }
        return mp4(fileID)
    }

    func renameFile(id: Int64, name: String) async throws {
        lock.withLock {
            for (parent, files) in tree {
                tree[parent] = files.map { file in
                    file.id == id ? PutioFile(id: id, name: name, fileType: file.fileType, size: file.size, parentId: file.parentId,
                                              createdAt: file.createdAt, startFrom: file.startFrom) : file
                }
            }
        }
    }

    func copyFile(id: Int64, to parentID: Int64) async throws -> PutioFile {
        try lock.withLock {
            guard let file = tree.values.joined().first(where: { $0.id == id }) else { throw AppError.http(service: "putio", status: 404) }
            nextID += 1
            let copy = PutioFile(id: nextID, name: file.name, fileType: file.fileType, size: file.size, parentId: parentID,
                                 createdAt: "2026-10-14T10:00:00")
            tree[parentID, default: []].append(copy)
            return copy
        }
    }

    func searchFiles(_ query: String) async throws -> [PutioFile] {
        lock.withLock { tree.values.joined().filter { $0.name.localizedCaseInsensitiveContains(query) } }
    }

    func trash() async throws -> PutioTrash {
        lock.withLock { PutioTrash(files: trashed, trashSize: trashed.reduce(0) { $0 + ($1.size ?? 0) }) }
    }

    func restoreFromTrash(ids: [Int64]) async throws {
        lock.withLock {
            for file in trashed where ids.contains(file.id) {
                tree[0, default: []].append(PutioFile(id: file.id, name: file.name, fileType: file.fileType, size: file.size,
                                                      parentId: 0, createdAt: file.deletedAt))
            }
            trashed.removeAll { ids.contains($0.id) }
        }
    }

    func deleteFromTrash(ids: [Int64]) async throws { lock.withLock { trashed.removeAll { ids.contains($0.id) } } }
    func emptyTrash() async throws { lock.withLock { trashed = [] } }

    func addTransfer(url: String, saveParentID: Int64?) async throws -> PutioTransfer {
        let id = lock.withLock { () -> Int64 in
            nextID += 1
            transfersStarted[nextID] = Date()
            if DemoMode.hasFailures, failing.count < 3 {
                failing[nextID] = DemoMode.isFull && !failing.isEmpty ? "Not enough disk space" : "No one is sharing this right now"
            }
            return nextID
        }
        return try await transfer(id: id)
    }

    /// Demo transfers download for ~8 seconds, then complete into a new video file.
    func transfer(id: Int64) async throws -> PutioTransfer {
        guard let started = lock.withLock({ transfersStarted[id] }) else { throw AppError.http(service: "putio", status: 404) }
        let elapsed = Date().timeIntervalSince(started)
        if let failure = lock.withLock({ retried.contains(id) ? nil : failing[id] }), elapsed > 1 {
            return PutioTransfer(id: id, name: "Demo", status: "ERROR", percentDone: 0, size: 2_000_000_000, errorMessage: failure)
        }
        // `-demoSeasonGet`: ten minutes, long enough to look at.
        let length: TimeInterval = DemoMode.getsSeason ? 600 : 8
        if elapsed < length {
            let percent = Int(elapsed / length * 100)
            return PutioTransfer(id: id, name: "Demo", status: "DOWNLOADING", percentDone: percent, downSpeed: 48_000_000,
                                 peersConnected: 112, estimatedTime: Int64(length - elapsed), downloaded: Int64(percent) * 30_000_000)
        }
        let fileID = id + 100_000
        lock.withLock {
            extraFiles[fileID] = PutioFile(id: fileID, name: "Demo.Release.1080p.mkv", fileType: "VIDEO", size: 3_000_000_000,
                                           createdAt: "2026-10-13T10:00:00")
        }
        return PutioTransfer(id: id, name: "Demo", status: "COMPLETED", percentDone: 100, hash: nil, fileId: fileID)
    }

    func transfers() async throws -> [PutioTransfer] { [] }
    func cancelTransfers(ids: [Int64]) async throws { lock.withLock { ids.forEach { transfersStarted[$0] = nil } } }
    func retryTransfer(id: Int64) async throws -> PutioTransfer {
        lock.withLock {
            retried.insert(id)
            transfersStarted[id] = Date()
        }
        return try await transfer(id: id)
    }

    /// put.io's profiles folder, when there is one (`-demoProfiles`).
    private var profilesFolderID: Int64? {
        lock.withLock { tree[0]?.first { $0.isFolder && $0.name == ProfileStore.folderName }?.id }
    }

    func listFiles(parentID: Int64) async throws -> PutioFileList {
        if parentID != 0, parentID == profilesFolderID {
            if DemoMode.profilesFail, Date().timeIntervalSince(madeAt) < DemoMode.profilesFailFor {
                throw AppError.transport("The demo's profiles can't be read yet.")
            }
            if DemoMode.slowProfiles { try await Task.sleep(for: .seconds(1.5)) }
        }
        return lock.withLock {
            let parent = parentID == 0 ? PutioFile(id: 0, name: "Your Files", fileType: "FOLDER")
                : tree.values.joined().first { $0.id == parentID }
            return PutioFileList(parent: parent, files: tree[parentID] ?? [])
        }
    }

    func file(id: Int64) async throws -> PutioFile {
        if id == DemoMode.playFileID, let file = DemoMode.playFile { return file }
        if let file = lock.withLock({ tree.values.joined().first { $0.id == id } ?? extraFiles[id] }) { return file }
        return PutioFile(id: id, name: "Folder", fileType: "FOLDER")
    }

    func createFolder(name: String, parentID: Int64) async throws -> PutioFile {
        lock.withLock {
            nextID += 1
            let folder = PutioFile(id: nextID, name: name, fileType: "FOLDER", size: 0, parentId: parentID, createdAt: "2026-10-14T10:00:00")
            tree[parentID, default: []].append(folder)
            return folder
        }
    }

    /// Positions saved while playing (put.io's start-from); the demo files start with theirs from the list.
    private var positions: [Int64: Int] = [:]
    func startFrom(fileID: Int64) async throws -> Int {
        lock.withLock { positions[fileID] ?? (rootFiles + Array(extraFiles.values)).first { $0.id == fileID }?.startFrom ?? 0 }
    }
    func setStartFrom(fileID: Int64, seconds: Int) async throws { lock.withLock { positions[fileID] = seconds } }
    func resetStartFrom(fileID: Int64) async throws { lock.withLock { positions[fileID] = 0 } }
    func hlsURL(fileID: Int64, subtitles: Bool) -> URL {
        if fileID == DemoMode.playFileID, let url = DemoMode.playURL { return url }
        // The video that needs converting has no stream until put.io has converted it.
        if fileID == 5, mp4(5).status != .completed { return URL(string: "https://devstreaming-cdn.apple.com/videos/missing/master.m3u8")! }
        // Like put.io: subtitle tracks only when asked for (the app streams without them and draws its own).
        return subtitles
            ? URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/img_bipbop_adv_example_fmp4/master.m3u8")!
            : URL(string: "https://devstreaming-cdn.apple.com/videos/streaming/examples/bipbop_4x3/bipbop_4x3_variant.m3u8")!
    }
    /// Like put.io's stream with one subtitle track: Apple's sample stream, which has an English WebVTT rendition.
    func hlsURL(fileID: Int64, subtitleKey: String) -> URL { hlsURL(fileID: fileID, subtitles: true) }
    /// The demo has no subtitle files to serve.
    func originalURL(fileID: Int64) async throws -> URL { hlsURL(fileID: fileID) }
    func subtitles(fileID: Int64) async throws -> [PutioSubtitle] {
        [PutioSubtitle(key: "eng-mkv", language: "English", languageCode: "eng", name: "English (from the file)", source: "mkv"),
         PutioSubtitle(key: "fre-os", language: "French", languageCode: "fre", name: "Interstellar.2014.FR", source: "opensubtitles")]
    }
    func subtitleText(fileID: Int64, key: String) async throws -> String {
        (0..<2700).map { i in
            let start = i * 4
            return "\(i + 1)\n" + String(format: "%02d:%02d:%02d,000 --> %02d:%02d:%02d,000", start / 3600, start / 60 % 60, start % 60,
                                           (start + 3) / 3600, (start + 3) / 60 % 60, (start + 3) % 60) + "\nput.io line \(i + 1)\n"
        }.joined(separator: "\n")
    }
}

/// The demo's TheIntroDB: knows no intros, and never leaves the device.
struct DemoIntroTimes: IntroTimesService {
    func introRange(showTMDBID: Int, season: Int, episode: Int, durationMs: Int?) async throws -> ClosedRange<Double>? { nil }
}

/// The demo's search-sources.json: three made-up sources (the provider below answers for them).
struct DemoSourcesFile: HTTPTransport {
    static let json = #"""
    {"version": 1, "sources": [
      {"id": "sample-a", "name": "Sample Source A", "tag": "Sample A", "type": "json", "request": {"url": "https://example.com/a?q={query}"}, "fields": {"name": "name"}},
      {"id": "sample-b", "name": "Sample Source B", "tag": "Sample B", "type": "json", "request": {"url": "https://example.com/b?q={query}"}, "fields": {"name": "name"}},
      {"id": "sample-c", "name": "Sample Source C", "tag": "Sample C", "type": "json", "request": {"url": "https://example.com/c?q={query}"}, "fields": {"name": "name"}}
    ]}
    """#

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        (Data(Self.json.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

struct DemoProvider: SourceProvider {
    let id: String
    let tag: String

    func releases(for query: MediaQuery) async throws -> [Release] {
        try await Task.sleep(for: .milliseconds(300 + abs(stableHash(id)) % 900))
        if case .episode = query, DemoMode.hasNoEpisodes { return [] }
        let title = query.searchText.replacingOccurrences(of: " ", with: ".")
        let tag = SourceTag(.direct, self.tag)
        if DemoMode.hasManyVersions { return manyVersions(title, tag) }
        let variants: [(String, Int64, Int)] = [
            ("2160p.WEB-DL.DDP5.1.DV.HDR.H.265-FLUX", 18_200_000_000, 412),
            ("1080p.WEBRip.x264.AAC5.1", 2_900_000_000, 1200),
            ("1080p.BluRay.x264-SPARKS", 11_400_000_000, 88),
            ("720p.WEBRip.x264", 1_100_000_000, 6),
        ]
        return variants.enumerated().compactMap { index, variant in
            // The first source always has every version, so the demo list is never missing one.
            guard (stableHash(id) + index) % 3 != 0 || id == "sample-a" else { return nil }
            let hash = String(repeating: String(index), count: 40)
            return Release(name: "\(title).\(variant.0)", link: "magnet:?xt=urn:btih:\(hash)", sizeBytes: variant.1,
                           seeders: variant.2, sources: [tag])
        }
    }

    private func manyVersions(_ title: String, _ tag: SourceTag) -> [Release] {
        let variants: [(String, Int64, Int)] = [
            ("1080p.WEBRip.10Bit.DDP5.1.x265-NeoNoir", 2_050_000_000, 1384), (" [1080p] [WEB] [ABC]", 2_410_000_000, 2123),
            ("1080p.AMZN.WEB-DL.DDP5.1.H264-CHORTLE", 9_040_000_000, 667), ("1080p.BluRay.x264.DTS-SPARKS", 11_400_000_000, 88),
            ("EXTENDED.1080p.BluRay.x265.AAC-VYTO", 3_300_000_000, 41), ("1080p.WEB.H264-KINGS", 6_100_000_000, 23),
            ("1080p.HDCAM.x264-WORLD", 1_900_000_000, 5210), ("1080p.HDRip.LiNE.x264-ONE", 2_200_000_000, 87), ("1080p.WEB-DL.AAC.H264-EVO", 4_700_000_000, 4),
            ("2160p.UHD.BluRay.REMUX.DV.HDR.HEVC.TrueHD.Atmos-FLUX", 61_800_000_000, 96), ("2160p.WEB-DL.DDP5.1.Atmos.DV.HDR10+.H.265-FLUX", 18_200_000_000, 412),
            ("2160p.WEB-DL.DDP5.1.HDR.H.265-NTb", 17_300_000_000, 230), ("2160p.WEBRip.x265.AAC-RIVET", 5_600_000_000, 74),
            ("720p.WEBRip.x264.AAC", 1_100_000_000, 312), (" [720p] [WEB] [ABC]", 1_180_000_000, 540), ("", 1_400_000_000, 2),
        ]
        return variants.enumerated().compactMap { index, variant in
            guard (stableHash(id) + index) % 3 != 0 || id == "sample-a" else { return nil }
            let name = variant.0.hasPrefix(" ") ? title.replacingOccurrences(of: ".", with: " ") + variant.0 : variant.0.isEmpty ? title : "\(title).\(variant.0)"
            return Release(name: name, link: "magnet:?xt=urn:btih:" + String(repeating: String(index, radix: 16), count: 40),
                           sizeBytes: variant.1, seeders: variant.2, sources: [tag])
        }
    }
}

struct DemoSubtitles: SubtitleService {
    func search(_ search: SubtitleSearch) async throws -> [SubtitleResult] {
        try await Task.sleep(for: .milliseconds(400))
        return [
            SubtitleResult(fileID: 1, language: search.languages.first ?? "en", release: "Interstellar.2014.1080p.BluRay.x264",
                           downloads: 48_200, trusted: true, hashMatch: true),
            SubtitleResult(fileID: 2, language: search.languages.first ?? "en", release: "Interstellar.2014.IMAX.WEB-DL",
                           downloads: 12_900, hearingImpaired: true),
            SubtitleResult(fileID: 3, language: search.languages.first ?? "en", release: "Interstellar (2014)", downloads: 310,
                           machineTranslated: true),
        ]
    }
    func download(fileID: Int, login: OpenSubtitlesLogin?) async throws -> SubtitleDownload {
        SubtitleDownload(link: URL(string: "https://demo.invalid/\(fileID).srt")!, remaining: 4)
    }
    func text(at link: URL) async throws -> String {
        // A line every 4 seconds for three hours, so any position shows text.
        (0..<2700).map { i in
            "\(i + 1)\n\(Self.clock(i * 4)) --> \(Self.clock(i * 4 + 3))\nDemo subtitle line \(i + 1)\n"
        }.joined(separator: "\n")
    }
    /// The one password the demo's OpenSubtitles refuses (`-demoSubtitlesFileWrong`).
    static let wrongPassword = "wrong"

    func login(username: String, password: String) async throws -> OpenSubtitlesLogin {
        if password == Self.wrongPassword { throw OpenSubtitlesError.badCredentials }
        return OpenSubtitlesLogin(token: "demo", allowedDownloads: 20)
    }
    private static func clock(_ seconds: Int) -> String {
        String(format: "%02d:%02d:%02d,000", seconds / 3600, seconds / 60 % 60, seconds % 60)
    }
}

struct DemoEpisodeRatings: EpisodeRatingsService {
    func ratings(seriesIMDbID: String, season: Int) async throws -> [Int: EpisodeRating] {
        let scores = [8.1, 8.4, 7.9, 9.3, 8.6, 8.0, 8.8, 9.0]
        return Dictionary(uniqueKeysWithValues: scores.enumerated().map { ($0.offset + 1, EpisodeRating(rating: $0.element, votes: 12_000)) })
    }
}

struct DemoCharts: ChartsService {
    func boxOffice() async throws -> [BoxOfficeEntry] {
        DemoCatalog.movies.prefix(5).enumerated().map { index, item in
            BoxOfficeEntry(rank: index + 1, title: item.title, year: item.year, tmdbID: item.tmdbID, imdbID: nil,
                           revenue: [42_100_000, 18_600_000, 9_400_000, 6_200_000, 3_900_000][index])
        }
    }

    func chart(_ chart: IMDbChart) async throws -> [ChartEntry] {
        let pool = chart.kind == .tv ? DemoCatalog.shows : DemoCatalog.movies
        return pool.enumerated().map { index, item in
            ChartEntry(rank: index + 1, kind: chart.kind, title: item.title, year: item.year, imdbID: "tt\(item.tmdbID)", tmdbID: item.tmdbID)
        }
    }
}

/// Latest Movies / Latest Shows in demo mode: a few of the demo titles, newest first.
struct DemoLatest: LatestTitlesSource {
    let kind: MediaKind
    func latestTitles() async throws -> [LatestTitle] {
        kind == .tv
            ? DemoCatalog.shows.map { LatestTitle(imdbID: nil, title: $0.title, year: $0.year, kind: .tv, source: "DEMO") }
            : DemoCatalog.movies.reversed().map { LatestTitle(imdbID: nil, title: $0.title, year: $0.year, kind: .movie, source: "DEMO") }
    }
}

/// A demo IMDb watch history: the first demo movies and a show, rated years ago (Blast from the Past).
/// `-demoSlowHistory`: it takes 6 seconds to read (longer than Surprise Me waits for it), so it arrives after the first
/// pick. `-demoPrivateRatings`: IMDb says the ratings are private (Surprise Me's note).
struct DemoIMDbHistory: IMDbHistoryService {
    func watchHistory(_ ref: IMDbListRef, limit: Int) async throws -> IMDbWatchHistory {
        let args = ProcessInfo.processInfo.arguments
        if args.contains("-demoSlowHistory") { try await Task.sleep(for: .seconds(6)) }
        let rated = Date(timeIntervalSinceNow: -3 * 365 * 24 * 3600)
        let picks = Array(DemoCatalog.movies.prefix(4)) + Array(DemoCatalog.shows.prefix(1))
        return IMDbWatchHistory(titles: picks.enumerated().map { index, item in
            IMDbWatchedTitle(imdbID: "tt\(item.tmdbID)", title: item.title, kind: item.mediaType == .tv ? "tvSeries" : "movie",
                             year: item.year, rating: 9 - index % 2, date: rated)
        }, ratingsArePrivate: args.contains("-demoPrivateRatings"))
    }
}

/// A demo IMDb watchlist: a few of the demo movies and shows. "ur0000000" is a private one.
struct DemoIMDbList: IMDbListService {
    func titles(_ ref: IMDbListRef, limit: Int) async throws -> [IMDbListTitle] {
        try await Task.sleep(for: .milliseconds(400))
        if ref == .watchlist(userID: "ur0000000") { throw IMDbWatchlistError.privateOrMissing }
        let picks = Array(DemoCatalog.shows.prefix(2)) + Array(DemoCatalog.movies.suffix(5))
        return picks.map { IMDbListTitle(imdbID: "tt\($0.tmdbID)", title: $0.title, kind: $0.mediaType == .tv ? "tvSeries" : "movie",
                                         year: $0.year) }
    }
}
