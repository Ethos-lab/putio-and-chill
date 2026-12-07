import Foundation
import Testing
@testable import AMDBCore

/// TheIntroDB's community intro times: read only, no key, one episode per request.
@Suite struct TheIntroDBClientTests {
    private func client(_ transport: StubTransport) -> TheIntroDBClient {
        TheIntroDBClient(transport: transport, rateLimitBackoff: .zero)
    }

    @Test func asksForTheEpisodeInTMDBNumbering() async throws {
        let stub = StubTransport(json: #"{"intro":[{"start_ms":12000,"end_ms":72500}],"recap":[],"credits":[]}"#)
        let range = try await client(stub).introRange(showTMDBID: 1399, season: 2, episode: 3, durationMs: 3_300_000)
        #expect(range == 12...72.5)
        let request = try #require(stub.requests.first)
        #expect(request.url!.host() == "api.theintrodb.org")
        #expect(request.url!.path == "/v4/media")
        #expect(request.queryItems == ["tmdb_id": "1399", "season": "2", "episode": "3", "duration_ms": "3300000"])
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func durationIsLeftOutWhenUnknown() async throws {
        let stub = StubTransport(json: #"{"intro":[{"start_ms":0,"end_ms":60000}]}"#)
        _ = try await client(stub).introRange(showTMDBID: 1, season: 1, episode: 1, durationMs: nil)
        #expect(stub.requests.first?.queryItems["duration_ms"] == nil)
    }

    @Test func aMissingStartIsTheBeginning() async throws {
        let stub = StubTransport(json: #"{"intro":[{"start_ms":null,"end_ms":45000}]}"#)
        #expect(try await client(stub).introRange(showTMDBID: 1, season: 1, episode: 1, durationMs: nil) == 0...45)
    }

    @Test func millisecondsWithAFraction() async throws {
        let stub = StubTransport(json: #"{"intro":[{"start_ms":12345.0,"end_ms":72500.5}]}"#)
        #expect(try await client(stub).introRange(showTMDBID: 1, season: 1, episode: 1, durationMs: nil) == 12.345...72.5005)
    }

    @Test func theFirstEntryWithAnEndIsTaken() async throws {
        let stub = StubTransport(json: #"""
        {"intro":[{"start_ms":5000,"end_ms":null},{"start_ms":8000,"end_ms":68000},{"start_ms":9000,"end_ms":70000}]}
        """#)
        #expect(try await client(stub).introRange(showTMDBID: 1, season: 1, episode: 1, durationMs: nil) == 8...68)
    }

    @Test func noIntroIsNil() async throws {
        #expect(try await client(StubTransport(json: #"{"intro":[]}"#))
            .introRange(showTMDBID: 1, season: 1, episode: 1, durationMs: nil) == nil)
        #expect(try await client(StubTransport(json: #"{"recap":[{"start_ms":0,"end_ms":30000}]}"#))
            .introRange(showTMDBID: 1, season: 1, episode: 1, durationMs: nil) == nil)
        #expect(try await client(StubTransport(json: #"{"intro":[{"start_ms":50000,"end_ms":40000}]}"#))
            .introRange(showTMDBID: 1, season: 1, episode: 1, durationMs: nil) == nil, "an end before its start")
    }

    @Test(arguments: ["no_submissions", "episode_not_found", "media_not_found"])
    func notFoundIsNil(code: String) async throws {
        let stub = StubTransport(status: 404, json: #"{"error":"Not found","code":"\#(code)"}"#)
        #expect(try await client(stub).introRange(showTMDBID: 1, season: 1, episode: 1, durationMs: nil) == nil)
    }

    @Test func rateLimitedThrows() async {
        let stub = StubTransport(status: 429, json: #"{"error":"Too many requests"}"#)
        await #expect(throws: AppError.self) {
            try await client(stub).introRange(showTMDBID: 1, season: 1, episode: 1, durationMs: nil)
        }
    }

    @Test func serverErrorThrows() async {
        await #expect(throws: AppError.self) {
            try await client(StubTransport(status: 500, json: "{}")).introRange(showTMDBID: 1, season: 1, episode: 1, durationMs: nil)
        }
    }
}
