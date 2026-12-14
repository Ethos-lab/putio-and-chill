import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// "Mark as Watched" / "Mark as Unwatched" for an episode, a season, a movie or a whole show: the same writes as
/// finishing playback (watched), or an unwatched mark that clears every copy's position (unwatched), followed by the
/// profile's other devices; the main profile's also go to put.io, Plex and Jellyfin. Guest marks nothing.
@MainActor @Suite struct WatchedMarksTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    static let day: TimeInterval = 86_400
    static let show = 95396
    static func episode(_ season: Int, _ number: Int) -> LibraryMatch {
        LibraryMatch(tmdbID: show, mediaType: .tv, season: season, episode: number, confidence: 1, title: "Severance")
    }
    static let movie = LibraryMatch(tmdbID: 603, mediaType: .movie, season: nil, episode: nil, confidence: 1, title: "The Matrix")
    static func key(_ season: Int, _ number: Int) -> String { "e:\(show):\(season):\(number)" }

    static func file(_ id: Int64, _ name: String = "Severance.S02E04.mkv") -> PutioFile {
        PutioFile(id: id, name: name, fileType: "VIDEO")
    }

    /// Another profile's library (nothing goes to put.io or a server).
    func library() -> LibraryIndex {
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.adoptWatchState(ProfileWatchState(), followsShared: false)
        return library
    }

    func entry(_ library: LibraryIndex, _ id: Int64) throws -> LibraryEntry {
        try #require(library.entries.first { $0.id == id })
    }

    // MARK: Episode

    @Test func anEpisodeMarkedWatchedIsWatchedOnEveryCopy() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode(2, 4))
        await library.record(file: Self.file(20, "Severance.S02E04.2160p.mkv"), match: Self.episode(2, 4))
        library.noteProgress(fileID: 20, seconds: 600, now: Self.t0)
        let now = Self.t0.addingTimeInterval(Self.day + 0.000_4)
        let copies = library.setWatched(true, .episode(EpisodeKey(tmdbID: Self.show, season: 2, episode: 4)), now: now)
        #expect(Set(copies.map(\.id)) == [12, 20])
        let at = ProfileFile.rounded(now)
        #expect(library.exportWatchState().titles[Self.key(2, 4)] == TitleMark(watched: true, at: at))
        for id: Int64 in [12, 20] {
            let position = try #require(library.exportWatchState().positions[id])
            #expect(position.finishedAt == at, "the finished position, as when playback ends")
            #expect(position.seconds == 0)
            #expect(library.isWatched(try entry(library, id)))
            #expect(library.startSeconds(for: try entry(library, id)) == 0)
        }
        #expect(library.watchedEpisodes(tmdbID: Self.show, season: 2) == [4])
    }

    @Test func anEpisodeMarkedUnwatchedClearsEveryCopy() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode(2, 4))
        await library.record(file: Self.file(20, "Severance.S02E04.2160p.mkv"), match: Self.episode(2, 4))
        library.noteProgress(fileID: 20, seconds: 600, now: Self.t0)
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0.addingTimeInterval(3600), watched: true)
        #expect(library.isWatched(try entry(library, 20)))
        let now = Self.t0.addingTimeInterval(Self.day)
        let copies = library.setWatched(false, .episode(EpisodeKey(tmdbID: Self.show, season: 2, episode: 4)), now: now)
        #expect(Set(copies.map(\.id)) == [12, 20])
        #expect(library.exportWatchState().titles[Self.key(2, 4)] == TitleMark(watched: false, at: ProfileFile.rounded(now)))
        for id: Int64 in [12, 20] {
            let copy = try entry(library, id)
            #expect(!library.isWatched(copy))
            #expect(!library.isFileWatched(copy))
            #expect(library.resumeSeconds(for: copy) == 0, "positions of every copy cleared")
        }
        #expect(library.watchedEpisodes(tmdbID: Self.show, season: 2).isEmpty)
        #expect(!library.hasWatchedMark(tmdbID: Self.show, kind: .tv, season: 2, episode: 4))
    }

    @Test func anEpisodeWithNoFileIsMarkedByItsTitleOnly() {
        let library = library()
        let copies = library.setWatched(true, .episode(EpisodeKey(tmdbID: Self.show, season: 1, episode: 3)), now: Self.t0)
        #expect(copies.isEmpty)
        #expect(library.hasWatchedMark(tmdbID: Self.show, kind: .tv, season: 1, episode: 3))
        #expect(library.watchedEpisodes(tmdbID: Self.show, season: 1) == [3])
        library.setWatched(false, .episode(EpisodeKey(tmdbID: Self.show, season: 1, episode: 3)), now: Self.t0.addingTimeInterval(60))
        #expect(library.watchedEpisodes(tmdbID: Self.show, season: 1).isEmpty)
    }

    // MARK: Season

    @Test func aSeasonMarkedWatchedMarksItsEpisodesAndTheLibrarysCopies() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode(2, 4))
        await library.record(file: Self.file(21, "Severance.S02E09.mkv"), match: Self.episode(2, 9))
        // Episode 2 was watched before: it keeps its date.
        library.markTitleSeen(key: Self.key(2, 2), at: Self.t0)
        let now = Self.t0.addingTimeInterval(Self.day)
        let copies = library.setWatched(true, .season(tmdbID: Self.show, season: 2, episodes: [1, 2, 3, 4]), now: now)
        #expect(Set(copies.map(\.id)) == [12, 21])
        #expect(library.watchedEpisodes(tmdbID: Self.show, season: 2) == [1, 2, 3, 4, 9])
        #expect(library.exportWatchState().titles[Self.key(2, 2)] == TitleMark(watched: true, at: Self.t0), "already watched: untouched")
        #expect(library.exportWatchState().titles[Self.key(2, 1)] == TitleMark(watched: true, at: ProfileFile.rounded(now)))
        #expect(library.watchedEpisodes(tmdbID: Self.show, season: 1).isEmpty, "another season")
    }

    @Test func aSeasonMarkedUnwatchedUnmarksItsWatchedEpisodesOnly() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode(2, 4))
        await library.record(file: Self.file(13, "Severance.S02E05.mkv"), match: Self.episode(2, 5))
        await library.record(file: Self.file(30, "Severance.S01E01.mkv"), match: Self.episode(1, 1))
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        library.noteProgress(fileID: 13, seconds: 700, now: Self.t0)
        library.noteProgress(fileID: 30, seconds: 0, now: Self.t0, watched: true)
        library.markTitleSeen(key: Self.key(2, 1), at: Self.t0)
        let copies = library.setWatched(false, .season(tmdbID: Self.show, season: 2, episodes: []), now: Self.t0.addingTimeInterval(Self.day))
        #expect(copies.map(\.id) == [12])
        #expect(library.watchedEpisodes(tmdbID: Self.show, season: 2).isEmpty)
        #expect(library.resumeSeconds(fileID: 13) == 700, "a started episode wasn't watched: it keeps its place")
        #expect(library.watchedEpisodes(tmdbID: Self.show, season: 1) == [1], "another season")
    }

    // MARK: Movie

    @Test func aMovieMarkedWatchedThenUnwatched() async throws {
        let library = library()
        await library.record(file: Self.file(40, "The.Matrix.1999.mkv"), match: Self.movie)
        await library.record(file: Self.file(41, "The.Matrix.1999.2160p.mkv"), match: Self.movie)
        library.noteProgress(fileID: 41, seconds: 3000, now: Self.t0)
        #expect(!library.movieWatchState(tmdbID: 603).any)
        library.setWatched(true, .movie(tmdbID: 603), now: Self.t0.addingTimeInterval(60))
        let (first, second) = (try entry(library, 40), try entry(library, 41))
        #expect(library.isWatched(first) && library.isWatched(second))
        #expect(library.movieWatchState(tmdbID: 603) == WatchedState(any: true, all: true))
        library.setWatched(false, .movie(tmdbID: 603), now: Self.t0.addingTimeInterval(120))
        #expect(!library.isWatched(first) && !library.isWatched(second))
        #expect(library.resumeSeconds(fileID: 41) == 0)
        #expect(library.exportWatchState().titles["m:603"]?.watched == false)
        #expect(library.movieWatchState(tmdbID: 603) == WatchedState(any: false, all: false))
    }

    @Test func aMovieNotInTheLibraryIsMarkedByItsTitle() {
        let library = library()
        library.setWatched(true, .movie(tmdbID: 7), now: Self.t0)
        #expect(library.hasWatchedMark(tmdbID: 7, kind: .movie))
        #expect(library.movieWatchState(tmdbID: 7).all)
        library.setWatched(false, .movie(tmdbID: 7), now: Self.t0.addingTimeInterval(1))
        #expect(!library.hasWatchedMark(tmdbID: 7, kind: .movie))
    }

    // MARK: Show

    @Test func aShowMarkedWatchedMarksEveryEpisodeAndTheShow() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode(2, 4))
        await library.record(file: Self.file(30, "Severance.S01E01.mkv"), match: Self.episode(1, 1))
        #expect(library.showWatchState(tmdbID: Self.show) == WatchedState(any: false, all: false))
        let known = [EpisodeKey(tmdbID: Self.show, season: 1, episode: 2), EpisodeKey(tmdbID: Self.show, season: 2, episode: 1)]
        let copies = library.setWatched(true, .show(tmdbID: Self.show, episodes: known), now: Self.t0)
        #expect(Set(copies.map(\.id)) == [12, 30])
        #expect(library.watchedEpisodes(tmdbID: Self.show, season: 1) == [1, 2])
        #expect(library.watchedEpisodes(tmdbID: Self.show, season: 2) == [1, 4])
        #expect(library.exportWatchState().titles[TitleMarks.showKey(tmdbID: Self.show)]?.watched == true)
        #expect(library.showWatchState(tmdbID: Self.show) == WatchedState(any: true, all: true))

        library.setWatched(false, .show(tmdbID: Self.show), now: Self.t0.addingTimeInterval(60))
        #expect(library.watchedEpisodes(tmdbID: Self.show, season: 1).isEmpty)
        #expect(library.watchedEpisodes(tmdbID: Self.show, season: 2).isEmpty)
        #expect(library.exportWatchState().titles[TitleMarks.showKey(tmdbID: Self.show)]?.watched == false)
        #expect(library.showWatchState(tmdbID: Self.show) == WatchedState(any: false, all: false))
    }

    @Test func aShowPartlyWatchedOffersBoth() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode(2, 4))
        await library.record(file: Self.file(13, "Severance.S02E05.mkv"), match: Self.episode(2, 5))
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        #expect(library.showWatchState(tmdbID: Self.show) == WatchedState(any: true, all: false))
    }

    @Test func aShowsAiredEpisodesComeFromTMDBSpecialsAside() async {
        var catalog = FakeCatalog()
        let item = CatalogItem(tmdbID: Self.show, mediaType: .tv, title: "Severance")
        catalog.details[Self.show] = TitleDetail(item: item, imdbID: nil, seasons: [
            SeasonSummary(number: 0, name: "Specials", episodeCount: 1, posterPath: nil),
            SeasonSummary(number: 1, name: "Season 1", episodeCount: 2, posterPath: nil),
        ])
        catalog.seasons = [0: [Episode(number: 1, name: "Special")],
                           1: [Episode(number: 1, name: "One", airDate: "2022-02-18"),
                               Episode(number: 2, name: "Two", airDate: "2099-01-01")]]
        let aired = await ShowEpisodes.aired(tmdbID: Self.show, catalog: catalog, today: Self.t0)
        #expect(aired == [EpisodeKey(tmdbID: Self.show, season: 1, episode: 1)])
        #expect(await ShowEpisodes.aired(tmdbID: 1, catalog: catalog, today: Self.t0).isEmpty, "TMDB doesn't know it")
    }

    // MARK: Other devices

    /// The profile's file carries the unwatched mark and the cleared position: another device that watched it itself
    /// (its own finished position, its own older watch-log entry) follows the newer unwatched mark.
    @Test func anotherDeviceFollowsAnUnwatchThroughTheProfileFile() async throws {
        let here = library()
        await here.record(file: Self.file(12), match: Self.episode(2, 4))
        here.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        let there = library()
        await there.record(file: Self.file(12), match: Self.episode(2, 4))
        await there.record(file: Self.file(-5, "S02E04.mkv"), match: Self.episode(2, 4))
        there.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        there.noteProgress(fileID: -5, seconds: 0, now: Self.t0.addingTimeInterval(10), watched: true)
        let before = there.exportWatchState()

        here.setWatched(false, .episode(EpisodeKey(tmdbID: Self.show, season: 2, episode: 4)), now: Self.t0.addingTimeInterval(Self.day))
        var profile = ProfileFileTests.profile()
        profile.watch = here.exportWatchState()
        let read = try ProfileFile.decode(ProfileFile.encode(profile))
        let positions = read.watch.positions.filter { before.positions[$0.key] != $0.value }
        let titles = read.watch.titles.filter { before.titles[$0.key] != $0.value }
        there.noteProfileCopy(positions: positions, hiddenCards: [:], titles: titles)
        #expect(!there.isWatched(try entry(there, 12)))
        #expect(!there.isWatched(try entry(there, -5)), "its own copy too")
        #expect(there.watchedEpisodes(tmdbID: Self.show, season: 2).isEmpty)
        // Its older watch-log entry, replayed, doesn't mark it again.
        there.noteOtherDevices([WatchLogEntry(fileID: 12, tmdbID: Self.show, kind: .tv, season: 2, episode: 4, title: "Severance",
                                              seconds: 0, at: Self.t0, watched: true)])
        #expect(!there.isWatched(try entry(there, 12)))
        #expect(there.exportWatchState().titles[Self.key(2, 4)]?.watched == false)
    }

    /// A position from another device that's just 0 (put.io read nothing there, say) isn't an unwatch: a watched copy
    /// stays watched unless the title's mark says it was unwatched then.
    @Test func aZeroPositionFromAnotherDeviceIsNoUnwatch() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode(2, 4))
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        library.noteProfileCopy(positions: [12: WatchProgress(seconds: 0, at: Self.t0.addingTimeInterval(60), source: .otherDevice)],
                                hiddenCards: [:])
        #expect(library.isWatched(try entry(library, 12)))
    }

    @Test func anotherDeviceFollowsAnUnwatchThroughTheWatchLog() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode(2, 4))
        await library.record(file: Self.file(20, "Severance.S02E04.2160p.mkv"), match: Self.episode(2, 4))
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        library.noteProgress(fileID: 20, seconds: 0, now: Self.t0.addingTimeInterval(10), watched: true)
        let unwatched = Self.t0.addingTimeInterval(Self.day)
        func log(_ id: Int64, at: Date, watched: Bool) -> WatchLogEntry {
            WatchLogEntry(fileID: id, tmdbID: Self.show, kind: .tv, season: 2, episode: 4, title: "Severance", seconds: 0, at: at,
                          watched: watched ? true : nil, unwatched: watched ? nil : true)
        }
        library.noteOtherDevices([log(12, at: unwatched, watched: false), log(20, at: Self.t0.addingTimeInterval(10), watched: true)])
        #expect(!library.isWatched(try entry(library, 12)))
        #expect(!library.isWatched(try entry(library, 20)), "every copy")
        #expect(library.exportWatchState().titles[Self.key(2, 4)] == TitleMark(watched: false, at: ProfileFile.rounded(unwatched)))
        // Replayed: nothing changes. Watched again later anywhere: watched.
        library.noteOtherDevices([log(12, at: unwatched, watched: false), log(20, at: Self.t0.addingTimeInterval(10), watched: true)])
        #expect(!library.isWatched(try entry(library, 20)))
        library.noteOtherDevices([log(20, at: unwatched.addingTimeInterval(3600), watched: true)])
        #expect(library.isWatched(try entry(library, 20)))
        #expect(library.exportWatchState().titles[Self.key(2, 4)]?.watched == true)
    }

    // MARK: put.io, Plex and Jellyfin

    func mainIndex(_ putio: FakePutio, _ source: FakeSource) async -> LibraryIndex {
        let index = LibraryIndex(store: LocalStore(fileURL: nil))
        index.configure(sources: [PutioSource(putio: putio), source], putio: putio, catalog: MultiSourceTests.catalog())
        await index.refresh()
        await index.record(file: Self.file(12, "The.Matrix.1999.mkv"), match: Self.movie)
        return index
    }

    @Test func theMainProfileTellsPutioAndTheServers() async throws {
        let putio = FakePutio()
        let item = FakeSource.item("matrix", name: "The.Matrix.1999.mkv", known: KnownMatch(tmdbID: 603, kind: .movie))
        let source = FakeSource(items: [item])
        let index = await mainIndex(putio, source)
        #expect(index.followsSharedWatchState)
        let copies = index.setWatched(true, .movie(tmdbID: 603), now: Self.t0)
        #expect(Set(copies.map(\.id)) == [12, item.entry.id])
        await index.sendWatched(true, copies: copies)
        #expect(putio.startFromResets == [12], "put.io's start-from cleared")
        #expect(source.played.map(\.played) == [true])
        #expect(source.played.map(\.id) == [item.entry.id])
        #expect(index.pendingPositions.isEmpty)

        let again = index.setWatched(false, .movie(tmdbID: 603), now: Self.t0.addingTimeInterval(60))
        await index.sendWatched(false, copies: again)
        #expect(putio.startFromResets == [12, 12])
        #expect(source.played.map(\.played) == [true, false])
    }

    @Test func anotherProfileTellsNoOne() async throws {
        let putio = FakePutio()
        let item = FakeSource.item("matrix", name: "The.Matrix.1999.mkv", known: KnownMatch(tmdbID: 603, kind: .movie))
        let source = FakeSource(items: [item])
        let index = await mainIndex(putio, source)
        index.adoptWatchState(ProfileWatchState(), followsShared: false)
        let copies = index.setWatched(true, .movie(tmdbID: 603), now: Self.t0)
        #expect(copies.count == 2)
        await index.sendWatched(true, copies: copies)
        #expect(putio.startFromResets.isEmpty && putio.startFromSets.isEmpty)
        #expect(source.played.isEmpty)
        #expect(index.isWatched(fileID: 12), "its own mark")
    }

    @Test func guestsLibraryMarksNothing() async throws {
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.adoptWatchState(ProfileWatchState(), followsShared: false, inMemoryOnly: true)
        await library.record(file: Self.file(40, "The.Matrix.1999.mkv"), match: Self.movie)
        #expect(library.setWatched(true, .movie(tmdbID: 603), now: Self.t0).isEmpty)
        #expect(library.exportWatchState().titles.isEmpty)
        #expect(!library.isWatched(fileID: 40))
    }
}

/// The app's side: the finished list for auto-clean, the shared watch log, and Guest.
@MainActor @Suite struct AppWatchedMarksTests {
    static let now = ProfilesTests.now
    static let matrix = LibraryMatch(tmdbID: 603, mediaType: .movie, season: nil, episode: nil, confidence: 1, title: "The Matrix")

    func makeApp(_ putio: FakePutio = FakePutio(), keychain: (any WatchLogStore)? = InMemoryWatchLogStore()) -> AppModel {
        AppProfilesTests().makeApp(putio, keychain: keychain)
    }

    @Test func watchedThenUnwatchedWritesTheFinishedListAndTheWatchLog() async throws {
        let putio = FakePutio()
        let app = makeApp(putio)
        await app.startProfiles(now: Self.now)
        await app.library.record(file: PutioFile(id: 40, name: "The.Matrix.1999.mkv", fileType: "VIDEO"), match: Self.matrix)

        await app.setWatched(true, .movie(tmdbID: 603), now: Self.now)
        #expect(app.library.isWatched(fileID: 40))
        #expect(await app.store.snapshot.finished.map(\.fileID) == [40], "auto-clean may take it, as after playback")
        let logged = try #require(app.watchLog.entries.first { $0.fileID == 40 })
        #expect(logged.watched == true)
        #expect(logged.tmdbID == 603 && logged.kind == .movie)
        #expect(putio.startFromResets == [40])

        await app.setWatched(false, .movie(tmdbID: 603), now: Self.now.addingTimeInterval(60))
        #expect(!app.library.isWatched(fileID: 40))
        #expect(await app.store.snapshot.finished.isEmpty, "the finished entry dropped")
        let unlogged = try #require(app.watchLog.entries.first { $0.fileID == 40 })
        #expect(unlogged.isMarkedUnwatched && unlogged.watched == nil, "marked unwatched, so other devices follow")
        #expect(unlogged.at == ProfileFile.rounded(Self.now.addingTimeInterval(60)))
    }

    @Test func aBigMarkKeepsTheWatchLogsOtherPlays() async throws {
        let app = makeApp()
        await app.startProfiles(now: Self.now)
        app.watchLog.record(WatchLogEntry(fileID: 1, name: "Heat.mkv", seconds: 600, at: Self.now))
        let files = (1...30).map { number in
            (file: PutioFile(id: Int64(100 + number), name: "Severance.S01E\(number).mkv", fileType: "VIDEO"),
             match: LibraryMatch(tmdbID: 95396, mediaType: .tv, season: 1, episode: number, confidence: 1, title: "Severance"))
        }
        await app.library.record(files)
        await app.setWatched(true, .show(tmdbID: 95396), now: Self.now.addingTimeInterval(60))
        #expect(app.library.watchedEpisodes(tmdbID: 95396, season: 1).count == 30)
        #expect(app.watchLog.entries.count == AppModel.markLogLimit + 1)
        #expect(app.watchLog.entries.contains { $0.fileID == 1 }, "Continue Watching's plays stay")
        #expect(app.watchLog.entries.contains { $0.fileID == 130 }, "the latest episodes are logged")
    }

    @Test func guestCantMark() async throws {
        let putio = FakePutio()
        let keychain = InMemoryWatchLogStore()
        let app = makeApp(putio, keychain: keychain)
        await app.startProfiles(now: Self.now)
        await app.library.record(file: PutioFile(id: 40, name: "The.Matrix.1999.mkv", fileType: "VIDEO"), match: Self.matrix)
        await app.pickProfile(Profile.guestID)
        #expect(app.isGuest)
        await app.setWatched(true, .movie(tmdbID: 603), now: Self.now)
        await app.setWatched(true, .episode(EpisodeKey(tmdbID: 95396, season: 1, episode: 1)), now: Self.now)
        #expect(!app.library.isWatched(fileID: 40))
        #expect(!app.library.hasWatchedMark(tmdbID: 603, kind: .movie))
        #expect(app.library.exportWatchState().titles.isEmpty)
        #expect(app.watchLog.entries.isEmpty)
        #expect(await app.store.snapshot.finished.isEmpty)
        #expect(putio.startFromResets.isEmpty && putio.startFromSets.isEmpty)
    }

    /// A slow TMDB (Severance's two seasons, Season 1 aired, Season 2 not in the library).
    static func slowCatalog() -> FakeCatalog {
        var catalog = FakeCatalog()
        let item = CatalogItem(tmdbID: 95396, mediaType: .tv, title: "Severance")
        catalog.details[95396] = TitleDetail(item: item, imdbID: nil, seasons: [
            SeasonSummary(number: 1, name: "Season 1", episodeCount: 2, posterPath: nil),
        ])
        catalog.seasons = [1: [Episode(number: 1, name: "One", airDate: "2022-02-18"),
                               Episode(number: 2, name: "Two", airDate: "2022-02-25")]]
        catalog.seasonDelay = .milliseconds(400)
        return catalog
    }

    func makeApp(catalog: FakeCatalog) -> AppModel {
        let factory = ServiceFactory(makePutio: { _ in FakePutio() }, makeCatalog: { _ in catalog }, makeProvider: { _ in nil },
                                     imdbLists: IMDbWatchlistTests.FakeList(), imdbHistory: WatchHistoryTests.FakeHistory())
        return AppModel(tokens: InMemoryTokenStore([.putio: "p", .tmdb: "t"]), defaults: testDefaults(),
                        store: LocalStore(fileURL: nil), factory: factory, libraryCache: LibraryCache(fileURL: nil),
                        watchLogStore: InMemoryWatchLogStore(), profilesDirectory: nil)
    }

    /// A whole show or a season not shown asks TMDB for its episodes first: they're marked, and `markingTitles` says
    /// so meanwhile.
    @Test func aShowOrSeasonWithoutEpisodesAsksTMDB() async throws {
        let app = makeApp(catalog: Self.slowCatalog())
        await app.startProfiles(now: Self.now)
        let mark = Task { await app.setWatched(true, .season(tmdbID: 95396, season: 1, episodes: []), now: Self.now) }
        try await Task.sleep(for: .milliseconds(100))
        #expect(app.markingTitles == [95396], "the menus show it's being marked")
        await mark.value
        #expect(app.markingTitles.isEmpty)
        #expect(app.library.watchedEpisodes(tmdbID: 95396, season: 1) == [1, 2])

        await app.setWatched(false, .show(tmdbID: 95396), now: Self.now.addingTimeInterval(60))
        #expect(app.library.watchedEpisodes(tmdbID: 95396, season: 1).isEmpty)
        await app.setWatched(true, .show(tmdbID: 95396), now: Self.now.addingTimeInterval(120))
        #expect(app.library.watchedEpisodes(tmdbID: 95396, season: 1) == [1, 2])
        #expect(app.library.showWatchState(tmdbID: 95396).all)
    }

    /// Another profile picked while TMDB lists the episodes: the mark is dropped. Nothing lands on the new profile
    /// (no marks, no finished list, no log), and the old one didn't get it either (it wasn't active any more).
    @Test func aProfileSwitchDuringTheTMDBWaitDropsTheMark() async throws {
        let app = makeApp(catalog: Self.slowCatalog())
        await app.startProfiles(now: Self.now)
        await app.library.record(file: PutioFile(id: 41, name: "Severance.S01E01.mkv", fileType: "VIDEO"),
                                 match: LibraryMatch(tmdbID: 95396, mediaType: .tv, season: 1, episode: 1, confidence: 1,
                                                     title: "Severance"))
        let sara = AppProfilesTests().sara(app)
        await app.profiles.add(sara)

        for target in [MarkTarget.show(tmdbID: 95396), .season(tmdbID: 95396, season: 1, episodes: [])] {
            let mark = Task { await app.setWatched(true, target, now: Self.now) }
            try await Task.sleep(for: .milliseconds(100))
            #expect(!app.markingTitles.isEmpty, "waiting for TMDB")
            let switchTo = app.profiles.active?.id == sara.id ? try #require(app.profiles.all.first(where: \.isMain)?.id) : sara.id
            await app.switchProfile(to: switchTo)
            await mark.value
            #expect(app.library.exportWatchState().titles.isEmpty, "nothing on \(switchTo)")
            #expect(!app.library.isWatched(fileID: 41))
            #expect(app.watchLog.entries.isEmpty)
            #expect(await app.store.snapshot.finished.isEmpty)
        }
    }

    @Test func kidsCanMarkTheirOwn() async throws {
        let app = makeApp()
        await app.startProfiles(now: Self.now)
        var kids = Profile(name: "Kids", icon: .paw, isMain: false, settings: app.settings.personal, now: Self.now)
        kids.kids = KidsInfo(birthYear: 2015, birthMonth: 1)
        await app.profiles.add(kids)
        await app.switchProfile(to: kids.id)
        #expect(app.isKidsActive)
        await app.setWatched(true, .movie(tmdbID: 603), now: Self.now)
        #expect(app.library.hasWatchedMark(tmdbID: 603, kind: .movie))
    }
}
