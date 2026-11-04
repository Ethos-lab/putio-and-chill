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

/// TorrentGalaxy's web pages, through the old provider and the recipe.
@Suite struct TorrentGalaxyRecipeParityTests {
    typealias Site = TorrentGalaxyProviderTests

    static let dune = MediaQuery.movie(imdbID: "tt15239678", title: "Dune: Part Two", year: 2024)

    func compare(_ query: MediaQuery, search: String, failing: Set<String> = [], detailLimit: Int = 8) async throws {
        let old = try Site.site(search: search, failing: failing), new = try Site.site(search: search, failing: failing)
        let expected = try await TorrentGalaxyProvider(transport: old, detailLimit: detailLimit).releases(for: query)
        let found = try await Recipes.provider("torrentgalaxy", transport: new) { $0.detail?.limit = detailLimit }.releases(for: query)
        #expect(found == expected)
        #expect(found.count == expected.count)
        #expect(old.requests.first?.url == new.requests.first?.url)
        #expect(old.requests.first?.allHTTPHeaderFields == new.requests.first?.allHTTPHeaderFields)
        #expect(Set(Site.detailRequests(old)) == Set(Site.detailRequests(new)))
    }

    @Test func movieSearch() async throws {
        try await compare(Self.dune, search: Site.fixture("torrentgalaxy-search-movie"))
    }

    @Test func onlyTheBestSeededDetailPages() async throws {
        try await compare(Self.dune, search: Site.fixture("torrentgalaxy-search-movie"), detailLimit: 1)
    }

    @Test func failedDetailPage() async throws {
        try await compare(Self.dune, search: Site.fixture("torrentgalaxy-search-movie"), failing: ["89bee9"])
    }

    @Test func emptyPage() async throws {
        try await compare(.text("zzqxjvwnotarealtitle 1987"), search: Site.fixture("torrentgalaxy-search-empty"))
    }

    @Test func episodeAndSeason() async throws {
        let tv = try Site.fixture("torrentgalaxy-search-tv")
        try await compare(.episode(imdbID: "tt3581920", title: "The Last of Us", season: 2, episode: 2), search: tv)
        try await compare(.season(imdbID: "tt3581920", title: "The Last of Us", season: 2), search: tv)
        try await compare(.text("The Last of Us"), search: tv)
    }

    /// The detail page's file table comes along with the release, for the fake check.
    @Test func detailFilesComeAlong() async throws {
        let table = #"""
        <table><tbody><tr><td class="table_col1">Dune.Part.Two.2024.1080p.mp4</td><td class="table_col2">3.1 GB</td></tr>
        <tr><td class="table_col1">www.YTS.MX.jpg</td><td class="table_col2">52.0 KB</td></tr></tbody></table>
        <td class="table_col1">${tracker.tracker}</td><td class="table_col2"><span>${tracker.seeders}</span></td>
        """#
        let search = try Site.fixture("torrentgalaxy-search-movie"), detail = try Site.fixture("torrentgalaxy-detail") + table
        func site() -> StubTransport {
            StubTransport { request in
                let parts = request.url!.path.split(separator: "/").map(String.init)
                guard parts.first == "post-detail" else { return (200, Data(search.utf8)) }
                return (200, Data(detail.replacingOccurrences(of: Site.detailHash, with: Site.hash(forPost: parts[1]).uppercased()).utf8))
            }
        }
        let expected = try await TorrentGalaxyProvider(transport: site()).releases(for: Self.dune)
        let found = try await Recipes.provider("torrentgalaxy", transport: site()).releases(for: Self.dune)
        #expect(found == expected)
        #expect(found.first?.files?.map(\.name) == ["Dune.Part.Two.2024.1080p.mp4", "www.YTS.MX.jpg"])
        #expect(found.first?.files?.map(\.sizeBytes) == [Int64(3.1 * 1_073_741_824), 53_248])
    }

    @Test func searchPageError() async {
        await #expect(throws: AppError.http(service: "torrentgalaxy", status: 503)) {
            try await Recipes.provider("torrentgalaxy", transport: StubTransport(status: 503, json: "")).releases(for: Self.dune)
        }
    }
}
