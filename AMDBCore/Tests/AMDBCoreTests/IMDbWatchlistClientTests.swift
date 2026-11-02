import Foundation
import Testing
@testable import AMDBCore

@Suite struct IMDbWatchlistClientTests {
    @Test func linksAndIDs() {
        #expect(IMDbListRef.parse("https://www.imdb.com/user/ur197805275/watchlist/?ref_=nv_usr_wl_all_0") == .watchlist(userID: "ur197805275"))
        #expect(IMDbListRef.parse("https://m.imdb.com/user/ur197805275/") == .watchlist(userID: "ur197805275"))
        #expect(IMDbListRef.parse("  ur197805275 ") == .watchlist(userID: "ur197805275"))
        #expect(IMDbListRef.parse("https://www.imdb.com/list/ls591814193/") == .list(id: "ls591814193"))
        #expect(IMDbListRef.parse("https://www.imdb.com/title/tt2692904/") == nil)
        #expect(IMDbListRef.parse("hello") == nil)
        // IMDb's newer share links name the profile, not the user id.
        #expect(IMDbListRef.parse("https://www.imdb.com/user/p.e4i6drw4u7r3p4ihorf644fcaa/watchlist/?ref_=ext_shr_lnk")
            == .profileWatchlist(profileID: "p.e4i6drw4u7r3p4ihorf644fcaa"))
        #expect(IMDbListRef.parse("imdb.com/title/tt123/?ref_=sp.abc") == nil)
    }

    @Test func readsEveryPageInOrder() async throws {
        let first = #"{"data":{"list":{"titleListItemSearch":{"total":3,"pageInfo":{"hasNextPage":true,"endCursor":"abc"},"edges":[{"listItem":{"id":"tt2692904","titleText":{"text":"Locke"},"titleType":{"id":"movie"},"releaseYear":{"year":2013}}},{"listItem":{"id":"tt0903747","titleText":{"text":"Breaking Bad"},"titleType":{"id":"tvSeries"},"releaseYear":{"year":2008}}}]}}}}"#
        let second = #"{"data":{"list":{"titleListItemSearch":{"total":3,"pageInfo":{"hasNextPage":false,"endCursor":null},"edges":[{"listItem":{"id":"tt0044409","titleText":{"text":"Beauties of the Night"},"titleType":{"id":"movie"},"releaseYear":{"year":1952}}}]}}}}"#
        let calls = Counter()
        let stub = StubTransport { request in
            let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            calls.increment()
            return (200, Data((body.contains("after") ? second : first).utf8))
        }
        let titles = try await IMDbWatchlistClient(transport: stub).titles(.watchlist(userID: "ur1"))
        #expect(titles.map(\.imdbID) == ["tt2692904", "tt0903747", "tt0044409"])
        #expect(titles[1].isShow)
        #expect(!titles[0].isShow)
        #expect(calls.value == 2)
    }

    @Test func profileLinksAreLookedUpToTheirUser() async throws {
        let stub = StubTransport { request in
            let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            if body.contains("userProfile") { return (200, Data(#"{"data":{"userProfile":{"userId":"ur235322355"}}}"#.utf8)) }
            #expect(body.contains("ur235322355"))
            return (200, Data(#"{"data":{"list":{"titleListItemSearch":{"total":1,"pageInfo":{"hasNextPage":false},"edges":[{"listItem":{"id":"tt33539520","titleText":{"text":"Neagley"},"titleType":{"id":"tvSeries"},"releaseYear":{"year":2026}}}]}}}}"#.utf8))
        }
        let titles = try await IMDbWatchlistClient(transport: stub).titles(.profileWatchlist(profileID: "p.e4i6drw4u7r3p4ihorf644fcaa"))
        #expect(titles.map(\.title) == ["Neagley"])
    }

    static let ratingsPage = #"""
    {"data":{"userRatings":{"total":3,"pageInfo":{"hasNextPage":false,"endCursor":null},"edges":[
    {"node":{"title":{"id":"tt2692904","titleText":{"text":"Locke"},"titleType":{"id":"movie"},"releaseYear":{"year":2013},"series":null},"userRating":{"value":8,"date":"2021-03-01T10:00:00.000Z"}}},
    {"node":{"title":{"id":"tt3834040","titleText":{"text":"In the Forest of the Night"},"titleType":{"id":"tvEpisode"},"releaseYear":{"year":2014},"series":{"series":{"id":"tt0436992","titleText":{"text":"Doctor Who"},"titleType":{"id":"tvSeries"},"releaseYear":{"year":2005}}}},"userRating":{"value":6,"date":"2014-10-26T08:06:00.945Z"}}},
    {"node":{"title":{"id":"tt0436992","titleText":{"text":"Doctor Who"},"titleType":{"id":"tvSeries"},"releaseYear":{"year":2005},"series":null},"userRating":{"value":9,"date":"2012-01-01T00:00:00.000Z"}}}]}}}
    """#
    static let checkInsPage = #"""
    {"data":{"list":{"titleListItemSearch":{"total":3,"pageInfo":{"hasNextPage":false,"endCursor":null},"edges":[
    {"node":{"createdDate":"2023-05-05T00:00:00.000Z"},"listItem":{"id":"tt2692904","titleText":{"text":"Locke"},"titleType":{"id":"movie"},"releaseYear":{"year":2013},"series":null}},
    {"node":{"createdDate":"2020-01-01T00:00:00.000Z"},"listItem":{"id":"tt0816692","titleText":{"text":"Interstellar"},"titleType":{"id":"movie"},"releaseYear":{"year":2014},"series":null}},
    {"node":{"createdDate":"2020-01-02T00:00:00.000Z"},"listItem":{"id":"tt1234567","titleText":{"text":"A Game"},"titleType":{"id":"videoGame"},"releaseYear":{"year":2019},"series":null}}]}}}}
    """#

    @Test func watchHistoryMergesRatingsAndCheckIns() async throws {
        let stub = StubTransport { request in
            let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            #expect(body.contains("ur1"))
            return (200, Data((body.contains("CHECK_INS") ? Self.checkInsPage : Self.ratingsPage).utf8))
        }
        let history = try await IMDbWatchlistClient(transport: stub).watchHistory(.watchlist(userID: "ur1"))
        // Newest first; an episode counts as its show (its date, not its rating); games aren't watched.
        #expect(history.titles.map(\.imdbID) == ["tt2692904", "tt0816692", "tt0436992"])
        #expect(history.titles.map(\.rating) == [8, nil, 9])
        #expect(history.titles[0].date == ISO8601DateFormatter().date(from: "2023-05-05T00:00:00Z"))
        #expect(history.titles[2].isShow)
        #expect(history.titles[2].date?.timeIntervalSince1970.rounded() == ISO8601DateFormatter().date(from: "2014-10-26T08:06:01Z")?.timeIntervalSince1970)
        #expect(!history.ratingsArePrivate)
    }

    @Test func privateRatingsStillGiveCheckIns() async throws {
        let stub = StubTransport { request in
            let body = String(data: request.httpBody ?? Data(), encoding: .utf8) ?? ""
            if body.contains("CHECK_INS") { return (200, Data(Self.checkInsPage.utf8)) }
            return (200, Data(#"{"errors":[{"message":"Authentication required","extensions":{"isRetryable":false}}],"data":null}"#.utf8))
        }
        let history = try await IMDbWatchlistClient(transport: stub).watchHistory(.watchlist(userID: "ur1"))
        #expect(history.ratingsArePrivate)
        #expect(history.titles.map(\.imdbID) == ["tt2692904", "tt0816692"])
    }

    @Test func aListHasNoWatchHistory() async throws {
        let stub = StubTransport { _ in
            Issue.record("no request for a list")
            return (500, Data())
        }
        let history = try await IMDbWatchlistClient(transport: stub).watchHistory(.list(id: "ls1"))
        #expect(history.titles.isEmpty)
    }

    @Test func aPrivateWatchlistSaysSo() async {
        let stub = StubTransport(json: #"{"data":{"list":null}}"#)
        await #expect(throws: IMDbWatchlistError.privateOrMissing) {
            try await IMDbWatchlistClient(transport: stub).titles(.watchlist(userID: "ur1"))
        }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}
