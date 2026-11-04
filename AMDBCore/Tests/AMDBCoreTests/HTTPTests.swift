import Foundation
import Testing
@testable import AMDBCore

@Suite struct HTTPTests {
    struct Payload: Decodable, Equatable { let value: Int }

    @Test func aRedirectToAnotherOriginDropsTheAuthorization() {
        func redirected(to target: String, from source: String = "https://nas.example.com/dav/a.srt") -> URLRequest {
            var request = URLRequest(url: URL(string: target)!)
            request.setValue("Basic abc", forHTTPHeaderField: "Authorization")
            request.setValue("bytes=0-9", forHTTPHeaderField: "Range")
            return RedirectPolicy.request(request, redirectedFrom: URL(string: source))
        }
        // Another host, scheme or port: gone (other headers stay).
        for other in ["https://cdn.example.net/a.srt", "http://nas.example.com/dav/a.srt", "https://nas.example.com:8443/a.srt"] {
            let request = redirected(to: other)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil, "\(other)")
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=0-9")
        }
        // The same origin (host in any case, default port written or not): kept.
        for same in ["https://nas.example.com/other/path", "https://NAS.example.com:443/x"] {
            #expect(redirected(to: same).value(forHTTPHeaderField: "Authorization") == "Basic abc", "\(same)")
        }
        #expect(redirected(to: "https://nas.example.com/x", from: "").value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func theTransportsRedirectGuardAppliesThePolicy() async {
        let guardian = CredentialRedirectGuard()
        let session = URLSession(configuration: .ephemeral)
        let task = session.dataTask(with: URL(string: "https://nas.example.com/a")!)
        let response = HTTPURLResponse(url: URL(string: "https://nas.example.com/a")!, statusCode: 302, httpVersion: nil, headerFields: nil)!
        var next = URLRequest(url: URL(string: "https://evil.example.org/a")!)
        next.setValue("Basic abc", forHTTPHeaderField: "Authorization")
        let followed: URLRequest? = await withCheckedContinuation { continuation in
            guardian.urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: next) { continuation.resume(returning: $0) }
        }
        #expect(followed?.url?.host() == "evil.example.org")
        #expect(followed?.value(forHTTPHeaderField: "Authorization") == nil)
    }

    /// What `RedirectPolicy`'s comment says about URLSession: it drops `Authorization` on every redirect (the same
    /// origin too) before the delegate runs. Real requests to a loopback server.
    @Test func urlSessionDropsAuthorizationOnARedirect() async throws {
        let other = try LoopbackServer { _ in (200, [:]) }
        let otherPort = try await other.start()
        defer { other.stop() }
        let server = try LoopbackServer { path in
            switch path {
            case "/same": (302, ["Location": "/landed"])
            case "/away": (302, ["Location": "http://127.0.0.1:\(otherPort)/landed"])
            default: (200, [:])
            }
        }
        let port = try await server.start()
        defer { server.stop() }
        let transport = URLSessionTransport(session: URLSession(configuration: .ephemeral))
        for path in ["/same", "/away"] {
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
            request.setValue("Basic abc", forHTTPHeaderField: "Authorization")
            let (_, response) = try await transport.send(request)
            #expect(response.statusCode == 200)
        }
        func signed(_ heads: [String]) -> [Bool] { heads.map { $0.lowercased().contains("authorization: basic abc") } }
        // The first request of each carries it; neither redirected one does.
        #expect(server.requests.map { $0.split(separator: " ")[1] } == ["/same", "/landed", "/away"])
        #expect(signed(server.requests) == [true, false, true])
        #expect(other.requests.count == 1)
        #expect(signed(other.requests) == [false])
    }

    @Test func decodesSuccess() async throws {
        let http = HTTPRequester(service: "x", transport: StubTransport(json: #"{"value": 3}"#))
        let result = try await http.decode(Payload.self, .get(URL(string: "https://e.test/a")!))
        #expect(result == Payload(value: 3))
    }

    @Test func maps401ToUnauthorized() async {
        let http = HTTPRequester(service: "putio", transport: StubTransport(status: 401, json: "{}"))
        await #expect(throws: AppError.unauthorized(service: "putio")) {
            _ = try await http.data(.get(URL(string: "https://e.test/a")!))
        }
    }

    @Test func mapsOtherStatusToHTTPError() async {
        let http = HTTPRequester(service: "yts", transport: StubTransport(status: 503, json: "{}"))
        await #expect(throws: AppError.http(service: "yts", status: 503)) {
            _ = try await http.data(.get(URL(string: "https://e.test/a")!))
        }
    }

    @Test func mapsBadJSONToDecodingError() async {
        let http = HTTPRequester(service: "tmdb", transport: StubTransport(json: "[]"))
        do {
            _ = try await http.decode(Payload.self, .get(URL(string: "https://e.test/a")!))
            Issue.record("expected throw")
        } catch let AppError.decoding(service, _) {
            #expect(service == "tmdb")
        } catch {
            Issue.record("wrong error \(error)")
        }
    }

    @Test func formBodyIsPercentEncoded() {
        let req = URLRequest.postForm(URL(string: "https://e.test/f")!, fields: [("url", "magnet:?xt=urn:btih:ab&dn=A B")])
        #expect(req.httpMethod == "POST")
        #expect(req.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(req.bodyString == "url=magnet%3A%3Fxt%3Durn%3Abtih%3Aab%26dn%3DA%20B")
    }

    @Test func lossyInt64AcceptsStringsAndNumbers() throws {
        struct Row: Decodable { let a: LossyInt64; let b: LossyInt64; let c: LossyInt64 }
        let row = try JSONDecoder().decode(Row.self, from: Data(#"{"a": "42", "b": 7, "c": "x"}"#.utf8))
        #expect(row.a.value == 42)
        #expect(row.b.value == 7)
        #expect(row.c.value == nil)
    }

    @Test func mediaQuerySearchText() {
        #expect(MediaQuery.movie(imdbID: "tt1", title: "Dune", year: 2021).searchText == "Dune 2021")
        #expect(MediaQuery.episode(imdbID: "tt2", title: "Severance", season: 2, episode: 4).searchText == "Severance S02E04")
        #expect(MediaQuery.season(imdbID: "tt2", title: "Severance", season: 1).searchText == "Severance S01")
        #expect(MediaQuery.text("free text").imdbID == nil)
    }
}

@Suite struct AppErrorMessageTests {
    @Test func readsLikeASentence() {
        #expect(AppError.http(service: "putio", status: 400).message == "put.io answered with error 400.")
        #expect(AppError.timeout(service: "knaben").message == "knaben took too long to answer.")
        #expect(AppError.unauthorized(service: "putio").message == "put.io needs you to sign in again.")
        #expect(AppError.transport("The Internet connection appears to be offline.").message
            == "The Internet connection appears to be offline.")
    }
}
