import Foundation
import Testing
@testable import AMDBCore

/// The recipes in sources/search-sources.json against the built-in providers they replace: the same answers have to
/// give the same releases, from the same requests.
@Suite struct RecipeParityTests {
    struct Case: CustomTestStringConvertible, Sendable {
        let id: String
        let json: String
        let query: MediaQuery
        var testDescription: String { "\(id) \(query.searchText)" }
    }

    static func builtIn(_ id: String, _ transport: any HTTPTransport) -> any SourceProvider {
        switch id {
        case "yts": YTSProvider(transport: transport)
        case "eztv": EZTVProvider(transport: transport)
        case "apibay": ApibayProvider(transport: transport)
        case "knaben": KnabenProvider(transport: transport)
        default: TorrentsCSVProvider(transport: transport)
        }
    }

    static let dune = MediaQuery.movie(imdbID: "tt15239678", title: "Dune Part Two", year: 2024)
    static let furiosa = MediaQuery.movie(imdbID: "tt12037194", title: "Furiosa", year: 2024)
    static let furiosaByTitle = MediaQuery.movie(imdbID: nil, title: "Furiosa: A Mad Max Saga", year: 2025)
    static let severanceE4 = MediaQuery.episode(imdbID: "tt11280740", title: "Severance", season: 2, episode: 4)
    static let severanceS2 = MediaQuery.season(imdbID: "tt11280740", title: "Severance", season: 2)
    static let interstellar = MediaQuery.movie(imdbID: "tt0816692", title: "Interstellar", year: 2014)

    static let cases: [Case] = [
        Case(id: "apibay", json: ApibayProviderTests.json, query: dune),
        Case(id: "apibay", json: ApibayProviderTests.json, query: .text("dune")),
        Case(id: "apibay", json: #"[{"id":"0","name":"No results returned","info_hash":"0000000000000000000000000000000000000000","leechers":"0","seeders":"0","num_files":"0","size":"0","imdb":""}]"#, query: .text("zzz")),
        Case(id: "apibay", json: #"[{"id":"5","name":"Dune.Part.Two.2024.Crack","info_hash":"CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC","seeders":"9","size":"10","category":"301"}]"#, query: dune),
        Case(id: "yts", json: YTSProviderTests.json, query: furiosa),
        Case(id: "yts", json: YTSProviderTests.json, query: furiosaByTitle),
        Case(id: "yts", json: YTSProviderTests.json, query: .movie(imdbID: nil, title: "Furiosa", year: 2024)),
        Case(id: "yts", json: YTSProviderTests.json, query: .text("furiosa")),
        Case(id: "yts", json: #"{"status":"ok","data":{"movie_count":0}}"#, query: furiosa),
        Case(id: "eztv", json: EZTVProviderTests.json, query: severanceE4),
        Case(id: "eztv", json: EZTVProviderTests.json, query: severanceS2),
        Case(id: "eztv", json: EZTVProviderTests.json, query: .movie(imdbID: "tt1", title: "x", year: nil)),
        Case(id: "eztv", json: EZTVProviderTests.json, query: .episode(imdbID: nil, title: "Severance", season: 2, episode: 4)),
        Case(id: "knaben", json: KnabenProviderTests.json, query: severanceE4),
        Case(id: "knaben", json: KnabenProviderTests.json, query: .text("severance")),
        Case(id: "torrentscsv", json: TorrentsCSVProviderTests.json, query: interstellar),
        Case(id: "torrentscsv", json: #"{"torrents":[],"next":null}"#, query: .text("nothing")),
    ]

    @Test(arguments: cases) func sameReleasesAndRequests(_ c: Case) async throws {
        let old = StubTransport(json: c.json), new = StubTransport(json: c.json)
        let expected = try await Self.builtIn(c.id, old).releases(for: c.query)
        let found = try await Recipes.provider(c.id, transport: new).releases(for: c.query)
        #expect(found == expected)
        Self.expectSameRequests(old.requests, new.requests)
    }

    /// EZTV reads up to 3 pages of 100 and stops at a short page.
    @Test func eztvPages() async throws {
        func site(pages: Int) -> StubTransport {
            StubTransport { request in
                let page = Int(request.queryItems["page"] ?? "1")!
                let count = page < pages ? 100 : 7
                let torrents = (0..<count).map { i in
                    let hash = String(format: "%040x", page * 1000 + i)
                    return #"{"hash":"\#(hash)","title":"Severance S02E04 \#(page)-\#(i) 1080p","season":"2","episode":"4","seeds":\#(i),"size_bytes":"\#(i)"}"#
                }
                return (200, Data(#"{"torrents":[\#(torrents.joined(separator: ","))]}"#.utf8))
            }
        }
        for pages in [1, 2, 5] {
            let old = site(pages: pages), new = site(pages: pages)
            let expected = try await EZTVProvider(transport: old).releases(for: Self.severanceE4)
            let found = try await Recipes.provider("eztv", transport: new).releases(for: Self.severanceE4)
            #expect(found == expected)
            #expect(new.requests.count == min(pages, 3))
            Self.expectSameRequests(old.requests, new.requests)
        }
    }

    @Test func errorsAreTheSame() async throws {
        for id in ["apibay", "yts", "knaben", "torrentscsv"] {
            let query = id == "yts" ? Self.furiosa : Self.dune
            await #expect(throws: AppError.http(service: id, status: 503)) {
                try await Recipes.provider(id, transport: StubTransport(status: 503, json: "")).releases(for: query)
            }
        }
    }

    static func expectSameRequests(_ old: [URLRequest], _ new: [URLRequest]) {
        #expect(old.count == new.count)
        for (a, b) in zip(old, new) {
            #expect(a.httpMethod == b.httpMethod)
            #expect(a.url?.host == b.url?.host)
            #expect(a.url?.path == b.url?.path)
            #expect(a.queryItems == b.queryItems)
            #expect(a.value(forHTTPHeaderField: "Content-Type") == b.value(forHTTPHeaderField: "Content-Type"))
            let bodyA = a.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
            let bodyB = b.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? NSDictionary }
            #expect(bodyA == bodyB)
        }
    }
}
