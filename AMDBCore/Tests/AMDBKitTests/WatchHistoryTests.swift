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
