import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@MainActor @Suite struct TitleModelTests {
    static let dune = movie(693134, "Dune: Part Two", year: 2024)
    static let severance = show(95396, "Severance")
    static let catalog = FakeCatalog(
        details: [693134: TitleDetail(item: dune, imdbID: "tt15239678"),
                  95396: TitleDetail(item: severance, imdbID: "tt11280740",
                                     seasons: [SeasonSummary(number: 1, name: "Season 1", episodeCount: 9, posterPath: nil),
                                               SeasonSummary(number: 2, name: "Season 2", episodeCount: 10, posterPath: nil)])],
        seasons: [1: [Episode(number: 1, name: "Good News About Hell")], 2: [Episode(number: 4, name: "Woe's Hollow")]])

    func rig() -> (TitleModel, LibraryIndex, TransferMonitor, FakePutio) {
        let store = LocalStore(fileURL: nil)
        let putio = FakePutio()
        let library = LibraryIndex(store: store)
        library.configure(putio: putio, catalog: Self.catalog)
        let transfers = TransferMonitor(store: store, pollInterval: .seconds(3600))
        transfers.configure(putio: putio, library: library)
        return (TitleModel(item: Self.dune, catalog: Self.catalog, library: library, transfers: transfers), library, transfers, putio)
    }

    /// A title that couldn't load can be tried again from the page: the error clears once it loads.
    @Test func loadCanBeTriedAgainAfterAFailure() async {
        var catalog = Self.catalog
        let outage = FakeCatalog.Outage()
        catalog.outage = outage
        let store = LocalStore(fileURL: nil)
        let library = LibraryIndex(store: store)
        let model = TitleModel(item: Self.dune, catalog: catalog, library: library,
                               transfers: TransferMonitor(store: store, pollInterval: .seconds(3600)))
        await model.load()
        #expect(model.detail == nil)
        #expect(model.error != nil)
        #expect(!model.isLoading)

        outage.isOn = false
        await model.load()
        #expect(model.detail?.imdbID == "tt15239678")
        #expect(model.error == nil)
    }

    @Test func movieActionsFollowLibraryAndTransfers() async throws {
        let (model, library, transfers, _) = rig()
        await model.load()
        #expect(model.detail?.imdbID == "tt15239678")
        #expect(model.action() == .get)

        let release = makeRelease("a", seeders: 5, name: "Dune.Part.Two.2024.1080p")
        let tracked = try await transfers.send(release, target: model.target())
        transfers.stop()
        #expect(model.action() == .downloading(transfers.latest(tmdbID: 693134)!))
        try await transfers.cancel(tracked.id)

        let file = PutioFile(id: 9, name: "Dune.mkv", fileType: "VIDEO", startFrom: 0)
        await library.record(file: file, match: LibraryMatch(tmdbID: 693134, mediaType: .movie, season: nil, episode: nil, confidence: 1))
        guard case .play = model.action() else { Issue.record("expected play"); return }
        library.noteProgress(fileID: 9, seconds: 4360)
        guard case let .resume(_, seconds) = model.action() else { Issue.record("expected resume"); return }
        #expect(seconds == 4360)
    }

    /// Stopped in the credits on another device (put.io's position, no "watched" mark): it's watched, so it plays from
    /// the start instead of resuming two minutes before the end.
    @Test func positionInTheCreditsPlaysFromTheStart() async {
        let (model, library, _, _) = rig()
        let file = PutioFile(id: 9, name: "Dune.mkv", fileType: "VIDEO", startFrom: 9700, videoMetadata: .init(duration: 9960))
        await library.record(file: file, match: LibraryMatch(tmdbID: 693134, mediaType: .movie, season: nil, episode: nil, confidence: 1))
        #expect(library.isWatched(fileID: 9))
        #expect(library.entries.first.map(library.startSeconds) == 0)
        guard case .play = model.action() else { Issue.record("expected play, got \(model.action())"); return }
    }

    @Test func movieQueryAndTarget() async {
        let (model, _, _, _) = rig()
        await model.load()
        #expect(model.query() == .movie(imdbID: "tt15239678", title: "Dune: Part Two", year: 2024))
        #expect(model.target().kind == .movie)
    }

    @Test func tvLoadsFirstSeasonAndBuildsEpisodeQuery() async {
        let store = LocalStore(fileURL: nil)
        let library = LibraryIndex(store: store)
        let model = TitleModel(item: Self.severance, catalog: Self.catalog, library: library, transfers: TransferMonitor(store: store))
        await model.load()
        #expect(model.selectedSeason == 1)
        #expect(model.episodes.map(\.number) == [1])
        await model.selectSeason(2)
        #expect(model.episodes.map(\.number) == [4])
        #expect(model.query(season: 2, episode: 4) == .episode(imdbID: "tt11280740", title: "Severance", season: 2, episode: 4))
        #expect(model.query(season: 2) == .season(imdbID: "tt11280740", title: "Severance", season: 2))
        let tv = model.target(season: 2, episode: 4)
        #expect(FolderLayout.standard.displayPath(kind: tv.kind, title: tv.title, season: tv.season) == "TV Series/Severance/Season 2")
    }

    /// TMDB has shows without an IMDb id ("Monster: The Ed Gein Story"): Get, Get season and Versions still have a query.
    @Test func showWithoutIMDbIDIsSearchedByTitle() async {
        let edGein = show(286801, "Monster: The Ed Gein Story", year: 2025)
        let catalog = FakeCatalog(details: [286801: TitleDetail(item: edGein, imdbID: nil,
                                                                seasons: [SeasonSummary(number: 1, name: "Miniseries", episodeCount: 8, posterPath: nil)])],
                                  seasons: [1: [Episode(number: 1, name: "Mother")]])
        let store = LocalStore(fileURL: nil)
        let model = TitleModel(item: edGein, catalog: catalog, library: LibraryIndex(store: store), transfers: TransferMonitor(store: store))
        #expect(model.query(season: 1, episode: 1) == nil)
        #expect(model.queryUnavailableMessage.contains("loading"))
        await model.load()
        #expect(model.query(season: 1, episode: 1) == .episode(imdbID: nil, title: "Monster: The Ed Gein Story", season: 1, episode: 1))
        #expect(model.query(season: 1) == .season(imdbID: nil, title: "Monster: The Ed Gein Story", season: 1))
        #expect(model.query(season: 1)?.searchText == "Monster The Ed Gein Story S01")
    }

    @Test func movieWithoutIMDbIDIsSearchedByTitle() async {
        let film = movie(1, "Some Film", year: 2025)
        let catalog = FakeCatalog(details: [1: TitleDetail(item: film, imdbID: nil)])
        let store = LocalStore(fileURL: nil)
        let model = TitleModel(item: film, catalog: catalog, library: LibraryIndex(store: store), transfers: TransferMonitor(store: store))
        await model.load()
        #expect(model.query() == .movie(imdbID: nil, title: "Some Film", year: 2025))
    }

    @Test func showOpensOnTheSeasonBeingWatched() async {
        let store = LocalStore(fileURL: nil)
        let library = LibraryIndex(store: store)
        library.configure(putio: FakePutio(), catalog: Self.catalog)
        await library.record(file: PutioFile(id: 21, name: "Severance.S02E04.mkv", fileType: "VIDEO", startFrom: 1250),
                             match: LibraryMatch(tmdbID: 95396, mediaType: .tv, season: 2, episode: 4, confidence: 1))
        let model = TitleModel(item: Self.severance, catalog: Self.catalog, library: library, transfers: TransferMonitor(store: store))
        await model.load()
        #expect(model.selectedSeason == 2)
        #expect(model.episodes.map(\.number) == [4])
    }

    @Test func missingDetailReportsError() async {
        let store = LocalStore(fileURL: nil)
        let model = TitleModel(item: movie(1, "Unknown"), catalog: Self.catalog, library: LibraryIndex(store: store),
                               transfers: TransferMonitor(store: store))
        await model.load()
        #expect(model.error != nil)
        #expect(model.query() == nil)
    }

    @Test func seasonMarksShowDownloadsAndWhatsInPutio() async throws {
        let store = LocalStore(fileURL: nil)
        let putio = FakePutio()
        let library = LibraryIndex(store: store)
        library.configure(putio: putio, catalog: Self.catalog)
        let transfers = TransferMonitor(store: store, pollInterval: .seconds(3600))
        transfers.configure(putio: putio, library: library)
        let model = TitleModel(item: Self.severance, catalog: Self.catalog, library: library, transfers: transfers)
        await model.load()
        #expect(model.seasonMark(1) == nil && model.seasonMark(2) == nil)
        // Season 1's only episode TMDB lists is in put.io (the selected season counts its aired episodes).
        await library.record(file: PutioFile(id: 9, name: "Severance.S01E01.mkv", fileType: "VIDEO", size: 1),
                             match: LibraryMatch(tmdbID: 95396, mediaType: .tv, season: 1, episode: 1, confidence: 1, title: "Severance",
                                                 posterPath: nil, backdropPath: nil))
        #expect(model.seasonMark(1) == .inPutio)
        // Season 2 downloading as a pack: its progress; one episode alone: just "downloading".
        let season2 = model.target(season: 2, episode: nil)
        _ = try await transfers.send(makeRelease("p", seeders: 1, name: "Severance.S02"), target: season2)
        transfers.stop()
        #expect(model.seasonMark(2) == .downloading("0%"))
        transfers.dismiss(transfers.tracked[0].id)
        _ = try await transfers.send(makeRelease("e", seeders: 1, name: "Severance.S02E04"), target: model.target(season: 2, episode: 4))
        transfers.stop()
        #expect(model.seasonMark(2) == .downloading(nil))
    }

    /// "In put.io" counts put.io's copies only: a season that's all on a media server isn't in put.io.
    @Test func aSeasonOnAnotherLibraryIsntInPutio() async throws {
        let store = LocalStore(fileURL: nil)
        let library = LibraryIndex(store: store)
        library.configure(putio: FakePutio(), catalog: Self.catalog)
        let model = TitleModel(item: Self.severance, catalog: Self.catalog, library: library,
                               transfers: TransferMonitor(store: store, pollInterval: .seconds(3600)))
        await model.load()
        await library.record(file: PutioFile(id: -9, name: "Severance.S01E01.mkv", fileType: "VIDEO", size: 1),
                             match: LibraryMatch(tmdbID: 95396, mediaType: .tv, season: 1, episode: 1, confidence: 1, title: "Severance",
                                                 posterPath: nil, backdropPath: nil))
        #expect(!model.isSeasonInPutio(1))
        #expect(model.seasonMark(1) == nil)
    }

    /// A season is watched once every episode is (any source's copy); in put.io and unwatched isn't.
    @Test func aSeasonIsWatchedOnceEveryEpisodeIs() async throws {
        let store = LocalStore(fileURL: nil)
        let library = LibraryIndex(store: store)
        library.configure(putio: FakePutio(), catalog: Self.catalog)
        let model = TitleModel(item: Self.severance, catalog: Self.catalog, library: library,
                               transfers: TransferMonitor(store: store, pollInterval: .seconds(3600)))
        await model.load()
        #expect(!model.isSeasonWatched(1))
        await library.record(file: PutioFile(id: 9, name: "Severance.S01E01.mkv", fileType: "VIDEO", size: 1),
                             match: LibraryMatch(tmdbID: 95396, mediaType: .tv, season: 1, episode: 1, confidence: 1, title: "Severance",
                                                 posterPath: nil, backdropPath: nil))
        #expect(!model.isSeasonWatched(1))
        library.noteProgress(fileID: 9, seconds: 3000, watched: true)
        #expect(model.isSeasonWatched(1))
        #expect(!model.isSeasonWatched(2))
        // The file deleted: the episode is still seen.
        await library.forget([9])
        #expect(model.isSeasonWatched(1))
    }

    /// The season menu's Mark items: "as Watched" unless every episode is, "as Unwatched" once any is (both when partly
    /// watched); "as Watched" takes the selected season's aired episodes as shown (another's come from TMDB later).
    @Test func aSeasonOffersMarksByWhatsWatched() async throws {
        let store = LocalStore(fileURL: nil)
        let library = LibraryIndex(store: store)
        library.configure(putio: FakePutio(), catalog: Self.catalog)
        let model = TitleModel(item: Self.severance, catalog: Self.catalog, library: library,
                               transfers: TransferMonitor(store: store, pollInterval: .seconds(3600)))
        await model.load()
        #expect(model.seasonWatchState(2) == WatchedState(any: false, all: false))
        library.markTitleSeen(key: "e:95396:2:3", at: Date())
        let partly = model.seasonWatchState(2)
        #expect(partly.offersWatched && partly.offersUnwatched)
        #expect(model.airedEpisodeNumbers(season: 1) == [1])
        #expect(model.airedEpisodeNumbers(season: 2).isEmpty, "not shown: AppModel asks TMDB")
        library.setWatched(true, .season(tmdbID: 95396, season: 1, episodes: model.airedEpisodeNumbers(season: 1)))
        #expect(model.seasonWatchState(1) == WatchedState(any: true, all: true))
    }

    /// Opened before the library knows where you are: the page starts on Season 1, then moves to the season being
    /// watched once that's known. A season you picked yourself stays.
    @Test func showMovesToTheSeasonBeingWatchedOnceKnown() async {
        let store = LocalStore(fileURL: nil)
        let library = LibraryIndex(store: store)
        library.configure(putio: FakePutio(), catalog: Self.catalog)
        let model = TitleModel(item: Self.severance, catalog: Self.catalog, library: library, transfers: TransferMonitor(store: store))
        await model.load()
        #expect(model.selectedSeason == 1)
        await library.record(file: PutioFile(id: 21, name: "Severance.S02E04.mkv", fileType: "VIDEO", startFrom: 1250),
                             match: LibraryMatch(tmdbID: 95396, mediaType: .tv, season: 2, episode: 4, confidence: 1))
        #expect(model.watchingSeason == 2)
        await model.followWatchingSeason()
        #expect(model.selectedSeason == 2)
        #expect(model.episodes.map(\.number) == [4])
        // Picked by hand: it stays.
        await model.selectSeason(1)
        await model.followWatchingSeason()
        #expect(model.selectedSeason == 1)
    }
}
