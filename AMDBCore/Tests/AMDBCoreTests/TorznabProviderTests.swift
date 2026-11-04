import Foundation
import Testing
@testable import AMDBCore

@Suite struct TorznabProviderTests {
    static let feed = #"""
    <?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0" xmlns:torznab="http://torznab.com/schemas/2015/feed">
    <channel><title>Prowlarr</title>
    <item><title>Severance.S02E04.1080p.WEB.H264-NTb</title><size>2100000000</size>
      <link>https://prowlarr.example/1/download?apikey=x&amp;link=abc</link>
      <torznab:attr name="seeders" value="77"/><torznab:attr name="infohash" value="CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC"/></item>
    <item><title>Severance.S02E04.720p.WEB</title><size>900000000</size>
      <torznab:attr name="seeders" value="12"/><torznab:attr name="magneturl" value="magnet:?xt=urn:btih:dddddddddddddddddddddddddddddddddddddddd&amp;dn=x"/></item>
    <item><title>Severance.S02E05.1080p.WEB</title><torznab:attr name="infohash" value="eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"/></item>
    <item><title>Severance.S02E04.Only.A.Torrent.File</title><link>https://prowlarr.example/1/download?x=1</link></item>
    </channel></rss>
    """#

    static func recipe() throws -> SourceRecipe {
        let json = #"{"version":1,"sources":[{"id":"mine","name":"My Prowlarr","tag":"Prowlarr","type":"torznab","torznab":{"url":"https://prowlarr.example/1/api","apiKey":"k123"}}]}"#
        return try #require(try SourcesFile.decode(Data(json.utf8)).sources.first)
    }

    @Test func episodeSearch() async throws {
        let stub = StubTransport(json: Self.feed)
        let releases = try await TorznabProvider(recipe: Self.recipe(), transport: stub)
            .releases(for: .episode(imdbID: "tt11280740", title: "Severance", season: 2, episode: 4))
        #expect(releases.map(\.infoHash) == [String(repeating: "c", count: 40), String(repeating: "d", count: 40)])
        #expect(releases[0].seeders == 77)
        #expect(releases[0].sizeBytes == 2_100_000_000)
        #expect(releases[0].link.hasPrefix("magnet:?xt=urn:btih:cccc"))
        #expect(releases[1].link.hasPrefix("magnet:?xt=urn:btih:dddd"))
        #expect(releases[0].sources == [SourceTag(.direct, "Prowlarr")])
        let request = try #require(stub.requests.first)
        #expect(request.url?.path == "/1/api")
        #expect(request.queryItems == ["apikey": "k123", "t": "tvsearch", "imdbid": "11280740", "season": "2", "ep": "4", "cat": "5000"])
    }

    @Test func movieAndTextRequests() async throws {
        let stub = StubTransport(json: Self.feed)
        let provider = TorznabProvider(recipe: try Self.recipe(), transport: stub)
        _ = try await provider.releases(for: .movie(imdbID: "tt15239678", title: "Dune", year: 2024))
        _ = try await provider.releases(for: .movie(imdbID: nil, title: "Dune: Part Two", year: 2024))
        _ = try await provider.releases(for: .text("dune 2024"))
        #expect(stub.requests[0].queryItems == ["apikey": "k123", "t": "movie", "imdbid": "15239678", "cat": "2000"])
        #expect(stub.requests[1].queryItems == ["apikey": "k123", "t": "movie", "q": "Dune Part Two", "year": "2024", "cat": "2000"])
        #expect(stub.requests[2].queryItems == ["apikey": "k123", "t": "search", "q": "dune 2024"])
    }

    @Test func serverErrorSaysWhy() async throws {
        let stub = StubTransport(json: #"<?xml version="1.0"?><error code="100" description="Invalid API Key"/>"#)
        await #expect(throws: AppError.transport("My Prowlarr: Invalid API Key")) {
            try await TorznabProvider(recipe: Self.recipe(), transport: stub).releases(for: .text("x"))
        }
    }

    @Test func plainHTTPServerIsRefused() throws {
        let json = #"{"version":1,"sources":[{"id":"mine","name":"P","type":"torznab","torznab":{"url":"http://100.64.0.1:9696/1/api"}}]}"#
        let file = try SourcesFile.decode(Data(json.utf8))
        #expect(file.sources.isEmpty)
        #expect(file.problems.first?.message.contains("https://") == true)
    }
}
