import Foundation
import Testing
@testable import AMDBCore

/// The recipe engine with the repo's sources file (the per-site behaviour is in each site's own tests). Before the
/// built-in providers were removed, every recipe was checked to give the same releases from the same requests.
@Suite struct RecipeProviderTests {
    static let severanceE4 = MediaQuery.episode(imdbID: "tt11280740", title: "Severance", season: 2, episode: 4)

    /// EZTV reads up to 3 pages of 100 and stops at a short page.
    @Test func pagesStopAtAShortPageOrTheLimit() async throws {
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
        for (pages, expected) in [(1, 7), (2, 107), (5, 300)] {
            let stub = site(pages: pages)
            let releases = try await Recipes.provider("eztv", transport: stub).releases(for: Self.severanceE4)
            #expect(releases.count == expected)
            #expect(stub.requests.map { $0.queryItems["page"] } == (1...min(pages, 3)).map(String.init))
        }
    }

    @Test func httpErrorsNameTheSource() async throws {
        for id in ["apibay", "yts", "knaben", "torrentscsv", "torrentgalaxy", "limetorrents"] {
            let query = MediaQuery.movie(imdbID: "tt15239678", title: "Dune Part Two", year: 2024)
            await #expect(throws: AppError.http(service: id, status: 503)) {
                try await Recipes.provider(id, transport: StubTransport(status: 503, json: "")).releases(for: query)
            }
        }
    }

    @Test func answersOver5MBAreNotRead() async throws {
        let big = "[" + String(repeating: " ", count: RecipeProvider.maxAnswerBytes) + "]"
        await #expect(throws: AppError.tooLarge(service: "apibay")) {
            try await Recipes.provider("apibay", transport: StubTransport(json: big)).releases(for: .text("x"))
        }
    }

    @Test func notJSONIsADecodingError() async throws {
        await #expect {
            try await Recipes.provider("apibay", transport: StubTransport(json: "<html>blocked</html>")).releases(for: .text("x"))
        } throws: { error in
            if case .decoding(service: "apibay", _) = error as? AppError { return true }
            return false
        }
    }

    /// TorrentGalaxy's detail pages give each release its file list, for the fake check.
    @Test func detailFilesComeAlong() async throws {
        let table = #"""
        <table><tbody><tr><td class="table_col1">Dune.Part.Two.2024.1080p.mp4</td><td class="table_col2">3.1 GB</td></tr>
        <tr><td class="table_col1">www.YTS.MX.jpg</td><td class="table_col2">52.0 KB</td></tr>
        <tr><td class="table_col1">notes.txt</td><td class="table_col2">584 bytes</td></tr></tbody></table>
        <td class="table_col1">${tracker.tracker}</td><td class="table_col2"><span>${tracker.seeders}</span></td>
        """#
        let site = TorrentGalaxyProviderTests.self
        let search = try site.fixture("torrentgalaxy-search-movie"), detail = try site.fixture("torrentgalaxy-detail") + table
        let stub = StubTransport { request in
            let parts = request.url!.path.split(separator: "/").map(String.init)
            guard parts.first == "post-detail" else { return (200, Data(search.utf8)) }
            return (200, Data(detail.replacingOccurrences(of: site.detailHash, with: site.hash(forPost: parts[1]).uppercased()).utf8))
        }
        let found = try await Recipes.provider("torrentgalaxy", transport: stub)
            .releases(for: .movie(imdbID: "tt15239678", title: "Dune: Part Two", year: 2024))
        #expect(found.first?.files?.map(\.name) == ["Dune.Part.Two.2024.1080p.mp4", "www.YTS.MX.jpg", "notes.txt"])
        #expect(found.first?.files?.map(\.sizeBytes) == [Int64(3.1 * 1_073_741_824), 53_248, 584])
    }

    /// A source only answers the searches its recipe lists, and one that needs an IMDb id isn't asked without one.
    @Test func kindsAndIMDbAreRespected() async throws {
        let stub = StubTransport(json: #"{"torrents":[]}"#)
        let eztv = try Recipes.provider("eztv", transport: stub)
        #expect(try await eztv.releases(for: .movie(imdbID: "tt1", title: "x", year: nil)).isEmpty)
        #expect(try await eztv.releases(for: .episode(imdbID: nil, title: "x", season: 1, episode: 1)).isEmpty)
        #expect(stub.requests.isEmpty)
    }

    @Test func theRepoFileHasItsSevenSources() throws {
        let file = try Recipes.file()
        #expect(file.problems.isEmpty)
        #expect(file.sources.map(\.id) == ["yts", "eztv", "apibay", "knaben", "torrentscsv", "torrentgalaxy", "limetorrents"])
    }
}
