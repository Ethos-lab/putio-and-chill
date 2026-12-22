import Foundation
import Testing
@testable import AMDBCore

/// Reads the real MyMoviz pages. Off unless LIVE_LATEST=1 (scripts/check-latest-lists.sh, run before each upload),
/// so a layout change is found before testers see the Latest rows fall back to TMDB.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["LIVE_LATEST"] == "1"))
struct MyMovizLiveTests {
    @Test(arguments: [MediaKind.movie, .tv])
    func theListPageIsReadTheWayTheAppExpects(kind: MediaKind) async throws {
        let url = URL(string: kind == .tv ? "https://mymoviz.co/tvshows/tv-latest" : "https://mymoviz.co/main/latest-movies")!
        let data = try await HTTPRequester(service: "mymoviz", transport: URLSessionTransport())
            .data(.get(url, headers: ["Accept": "text/html", "Accept-Language": "en"]))
        let page = MyMovizClient.read(String(decoding: data, as: UTF8.self), kind: kind)
        print("MYMOVIZ \(kind): \(page.titles.count) titles read as \(page.layout.rawValue), "
              + "\(page.titles.filter { $0.imdbID != nil }.count) with an IMDb id")
        #expect(page.layout != .links, "MyMoviz changed its layout: the app still reads its links, but teach it the new one")
        #expect(page.titles.count >= 5)
        #expect(page.titles.filter { $0.imdbID != nil }.count >= 5)
    }

    @Test(arguments: [MediaKind.movie, .tv])
    func theRowGetsItsTwentyFourTitles(kind: MediaKind) async throws {
        let titles = try await MyMovizClient(kind: kind, transport: URLSessionTransport()).latestTitles()
        #expect(titles.count == MyMovizClient.wanted)
    }
}
