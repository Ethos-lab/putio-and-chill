import Foundation
import Testing
@testable import AMDBCore

/// The fixture is a real search page (October 2026) trimmed to its first two results, with made-up rows for free films
/// added in the same markup. The site itself wasn't reachable from the network this was written on.
@Suite struct LimeTorrentsRecipeTests {
    static func releases(for query: MediaQuery, stub: StubTransport? = nil) async throws -> [Release] {
        let page = try TorrentGalaxyProviderTests.fixture("limetorrents-search")
        let transport = stub ?? StubTransport { _ in (200, Data(page.utf8)) }
        return try await Recipes.provider("limetorrents", transport: transport).releases(for: query)
    }

    let sintel = MediaQuery.movie(imdbID: "tt1727587", title: "Sintel", year: 2010)

    /// One request: every result has its hash in the row. Music and other titles are left out.
    @Test func movieSearchReadsHashesFromTheRows() async throws {
        let page = try TorrentGalaxyProviderTests.fixture("limetorrents-search")
        let stub = StubTransport { _ in (200, Data(page.utf8)) }
        let found = try await Self.releases(for: sintel, stub: stub)
        #expect(stub.requests.map { $0.url?.absoluteString } == ["https://www.limetorrents.fun/search/all/Sintel%202010/seeds/1/"])
        #expect(found.map(\.name) == ["Sintel 2010 1080p BluRay x264 DTS", "Sintel 2010 2160p WEB-DL H 265 & Extras"])
        #expect(found.map(\.infoHash) == [String(repeating: "1", count: 40), String(repeating: "2", count: 40)])
        #expect(found.map(\.seeders) == [1204, 88])
        #expect(found.first?.sizeBytes == Int64(1.12 * 1024 * 1024 * 1024))
        #expect(found.first?.parsed.resolution == .fhd1080)
        #expect(found.first?.link.hasPrefix("magnet:?xt=urn:btih:") == true)
        #expect(found.first?.link.contains("&tr=udp") == true, "the file's trackers are added")
    }

    @Test func episodeSearchKeepsOnlyThatEpisode() async throws {
        let found = try await Self.releases(for: .episode(imdbID: "tt1748166", title: "Pioneer One", season: 1, episode: 2))
        #expect(found.map(\.name) == ["Pioneer One S01E02 720p WEB x264"])
    }

    /// The site's own rows for programs are skipped, and a page without results gives none.
    @Test func otherCategoriesAndEmptyPagesGiveNothing() async throws {
        #expect(try await Self.releases(for: .text("ubuntu")).allSatisfy { !$0.name.contains("Ubuntu") })
        let empty = StubTransport { _ in (200, Data("<html><body><table class=\"table2\"></table></body></html>".utf8)) }
        #expect(try await Self.releases(for: sintel, stub: empty).isEmpty)
    }
}
