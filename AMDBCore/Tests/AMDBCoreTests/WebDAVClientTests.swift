import Foundation
import Testing
@testable import AMDBCore

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "xml", subdirectory: "Fixtures/WebDAV"))
    return try Data(contentsOf: url)
}

private let base = URL(string: "http://nas.local:8097")!

private func client(_ stub: StubTransport, base: URL = base, credentials: WebDAVCredentials? = nil) -> WebDAVClient {
    WebDAVClient(baseURL: base, credentials: credentials, transport: stub)
}

/// Answers PROPFINDs from the captured fixtures, by the request's percent-encoded path.
private func respond(_ pairs: [String: String]) throws -> StubTransport {
    let bodies = try pairs.mapValues { try fixture($0) }
    return StubTransport { request in
        guard let body = bodies[request.url!.path(percentEncoded: true)] else { return (404, Data()) }
        return (207, body)
    }
}

private func gmt(_ text: String) -> Date {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "GMT")
    formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
    return formatter.date(from: text)!
}

@Suite struct WebDAVClientTests {
    @Test func listsAFolderWithoutItself() async throws {
        let stub = try respond(["/movies/": "movies"])
        let entries = try await client(stub).list(path: "/movies/")
        #expect(entries.map(\.path) == ["/movies/Big Buck Bunny (2008)/", "/movies/Elephants Dream (2006)/", "/movies/Sintel (2010)/"])
        #expect(entries.allSatisfy { $0.isFolder })
        #expect(entries.map(\.name) == ["Big Buck Bunny (2008)", "Elephants Dream (2006)", "Sintel (2010)"])
        // Folders have no size or type.
        #expect(entries.allSatisfy { $0.size == nil && $0.contentType == nil })
        #expect(entries.first?.modified == gmt("2026-10-29 21:13:18"))
    }

    @Test func listsFilesWithSizeDateAndType() async throws {
        let stub = try respond(["/movies/Sintel%20%282010%29/": "movies-sintel"])
        let entries = try await client(stub).list(path: "/movies/Sintel (2010)/")
        let file = try #require(entries.first)
        #expect(entries.count == 1)
        #expect(file.path == "/movies/Sintel (2010)/Sintel (2010).mkv")
        #expect(file.name == "Sintel (2010).mkv")
        #expect(!file.isFolder)
        #expect(file.size == 14_625_077)
        #expect(file.contentType == "video/x-matroska")
        #expect(file.modified == gmt("2026-10-29 21:13:07"))
    }

    @Test func listsEpisodesAndTheRoot() async throws {
        let stub = try respond(["/shows/Flash%20Gordon%20%281954%29/Season%2001/": "shows-flashgordon-season01", "/": "root"])
        let episodes = try await client(stub).list(path: "/shows/Flash Gordon (1954)/Season 01")
        #expect(episodes.map(\.name) == ["Flash Gordon S01E01.mp4", "Flash Gordon S01E02.mp4", "Flash Gordon S01E03.mp4"])
        #expect(episodes.map(\.size) == [6_331_968, 6_649_218, 6_566_909])
        let root = try await client(stub).list(path: "/")
        #expect(root.map(\.path) == ["/movies/", "/shows/"])
    }

    @Test func sendsAPropfindForTheFourPropertiesAtDepthOne() async throws {
        let stub = try respond(["/movies/": "movies"])
        _ = try await client(stub).list(path: "/movies")
        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "PROPFIND")
        #expect(request.value(forHTTPHeaderField: "Depth") == "1")
        #expect(request.value(forHTTPHeaderField: "Content-Type")?.hasPrefix("application/xml") == true)
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        let body = request.bodyString
        #expect(body.contains("propfind"))
        for property in ["resourcetype", "getcontentlength", "getlastmodified", "getcontenttype"] {
            #expect(body.contains("<D:\(property)/>"))
        }
        // A folder is always asked for with its trailing slash (some servers redirect otherwise, dropping the auth).
        #expect(request.url!.path(percentEncoded: true) == "/movies/")
    }

    @Test func basicAuthGoesInTheHeader() async throws {
        let stub = try respond(["/": "root"])
        _ = try await client(stub, credentials: WebDAVCredentials(username: "amir", password: "pä:ss")).list(path: "/")
        let header = try #require(stub.requests.first?.value(forHTTPHeaderField: "Authorization"))
        #expect(header == "Basic " + Data("amir:pä:ss".utf8).base64EncodedString())
        // Never in the URL.
        #expect(stub.requests.first?.url?.user == nil)
    }

    @Test func unauthorizedIsReported() async throws {
        let stub = StubTransport { _ in (401, Data("401 Unauthorized".utf8)) }
        await #expect(throws: AppError.unauthorized(service: "webdav")) { try await client(stub).list(path: "/") }
        let missing = StubTransport { _ in (404, Data()) }
        await #expect(throws: AppError.http(service: "webdav", status: 404)) { try await client(missing).list(path: "/x/") }
    }

    /// Only Basic is sent: a server that asks only for Digest says so; one that offers Basic too is a wrong password.
    @Test func aDigestOnlyServerIsToldApart() async throws {
        let digest = StubTransport(withHeaders: { _ in (401, Data(), ["WWW-Authenticate": #"Digest realm="files", nonce="abc", qop="auth""#]) })
        await #expect(throws: WebDAVError.digestOnly) { try await client(digest).list(path: "/") }
        #expect(WebDAVError.digestOnly.localizedDescription == "This server asks for Digest sign-in, which isn't supported.")
        let both = StubTransport(withHeaders: { _ in (401, Data(), ["WWW-Authenticate": #"Digest realm="files", nonce="abc", Basic realm="files""#]) })
        await #expect(throws: AppError.unauthorized(service: "webdav")) { try await client(both).list(path: "/") }
    }

    /// An http:// address that redirects to https:// ends with a 401 there (the sign-in isn't sent on a redirect).
    @Test func aRedirectToHTTPSIsToldApart() async throws {
        let moved = RedirectedTransport(to: URL(string: "https://nas.local/")!, status: 401)
        let signedIn = WebDAVClient(baseURL: base, credentials: WebDAVCredentials(username: "u", password: "p"), transport: moved)
        await #expect(throws: WebDAVError.movedToHTTPS) { try await signedIn.list(path: "/") }
        #expect(WebDAVError.movedToHTTPS.localizedDescription == "The server moved to https:// — use that address.")
        // A 401 where it was asked is a wrong password.
        let same = RedirectedTransport(to: URL(string: "http://nas.local:8097/")!, status: 401)
        await #expect(throws: AppError.unauthorized(service: "webdav")) {
            try await WebDAVClient(baseURL: base, credentials: nil, transport: same).list(path: "/")
        }
    }

    @Test func aPageThatIsntWebDAVIsADecodingError() async throws {
        let stub = StubTransport { _ in (200, Data("<html><body>hello".utf8)) }
        await #expect(throws: AppError.self) { try await client(stub).list(path: "/") }
        do { _ = try await client(stub).list(path: "/") } catch let AppError.decoding(service, _) {
            #expect(service == "webdav")
        }
    }

    @Test func aServerUnderAPathHasPathsRelativeToIt() async throws {
        let base = URL(string: "https://cloud.example.com/remote.php/dav/files/amir")!
        let xml = """
        <?xml version="1.0"?>
        <d:multistatus xmlns:d="DAV:" xmlns:oc="http://owncloud.org/ns">
          <d:response><d:href>/remote.php/dav/files/amir/Movies/</d:href>
            <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
            <d:propstat><d:prop><d:getcontentlength/><d:getcontenttype/></d:prop><d:status>HTTP/1.1 404 Not Found</d:status></d:propstat>
          </d:response>
          <d:response><d:href>/remote.php/dav/files/amir/Movies/Dune%20Part%20Two%20%282024%29.mkv</d:href>
            <d:propstat><d:prop><d:resourcetype/><d:getcontentlength>42</d:getcontentlength>
              <d:getlastmodified>Tue, 05 Mar 2024 10:00:00 GMT</d:getlastmodified><d:getcontenttype>video/x-matroska</d:getcontenttype></d:prop>
              <d:status>HTTP/1.1 200 OK</d:status></d:propstat>
          </d:response>
          <d:response><d:href>/remote.php/dav/files/amir/Movies/Sub%20Folder/</d:href>
            <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
            <d:propstat><d:prop><d:getcontentlength/></d:prop><d:status>HTTP/1.1 404 Not Found</d:status></d:propstat>
          </d:response>
        </d:multistatus>
        """
        let stub = StubTransport { _ in (207, Data(xml.utf8)) }
        let entries = try await client(stub, base: base).list(path: "/Movies/")
        #expect(stub.requests.first?.url?.absoluteString == "https://cloud.example.com/remote.php/dav/files/amir/Movies/")
        #expect(entries.map(\.path) == ["/Movies/Dune Part Two (2024).mkv", "/Movies/Sub Folder/"])
        #expect(entries.first?.size == 42)
        #expect(entries.first?.modified == gmt("2024-03-05 10:00:00"))
        // A property the server says it doesn't have (404 propstat) is nil, not "".
        #expect(entries.last?.isFolder == true)
        #expect(entries.last?.size == nil)
    }

    @Test func defaultNamespaceFullURLHrefsAndOddEncodings() async throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <multistatus xmlns="DAV:">
          <response><href>http://nas.local:8097/Films/</href>
            <propstat><prop><resourcetype><collection/></resourcetype></prop><status>HTTP/1.1 200 OK</status></propstat></response>
          <response><href>http://nas.local:8097/Films/Am%C3%A9lie%20(2001).mp4</href>
            <propstat><prop><resourcetype/><getcontentlength> 7 </getcontentlength><getcontenttype>video/mp4</getcontenttype></prop>
            <status>HTTP/1.1 200 OK</status></propstat></response>
          <response><href>/Films/Raw Space [x].avi</href>
            <propstat><prop><resourcetype/></prop><status>HTTP/1.1 200 OK</status></propstat></response>
          <response><href>/Films/Gone.mkv</href><status>HTTP/1.1 404 Not Found</status></response>
        </multistatus>
        """
        let stub = StubTransport { _ in (207, Data(xml.utf8)) }
        let entries = try await client(stub).list(path: "/Films/")
        #expect(entries.map(\.path) == ["/Films/Amélie (2001).mp4", "/Films/Raw Space [x].avi"])
        #expect(entries.first?.size == 7)
        #expect(entries.allSatisfy { !$0.isFolder })
    }

    @Test func lowercasePrefixAndPrefixRedeclaredOnNestedElements() throws {
        let xml = """
        <?xml version="1.0"?>
        <a:multistatus xmlns:a="DAV:"><a:response><a:href>/x/</a:href><a:propstat><a:prop>
        <a:resourcetype><b:collection xmlns:b="DAV:"/></a:resourcetype></a:prop><a:status>HTTP/1.1 200 OK</a:status></a:propstat></a:response>
        <a:response><a:href>/x/y/</a:href><a:propstat><a:prop><a:resourcetype><a:collection/></a:resourcetype>
        <a:lockdiscovery><a:activelock><a:lockroot><a:href>/elsewhere/</a:href></a:lockroot></a:activelock></a:lockdiscovery>
        </a:prop><a:status>HTTP/1.1 200 OK</a:status></a:propstat></a:response></a:multistatus>
        """
        let entries = try WebDAVClient.parse(Data(xml.utf8), requested: "/x/", basePath: "")
        // The lock's href inside a property isn't the response's.
        #expect(entries.map(\.path) == ["/x/y/"])
        #expect(entries.first?.isFolder == true)
    }

    @Test func undeclaredPrefixesStillParse() throws {
        let xml = """
        <D:multistatus><D:response><D:href>/a/b.mp4</D:href><D:propstat><D:prop><D:resourcetype/>
        <D:getcontentlength>5</D:getcontentlength></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response></D:multistatus>
        """
        let entries = try WebDAVClient.parse(Data(xml.utf8), requested: "/a/", basePath: "")
        #expect(entries.map(\.path) == ["/a/b.mp4"])
        #expect(entries.first?.size == 5)
    }

    @Test func fileURLsArePercentEncodedUnderTheBase() {
        let stub = StubTransport { _ in (404, Data()) }
        let plain = client(stub).fileURL(path: "/movies/Sintel (2010)/Sintel (2010).mkv")
        #expect(plain.absoluteString == "http://nas.local:8097/movies/Sintel%20%282010%29/Sintel%20%282010%29.mkv")
        let nested = client(stub, base: URL(string: "https://h.example.com/dav/")!).fileURL(path: "/a#b?c%.mkv")
        #expect(nested.absoluteString == "https://h.example.com/dav/a%23b%3Fc%25.mkv")
    }

    @Test func authorizationHeadersForAPlayerFetchingFilesItself() {
        let stub = StubTransport { _ in (404, Data()) }
        let signedIn = client(stub, credentials: WebDAVCredentials(username: "me@home", password: "p:w/d% ä"))
        #expect(signedIn.authorizationHeaders == ["Authorization": "Basic " + Data("me@home:p:w/d% ä".utf8).base64EncodedString()])
        #expect(client(stub).authorizationHeaders.isEmpty)
        // An empty username is no sign-in.
        #expect(client(stub, credentials: WebDAVCredentials(username: "", password: "x")).authorizationHeaders.isEmpty)
    }

    @Test func challengeReadsTheRealmFromAnUnauthenticatedRequest() async throws {
        let stub = StubTransport(withHeaders: { _ in (401, Data(), ["Www-Authenticate": #"Basic realm="""#]) })
        let signedIn = client(stub, credentials: WebDAVCredentials(username: "u", password: "p"))
        #expect(try await signedIn.challenges(path: "/a.mkv") == [WebDAVChallenge(scheme: "Basic", realm: "")])
        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "HEAD")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        // A server that doesn't ask: nothing.
        let open = StubTransport { _ in (200, Data()) }
        #expect(try await client(open).challenges(path: "/a.mkv").isEmpty)
    }

    @Test(arguments: [
        (#"Basic realm="""#, [WebDAVChallenge(scheme: "Basic", realm: "")]),
        (#"Basic realm="My NAS""#, [WebDAVChallenge(scheme: "Basic", realm: "My NAS")]),
        (#"basic realm=files, Digest realm="d", nonce="abc", qop="auth""#,
         [WebDAVChallenge(scheme: "Basic", realm: "files"), WebDAVChallenge(scheme: "Digest", realm: "d")]),
        ("Basic", [WebDAVChallenge(scheme: "Basic", realm: nil)]),
        ("Bearer", []),
    ])
    func parsesChallenges(header: String, expected: [WebDAVChallenge]) {
        #expect(WebDAVClient.challenges(fromHeader: header) == expected)
    }

    /// A multistatus answer made of these hrefs (a trailing "/" makes a collection).
    private static func multistatus(_ hrefs: [String]) -> Data {
        Data((#"<?xml version="1.0"?><D:multistatus xmlns:D="DAV:">"# + hrefs.map { href in
            let type = href.hasSuffix("/") ? "<D:resourcetype><D:collection/></D:resourcetype>" : "<D:resourcetype/>"
            return "<D:response><D:href>\(href)</D:href><D:propstat><D:prop>\(type)</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
        }.joined() + "</D:multistatus>").utf8)
    }

    @Test func aServerThatLeavesTheFolderItselfOutKeepsItsFirstChild() throws {
        // The first response is a child folder, not the folder itself: it's an entry.
        let movies = try WebDAVClient.parse(Self.multistatus(["/movies/Dune/", "/movies/Sintel/", "/movies/a.mkv"]),
                                            requested: "/movies/", basePath: "")
        #expect(movies.map(\.path) == ["/movies/Dune/", "/movies/Sintel/", "/movies/a.mkv"])
        // A child with the folder's own name isn't taken for the folder either.
        let nested = try WebDAVClient.parse(Self.multistatus(["/movies/movies/", "/movies/b.mkv"]), requested: "/movies/", basePath: "")
        #expect(nested.map(\.path) == ["/movies/movies/", "/movies/b.mkv"])
        // The top: a first child folder is longer than the typed address's path, so it's an entry.
        let top = try WebDAVClient.parse(Self.multistatus(["/movies/", "/shows/"]), requested: "/", basePath: "")
        #expect(top.map(\.path) == ["/movies/", "/shows/"])
        let under = try WebDAVClient.parse(Self.multistatus(["/dav/movies/", "/dav/shows/"]), requested: "/", basePath: "/dav")
        #expect(under.map(\.path) == ["/movies/", "/shows/"])
        // With the folder itself (another spelling of the typed path), it's still left out.
        let spelled = try WebDAVClient.parse(Self.multistatus(["/dav/", "/dav/movies/"]), requested: "/", basePath: "/DAV")
        #expect(spelled.map(\.path) == ["/movies/"])
        let deeper = try WebDAVClient.parse(Self.multistatus(["/dav/movies/", "/dav/movies/x.mp4"]), requested: "/movies/", basePath: "/DAV")
        #expect(deeper.map(\.path) == ["/movies/x.mp4"])
    }

    @Test func aReverseProxyPrefixTheAddressLacksIsFoundFromTheFirstResponse() throws {
        // Typed "/", the server (behind a proxy) says "/dav/…": the first response is the folder itself.
        let top = try WebDAVClient.parse(Self.multistatus(["/dav/", "/dav/movies/", "/dav/a.mkv"]), requested: "/", basePath: "")
        #expect(top.map(\.path) == ["/movies/", "/a.mkv"])
        let sub = try WebDAVClient.parse(Self.multistatus(["/dav/movies/", "/dav/movies/x.mp4"]), requested: "/movies/", basePath: "")
        #expect(sub.map(\.path) == ["/movies/x.mp4"])
        // Alone, it can't be told from a child: kept.
        let alone = try WebDAVClient.parse(Self.multistatus(["/dav/"]), requested: "/", basePath: "")
        #expect(alone.map(\.path) == ["/dav/"])
    }

    @Test func aFileOverFiveMegabytesIsRefused() async throws {
        let stub = StubTransport { _ in (200, Data(count: WebDAVClient.maxFileBytes + 1)) }
        await #expect(throws: AppError.self) { _ = try await client(stub).data(path: "/big.srt") }
        // When the server says how big it is, nothing is downloaded.
        let sized = StubTransport(withHeaders: { request in
            request.httpMethod == "HEAD" ? (200, Data(), ["Content-Length": "\(WebDAVClient.maxFileBytes + 1)"]) : (200, Data("x".utf8), [:])
        })
        await #expect(throws: AppError.self) { _ = try await client(sized).data(path: "/big.srt") }
        #expect(sized.requests.map(\.httpMethod) == ["HEAD"])
        // A small one (or a server that won't answer HEAD) is downloaded.
        let small = StubTransport(withHeaders: { request in
            request.httpMethod == "HEAD" ? (405, Data(), [:]) : (200, Data("x".utf8), [:])
        })
        #expect(try await client(small).data(path: "/a.srt") == Data("x".utf8))
        #expect(small.requests.map(\.httpMethod) == ["HEAD", "GET"])
    }

    @Test func aFileIsReadSignedIn() async throws {
        let stub = StubTransport { _ in (200, Data("1\n00:00:01,000 --> 00:00:02,000\nHi\n".utf8)) }
        let signedIn = client(stub, credentials: WebDAVCredentials(username: "u", password: "p"))
        let data = try await signedIn.data(path: "/movies/Sintel (2010)/Sintel (2010).en.srt")
        #expect(String(decoding: data, as: UTF8.self).contains("Hi"))
        let request = try #require(stub.requests.last)
        #expect(request.httpMethod == "GET")
        #expect(stub.requests.first?.value(forHTTPHeaderField: "Authorization") == request.value(forHTTPHeaderField: "Authorization"))
        #expect(request.url?.absoluteString == "http://nas.local:8097/movies/Sintel%20%282010%29/Sintel%20%282010%29.en.srt")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("u:p".utf8).base64EncodedString())
    }

    @Test func entryNameAndFolderOfAPath() {
        let entry = WebDAVEntry(path: "/shows/Flash Gordon (1954)/Season 01/E01.mp4", isFolder: false, size: nil, modified: nil,
                                contentType: nil)
        #expect(entry.name == "E01.mp4")
        #expect(entry.parentName == "Season 01")
        #expect(WebDAVEntry(path: "/top.mkv", isFolder: false, size: nil, modified: nil, contentType: nil).parentName == nil)
        #expect(WebDAVEntry(path: "/a/b/", isFolder: true, size: nil, modified: nil, contentType: nil).name == "b")
    }
}

/// Answers every request as if it had been redirected to `to` (where the response ends), with `status`.
private final class RedirectedTransport: HTTPTransport, @unchecked Sendable {
    let to: URL
    let status: Int
    init(to: URL, status: Int) { self.to = to; self.status = status }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        (Data(), HTTPURLResponse(url: to, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}
