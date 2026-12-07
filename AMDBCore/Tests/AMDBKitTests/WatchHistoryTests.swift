import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@MainActor @Suite struct WatchHistoryTests {
    struct FakeHistory: IMDbHistoryService {
        var history = IMDbWatchHistory(titles: [], ratingsArePrivate: false)
        var fails = false
        func watchHistory(_ ref: IMDbListRef, limit: Int) async throws -> IMDbWatchHistory {
            if fails { throw AppError.transport("offline") }
            return history
        }
    }

    static let rated = Date(timeIntervalSince1970: 1_600_000_000)
    static let service = FakeHistory(history: IMDbWatchHistory(titles: [
        IMDbWatchedTitle(imdbID: "tt2692904", title: "Locke", kind: "movie", year: 2013, rating: 8, date: rated),
        IMDbWatchedTitle(imdbID: "tt0903747", title: "Breaking Bad", kind: "tvSeries", year: 2008, rating: nil, date: nil),
        IMDbWatchedTitle(imdbID: "tt0000001", title: "Unknown", kind: "movie", year: nil, rating: 5, date: nil),
    ], ratingsArePrivate: false))

    static func catalog() -> FakeCatalog {
        var catalog = FakeCatalog()
        catalog.imdb = ["tt2692904": CatalogItem(tmdbID: 209274, mediaType: .movie, title: "Locke", genreIDs: [18]),
                        "tt0903747": CatalogItem(tmdbID: 1396, mediaType: .tv, title: "Breaking Bad", genreIDs: [18, 80])]
        catalog.details[949] = TitleDetail(item: CatalogItem(tmdbID: 949, mediaType: .movie, title: "Heat", genreIDs: [80, 53]), imdbID: nil)
        return catalog
    }

    static func played(_ id: Int, _ title: String, seen: Date? = nil, finished: Bool) -> WatchedTitle {
        WatchedTitle(title: FeedTitle(CatalogItem(tmdbID: id, mediaType: .movie, title: title)), rating: nil, lastSeen: seen, finished: finished)
    }

    @Test func matchesIMDbHistoryAndAddsWhatWasPlayedHere() async {
        let history = WatchHistory(fileURL: nil)
        history.configure(link: "https://www.imdb.com/user/ur123456/", service: Self.service, catalog: Self.catalog())
        let lastNight = Date(timeIntervalSince1970: 1_700_000_000)
        let played = [Self.played(949, "Heat", finished: true), Self.played(209274, "Locke", seen: lastNight, finished: false)]
        await history.load(played: played)
        // IMDb titles TMDB doesn't know are left out.
        #expect(history.imdb.map(\.title.title) == ["Locke", "Breaking Bad"])
        #expect(history.problem == nil)

        let all = history.titles(played: played)
        #expect(all.count == 3)
        let locke = all.first { $0.id == "movie-209274" }
        #expect(locke?.rating == 8)
        #expect(locke?.lastSeen == lastNight)
        #expect(locke?.finished == true)
        // A title played here gets its genres (for the moods).
        #expect(all.first { $0.id == "movie-949" }?.title.genreIDs == [80, 53])
    }

    /// Settings' numbers: movies and shows watched on IMDb, how many have a rating, and when it was read.
    @Test func statsCountMoviesShowsAndRatings() async {
        let history = WatchHistory(fileURL: nil)
        history.configure(link: "ur123456", service: Self.service, catalog: Self.catalog())
        #expect(history.stats == IMDbWatchStats(movies: 0, shows: 0, rated: 0))
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        await history.load(now: now)
        // Locke (a movie, rated 8) and Breaking Bad (a show, unrated); the title TMDB doesn't know isn't counted.
        #expect(history.stats == IMDbWatchStats(movies: 1, shows: 1, rated: 1))
        #expect(history.lastLoaded == now)
        #expect(history.lastSyncFailed == false)
    }

    /// IMDb is read again after 15 minutes, not 6 hours; a failed read is reported and keeps the last numbers.
    @Test func readsAgainAfterFifteenMinutesAndReportsAFailedSync() async {
        #expect(WatchHistory.freshFor == 15 * 60)
        let history = WatchHistory(fileURL: nil)
        history.configure(link: "ur123456", service: Self.service, catalog: Self.catalog())
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        await history.load(now: start)
        await history.load(now: start.addingTimeInterval(10 * 60))
        #expect(history.lastLoaded == start, "fresh: not read again after 10 min")
        await history.load(now: start.addingTimeInterval(16 * 60))
        #expect(history.lastLoaded == start.addingTimeInterval(16 * 60), "read again after 16 min")

        var offline = Self.service
        offline.fails = true
        history.configure(link: "ur123456", service: offline, catalog: Self.catalog())
        await history.load(force: true, now: start.addingTimeInterval(20 * 60))
        #expect(history.lastSyncFailed)
        #expect(history.stats.movies == 1, "the last numbers stay")
    }

    @Test func settingsTextForTheStatsAndTheLastSync() {
        #expect(IMDbWatchStats(movies: 12, shows: 3, rated: 9).watchedText == "12 movies · 3 shows")
        #expect(IMDbWatchStats(movies: 1, shows: 1, rated: 1).watchedText == "1 movie · 1 show")
        #expect(IMDbWatchStats(movies: 0, shows: 0, rated: 0).watchedText == "None yet")
        #expect(IMDbWatchStats(movies: 12, shows: 3, rated: 9).ratedText == "9 of 15")
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        #expect(IMDbWatchStats.lastSyncedText(nil, failed: false, loading: true, now: now) == "Syncing…")
        #expect(IMDbWatchStats.lastSyncedText(nil, failed: false, loading: false, now: now) == "Not yet")
        #expect(IMDbWatchStats.lastSyncedText(now.addingTimeInterval(-20), failed: false, loading: false, now: now) == "Just now")
        #expect(IMDbWatchStats.lastSyncedText(now.addingTimeInterval(-5 * 60), failed: false, loading: false, now: now) == "5 min ago")
        #expect(IMDbWatchStats.lastSyncedText(now.addingTimeInterval(-3 * 3600), failed: false, loading: false, now: now) == "3 h ago")
        #expect(IMDbWatchStats.lastSyncedText(now.addingTimeInterval(-5 * 60), failed: true, loading: false, now: now)
                == "Couldn't reach IMDb (last: 5 min ago)")
    }

    @Test func privateRatingsAndListLinksAreExplained() async {
        var hidden = Self.service
        hidden.history = IMDbWatchHistory(titles: [], ratingsArePrivate: true)
        let history = WatchHistory(fileURL: nil)
        history.configure(link: "ur123456", service: hidden, catalog: Self.catalog())
        await history.load()
        #expect(history.problem?.contains("private") == true)

        let list = WatchHistory(fileURL: nil)
        list.configure(link: "https://www.imdb.com/list/ls591814193/", service: Self.service, catalog: Self.catalog())
        await list.load()
        #expect(list.imdb.isEmpty)
        #expect(list.problem?.contains("profile") == true)
    }

    @Test func theSavedHistoryStaysWhenIMDbCantBeReached() async {
        let file = FileManager.default.temporaryDirectory.appending(path: "watch-history-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let first = WatchHistory(fileURL: file)
        first.configure(link: "ur123456", service: Self.service, catalog: Self.catalog())
        await first.load()

        var offline = Self.service
        offline.fails = true
        let next = WatchHistory(fileURL: file)
        next.configure(link: "ur123456", service: offline, catalog: Self.catalog())
        #expect(next.titles(played: []).count == 2, "the saved history, before any load")
        await next.load(force: true)
        #expect(next.imdb.map(\.title.title) == ["Locke", "Breaking Bad"])

        // Another IMDb user's history isn't theirs.
        let other = WatchHistory(fileURL: file)
        other.configure(link: "ur999999", service: offline, catalog: Self.catalog())
        #expect(other.titles(played: []).isEmpty)
    }
}
