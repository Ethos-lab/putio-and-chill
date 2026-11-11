import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// A WebDAV server made of a folder tree: folder path → its children (a name ending in "/" is a folder). Answers
/// PROPFINDs the way rclone does (the folder itself first, percent-encoded absolute hrefs); a HEAD gets `headStatus`.
final class DAVTree: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    let folders: [String: [String]]
    let failing: [String: Int]
    let headStatus: Int
    let challenge: String?
    /// Folders whose listing is exactly these hrefs (written as given, a trailing "/" for a folder; the first is the
    /// folder itself), for odd servers.
    let raw: [String: [String]]
    /// Folders whose request times out.
    let timingOut: Set<String>
    /// The path the server keeps the address's path under, when it isn't the typed one ("/DAV" typed, "/dav" kept).
    let mount: (typed: String, real: String)?
    /// Folders whose request fails with this error.
    let throwing: [String: AppError]
    /// How long every listing takes.
    let delay: Duration?

    init(_ folders: [String: [String]], failing: [String: Int] = [:], headStatus: Int = 200, challenge: String? = nil,
         raw: [String: [String]] = [:], timingOut: Set<String> = [], mount: (typed: String, real: String)? = nil,
         throwing: [String: AppError] = [:], delay: Duration? = nil) {
        self.folders = folders; self.failing = failing; self.headStatus = headStatus; self.challenge = challenge
        self.raw = raw; self.timingOut = timingOut; self.mount = mount; self.throwing = throwing; self.delay = delay
    }

    var requests: [URLRequest] { lock.withLock { recorded } }
    var listed: [String] {
        requests.filter { $0.httpMethod == "PROPFIND" }.map { $0.url!.path(percentEncoded: false) }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { recorded.append(request) }
        let url = request.url!
        func answer(_ status: Int, _ body: String = "", headers: [String: String] = [:]) -> (Data, HTTPURLResponse) {
            (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!)
        }
        if request.httpMethod == "HEAD" {
            return answer(headStatus, headers: challenge.map { ["WWW-Authenticate": $0] } ?? [:])
        }
        var path = url.path(percentEncoded: false)
        if let mount, path.lowercased().hasPrefix(mount.typed.lowercased()) { path = mount.real + path.dropFirst(mount.typed.count) }
        let folder = path.hasSuffix("/") ? path : path + "/"
        if timingOut.contains(folder) { throw AppError.timeout(service: "webdav") }
        if let error = throwing[folder] { throw error }
        if let delay { try await Task.sleep(for: delay) }
        if let status = failing[folder] { return answer(status) }
        if let hrefs = raw[folder] {
            return answer(207, #"<?xml version="1.0" encoding="UTF-8"?><D:multistatus xmlns:D="DAV:">"# + hrefs.map { href in
                let props = href.hasSuffix("/") ? "<D:resourcetype><D:collection/></D:resourcetype>"
                    : "<D:resourcetype/><D:getcontentlength>1000</D:getcontentlength><D:getcontenttype>video/mp4</D:getcontenttype>"
                return "<D:response><D:href>\(href)</D:href><D:propstat><D:prop>\(props)</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
            }.joined() + "</D:multistatus>")
        }
        guard let children = folders[folder] else { return answer(404) }
        func encode(_ text: String) -> String {
            text.split(separator: "/", omittingEmptySubsequences: false)
                .map { $0.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~")))! }
                .joined(separator: "/")
        }
        func response(_ path: String) -> String {
            let isFolder = path.hasSuffix("/")
            let props = isFolder ? "<D:resourcetype><D:collection/></D:resourcetype>"
                : "<D:resourcetype/><D:getcontentlength>1000</D:getcontentlength><D:getcontenttype>video/mp4</D:getcontenttype>"
            return "<D:response><D:href>\(encode(path))</D:href><D:propstat><D:prop>\(props)"
                + "<D:getlastmodified>Thu, 29 Oct 2026 21:13:06 GMT</D:getlastmodified></D:prop>"
                + "<D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
        }
        let body = ([folder] + children.map { folder + $0 }).map(response).joined()
        return answer(207, #"<?xml version="1.0" encoding="UTF-8"?><D:multistatus xmlns:D="DAV:">"# + body + "</D:multistatus>")
    }
}

/// The test server's library: 3 films and 3 episodes, plus things to leave out.
let davLibrary: [String: [String]] = [
    "/": ["movies/", "shows/", ".hidden/", "@eaDir/", "#recycle/", ".Trash-1000/", "readme.txt", "top.mkv"],
    "/movies/": ["Big Buck Bunny (2008)/", "Elephants Dream (2006)/", "Sintel (2010)/"],
    "/movies/Big Buck Bunny (2008)/": ["Big Buck Bunny (2008).mp4", "poster.jpg", "Sample/"],
    "/movies/Big Buck Bunny (2008)/Sample/": ["sample.mp4"],
    "/movies/Elephants Dream (2006)/": ["Elephants Dream (2006).mov", "._Elephants Dream (2006).mov"],
    "/movies/Sintel (2010)/": ["Sintel (2010).mkv", "Sintel (2010).en.srt"],
    "/shows/": ["Flash Gordon (1954)/"],
    "/shows/Flash Gordon (1954)/": ["Season 01/"],
    "/shows/Flash Gordon (1954)/Season 01/": ["Flash Gordon S01E01.mp4", "Flash Gordon S01E02.mp4", "Flash Gordon S01E03.MP4"],
    "/.hidden/": ["secret.mp4"],
    "/@eaDir/": ["thumb.mp4"],
    "/#recycle/": ["deleted.mp4"],
    "/.Trash-1000/": ["trashed.mp4"],
]

private let open = WebDAVServer(id: "D1", name: "NAS", address: URL(string: "http://nas.local:8097")!)
private let locked = WebDAVServer(id: "D2", name: "Locked", address: URL(string: "http://nas.local:8098")!, username: "me")

private func source(_ tree: DAVTree, server: WebDAVServer = open, password: String? = nil,
                    limits: WebDAVSource.Limits = .standard, stored: CredentialLog = CredentialLog()) -> WebDAVSource {
    let credentials = server.username.map { WebDAVCredentials(username: $0, password: password ?? "") }
    return WebDAVSource(server: server, client: WebDAVClient(baseURL: server.address, credentials: credentials, transport: tree),
                        limits: limits, storeCredential: { stored.add($0) })
}

final class CredentialLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [WebDAVSessionCredential] = []
    var all: [WebDAVSessionCredential] { lock.withLock { stored } }
    func add(_ credential: WebDAVSessionCredential) { lock.withLock { stored.append(credential) } }
}

private func davEntry(_ path: String, server: String = "D1", size: Int64? = 1000) -> LibraryEntry {
    let name = String(path.split(separator: "/").last ?? "")
    return LibraryEntry(file: PutioFile(id: SourceID.stable("dav:\(server):\(path)"), name: name, size: size), match: nil,
                        folderName: nil, source: .webdav(WebDAVRef(sourceID: server, path: path, size: size)))
}

@Suite struct WebDAVSourceTests {
    @Test func walksTheTreeKeepingVideosOnly() async throws {
        let tree = DAVTree(davLibrary)
        let items = try await source(tree).library()
        #expect(Set(items.map(\.entry.file.name)) == [
            "top.mkv", "Big Buck Bunny (2008).mp4", "Elephants Dream (2006).mov", "Sintel (2010).mkv",
            "Flash Gordon S01E01.mp4", "Flash Gordon S01E02.mp4", "Flash Gordon S01E03.MP4",
        ])
        // Hidden folders, Synology's and the trash are never even listed.
        #expect(!tree.listed.contains { $0.contains(".hidden") || $0.contains("@eaDir") || $0.contains("#recycle") || $0.contains("Trash") })
        #expect(!tree.listed.contains { $0.contains("Sample") })
        // Breadth first: the top, then the first level (listed at once, in any order), and so on.
        #expect(tree.listed.first == "/")
        #expect(Set(tree.listed.dropFirst().prefix(2)) == ["/movies/", "/shows/"])
    }

    @Test func itemsCarryIdsRefsAndTheParentFolderName() async throws {
        let items = try await source(DAVTree(davLibrary)).library()
        let sintel = try #require(items.first { $0.entry.file.name == "Sintel (2010).mkv" })
        let path = "/movies/Sintel (2010)/Sintel (2010).mkv"
        #expect(sintel.entry.id == SourceID.stable("dav:D1:\(path)"))
        #expect(sintel.entry.id < 0)
        #expect(sintel.entry.source == .webdav(WebDAVRef(sourceID: "D1", path: path, size: 1000,
                                                         subtitles: ["/movies/Sintel (2010)/Sintel (2010).en.srt"])))
        #expect(sintel.entry.sourceKey == .webdav(id: "D1"))
        #expect(sintel.entry.folderName == "Sintel (2010)")
        #expect(sintel.entry.file.size == 1000)
        #expect(sintel.entry.file.createdAt == "2026-10-29T21:13:06")
        #expect(sintel.entry.match == nil)
        // Nothing known: the name matcher does the rest. No server-side position either.
        #expect(sintel.known == nil)
        #expect(sintel.progress == nil)
        let episode = try #require(items.first { $0.entry.file.name == "Flash Gordon S01E02.mp4" })
        #expect(episode.entry.folderName == "Flash Gordon (1954)")
        #expect(items.first { $0.entry.file.name == "top.mkv" }?.entry.folderName == nil)
        // Every id differs from every other source's.
        #expect(Set(items.map(\.entry.id)).count == items.count)
        #expect(sintel.entry.id != SourceID.stable("dav:D2:\(path)"))
    }

    @Test func stopsAtTheMaximumDepth() async throws {
        var tree: [String: [String]] = [:]
        var path = "/"
        for level in 1...8 {
            tree[path] = ["d\(level)/", "v\(level - 1).mp4"]
            path += "d\(level)/"
        }
        tree[path] = ["v8.mp4"]
        let items = try await source(DAVTree(tree), limits: .init(maxDepth: 6, maxFiles: 100)).library()
        // The top (depth 0) and six levels of folders below it.
        #expect(items.map(\.entry.file.name).sorted() == (0...6).map { "v\($0).mp4" })
    }

    @Test func stopsAtTheMaximumNumberOfFiles() async throws {
        let tree = DAVTree(["/": ["a/", "b/"], "/a/": (1...30).map { "a\($0).mkv" }, "/b/": (1...30).map { "b\($0).mkv" }])
        let items = try await source(tree, limits: .init(maxDepth: 6, maxFiles: 40)).library()
        #expect(items.count == 40)
    }

    @Test func aFolderThatCantBeReadIsSkippedButTheTopMustBe() async throws {
        let tree = DAVTree(davLibrary, failing: ["/shows/": 403])
        let items = try await source(tree).library()
        #expect(items.count == 4)
        // Passed over: what's in it may still be there.
        #expect(try await !source(DAVTree(davLibrary, failing: ["/shows/": 403])).libraryRead().complete)
        #expect(try await source(DAVTree(davLibrary)).libraryRead().complete)
        let denied = DAVTree(davLibrary, failing: ["/": 401])
        await #expect(throws: AppError.unauthorized(service: "webdav")) { try await source(denied).library() }
    }

    /// Once the top is read, a folder below it is passed over whatever goes wrong: a sign-in it won't take, a listing
    /// that can't be read, a dropped connection.
    @Test func anyFailureBelowTheTopSkipsThatFolder() async throws {
        let refused = DAVTree(davLibrary, failing: ["/movies/": 401])
        #expect(try await source(refused).library().map(\.entry.file.name).sorted()
            == ["Flash Gordon S01E01.mp4", "Flash Gordon S01E02.mp4", "Flash Gordon S01E03.MP4", "top.mkv"])
        let dropped = DAVTree(davLibrary, throwing: ["/shows/": AppError.transport("webdav: the connection was lost")])
        #expect(try await source(dropped).library().count == 4)
        let garbled = DAVTree(davLibrary, throwing: ["/shows/": AppError.decoding(service: "webdav", detail: "x")])
        #expect(try await source(garbled).library().count == 4)
        // The top still must be read.
        let top = DAVTree(davLibrary, throwing: ["/": AppError.transport("webdav: offline")])
        await #expect(throws: AppError.transport("webdav: offline")) { try await source(top).library() }
    }

    @Test func aWalkStopsAtItsFolderAndTimeLimitsKeepingWhatItFound() async throws {
        let tree = DAVTree(davLibrary)
        // The top and one more folder.
        let folders = try await source(tree, limits: .init(parallelism: 1, maxFolders: 2)).walk()
        #expect(folders.stoppedAt == .folders)
        #expect(tree.listed.count == 2)
        #expect(folders.items.map(\.entry.file.name) == ["top.mkv"])
        let slow = DAVTree(davLibrary, delay: .milliseconds(300))
        let timed = try await source(slow, limits: .init(timeBudget: .milliseconds(450))).walk()
        #expect(timed.stoppedAt == .time)
        #expect(timed.items.map(\.entry.file.name) == ["top.mkv"])
        let whole = try await source(DAVTree(davLibrary)).walk()
        #expect(whole.stoppedAt == nil)
        #expect(whole.items.count == 7)
        let files = try await source(DAVTree(davLibrary), limits: .init(maxFiles: 2)).walk()
        #expect(files.stoppedAt == .files)
        #expect(files.items.count == 2)
        #expect(whole.complete)
        #expect(!folders.complete && !timed.complete && !files.complete, "stopped at a limit: not all of it")
        #expect(WebDAVSource.Limits.standard.maxFolders == 5_000)
        #expect(WebDAVSource.defaultReachTimeout == .seconds(15))
    }

    @Test func theFolderItselfUnderAnotherSpellingIsNotAnEntry() async throws {
        let tree = DAVTree(davLibrary, raw: [
            "/movies/": ["/MOVIES/", "/movies/Sintel%20(2010)/", "/Movies/", "/movies/"],
            "/movies/Sintel (2010)/": ["/movies/Sintel%20%282010%29/", "/movies/Sintel (2010)/", "/movies/Sintel%20(2010)/Sintel (2010).mkv"],
        ])
        let items = try await source(tree).library()
        let sintel = items.filter { $0.entry.file.name == "Sintel (2010).mkv" }
        #expect(sintel.count == 1)
        #expect(sintel.first?.entry.source == .webdav(WebDAVRef(sourceID: "D1", path: "/movies/Sintel (2010)/Sintel (2010).mkv", size: 1000)))
        // The folder under another spelling in its own listing isn't followed: /movies/ is the only one listed.
        #expect(tree.listed.filter { $0.lowercased() == "/movies/" } == ["/movies/"])
        #expect(Set(items.map(\.entry.id)).count == items.count)
    }

    @Test func siblingFoldersThatDifferOnlyInCaseAreBothRead() async throws {
        let tree = DAVTree(["/": ["Movies/", "movies/"], "/Movies/": ["Dune (2021).mkv"], "/movies/": ["Sintel (2010).mkv"]])
        let items = try await source(tree).library()
        #expect(Set(items.map(\.entry.file.name)) == ["Dune (2021).mkv", "Sintel (2010).mkv"])
        #expect(Set(tree.listed) == ["/", "/Movies/", "/movies/"])
        #expect(tree.listed.count == 3)
    }

    @Test func aServerThatLeavesTheFolderItselfOutIsReadWhole() async throws {
        let tree = DAVTree(davLibrary, raw: [
            "/": ["/movies/", "/shows/"],
            "/movies/": ["/movies/Sintel (2010)/", "/movies/Big Buck Bunny (2008)/"],
        ])
        let items = try await source(tree).library()
        #expect(Set(items.map(\.entry.file.name)) == [
            "Big Buck Bunny (2008).mp4", "Sintel (2010).mkv", "Flash Gordon S01E01.mp4", "Flash Gordon S01E02.mp4",
            "Flash Gordon S01E03.MP4",
        ])
    }

    @Test func subtitleFilesNextToAVideoComeFromTheSameListing() async throws {
        let tree = DAVTree([
            "/": ["Sintel (2010)/"],
            "/Sintel (2010)/": ["Sintel (2010).mkv", "Sintel (2010).en.srt", "Sintel (2010).eng.forced.srt", "sintel (2010).French.SDH.vtt",
                                "Sintel (2010) Extras.srt", "Sintel (2010).Directors Cut.srt", "Other.en.srt", "Trailer.mp4"],
        ])
        let dav = source(tree, server: locked, password: "pw")
        let items = try await dav.library()
        // Found in the folder's own listing: nothing else is asked for.
        #expect(tree.requests.allSatisfy { $0.httpMethod == "PROPFIND" })
        #expect(tree.listed.count == 2)
        let sintel = try #require(items.first { $0.entry.file.name == "Sintel (2010).mkv" })
        guard case let .webdav(ref)? = sintel.entry.source else { Issue.record("not a WebDAV entry"); return }
        #expect(ref.subtitles == ["/Sintel (2010)/Sintel (2010).en.srt", "/Sintel (2010)/Sintel (2010).eng.forced.srt",
                                  "/Sintel (2010)/sintel (2010).French.SDH.vtt"])
        let trailer = try #require(items.first { $0.entry.file.name == "Trailer.mp4" })
        #expect(try await dav.subtitles(for: trailer.entry).isEmpty)
        let tracks = try await dav.subtitles(for: sintel.entry)
        #expect(tracks.map(\.language) == ["en", "eng", "fr"])
        #expect(tracks.map(\.isForced) == [false, true, false])
        #expect(tracks.map(\.id) == ref.subtitles)
        #expect(tracks.first?.url.absoluteString == "http://nas.local:8098/Sintel%20%282010%29/Sintel%20%282010%29.en.srt")
        // Read signed in (this test server has no files to give).
        _ = try? await dav.subtitleData(tracks[0])
        let get = try #require(tree.requests.last)
        #expect(get.httpMethod == "GET")
        #expect(get.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("me:pw".utf8).base64EncodedString())
        // Saved with the entry.
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = #"{"webdav":{"_0":{"path":"/a.mkv","sourceID":"D1","subtitles":["/a.en.srt"]}}}"#
        let withSubs = WebDAVRef(sourceID: "D1", path: "/a.mkv", size: nil, subtitles: ["/a.en.srt"])
        #expect(String(decoding: try encoder.encode(EntrySource.webdav(withSubs)), as: UTF8.self) == json)
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(json.utf8)) == .webdav(withSubs))
    }

    @Test func openSubtitlesHashUsesRangeRequestsSignedIn() async throws {
        let dav = source(DAVTree(davLibrary), server: locked, password: "pw")
        let transport = RangeTransport()
        let entry = davEntry("/movies/Sintel (2010)/Sintel (2010).mkv", server: "D2", size: 1_000_000)
        let hash = await PutioSubtitleSource.hasher(of: dav, entry: entry, transport: transport)?()
        #expect(hash?.count == 16)
        #expect(transport.requests.count == 2)
        #expect(Set(transport.requests.compactMap { $0.value(forHTTPHeaderField: "Range") }) == ["bytes=0-65535", "bytes=934464-999999"])
        #expect(transport.requests.allSatisfy {
            $0.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("me:pw".utf8).base64EncodedString()
                && $0.url?.absoluteString == "http://nas.local:8098/movies/Sintel%20%282010%29/Sintel%20%282010%29.mkv"
        })
    }

    @Test func anAncestorOrSiblingHrefIsNotFollowed() async throws {
        let tree = DAVTree(davLibrary, raw: [
            "/movies/": ["/movies/", "/", "/shows/", "/movies/../", "/movies/Sintel (2010)/"],
            "/movies/Sintel (2010)/": ["/movies/Sintel (2010)/", "/movies/", "/movies/Sintel (2010)/Sintel (2010).mkv"],
        ])
        let items = try await source(tree).library()
        #expect(items.filter { $0.entry.file.name == "Sintel (2010).mkv" }.count == 1)
        // "/" and "/shows/" are read once each, from the top's own listing.
        #expect(tree.listed.filter { $0 == "/" }.count == 1)
        #expect(tree.listed.filter { $0 == "/shows/" }.count == 1)
    }

    @Test func aFolderThatLoopsBackDeeperStopsAtTheLimits() async throws {
        // /a/loop/ lists /a/'s children again under itself, so every level has a "loop/" and a file, forever.
        var tree: [String: [String]] = ["/": ["a/"], "/a/": ["loop/", "x.mp4"]]
        var path = "/a/loop/"
        for _ in 0..<12 { tree[path] = ["loop/", "x.mp4"]; path += "loop/" }
        let dav = DAVTree(tree)
        let items = try await source(dav, limits: .init(maxDepth: 6, maxFiles: 100)).library()
        #expect(items.count == 6)
        #expect(Set(items.map(\.entry.id)).count == items.count)
        // And one whose listing repeats its parent's children as its own (a symlink to the parent).
        let linked = DAVTree(davLibrary, raw: [
            "/shows/": ["/shows/", "/shows/Flash Gordon (1954)/", "/shows/link/"],
            "/shows/link/": ["/shows/link/", "/shows/", "/shows/Flash Gordon (1954)/", "/shows/link/link/"],
            "/shows/link/link/": ["/shows/link/link/", "/shows/link/", "/shows/link/link/link/"],
        ])
        let linkedItems = try await source(linked, limits: .init(maxDepth: 6, maxFiles: 100)).library()
        #expect(Set(linkedItems.map(\.entry.id)).count == linkedItems.count)
        #expect(linked.listed.count < 30)
    }

    @Test func theServersOwnCaseOfTheBasePathIsUsed() async throws {
        let server = WebDAVServer(id: "D4", name: "Cased", address: URL(string: "http://nas.local:8097/DAV")!)
        var folders: [String: [String]] = [:]
        for (key, value) in davLibrary { folders["/dav" + key.dropLast() + (key == "/" ? "/" : "/")] = value }
        let tree = DAVTree(folders, mount: (typed: "/DAV", real: "/dav"))
        let items = try await source(tree, server: server).library()
        #expect(items.count == 7)
        let sintel = try #require(items.first { $0.entry.file.name == "Sintel (2010).mkv" })
        #expect(sintel.entry.source == .webdav(WebDAVRef(sourceID: "D4", path: "/movies/Sintel (2010)/Sintel (2010).mkv", size: 1000,
                                                         subtitles: ["/movies/Sintel (2010)/Sintel (2010).en.srt"])))
    }

    @Test func membersOutsideTheAddressMeanAProblemNotAnEmptyLibrary() async {
        let server = WebDAVServer(id: "D5", name: "Wrong", address: URL(string: "http://nas.local:8097/other")!)
        // The server answers for its own path: self "/other/" first, but its members live elsewhere.
        let tree = DAVTree([:], raw: ["/other/": ["/other/", "/elsewhere/a/", "/elsewhere/b.mp4"]])
        await #expect(throws: AppError.self) { try await source(tree, server: server).library() }
        // An empty folder is just empty.
        let empty = DAVTree(["/": []])
        let items = try? await source(empty).library()
        #expect(items?.isEmpty == true)
    }

    /// A full-URL href naming another host (a server behind a proxy that writes its inside name) counts by its path:
    /// every request still goes to the address's own host.
    @Test func fullURLHrefsCountByTheirPathWhateverTheHost() async throws {
        let tree = DAVTree(davLibrary, raw: [
            "/": ["http://nas.local:8097/", "http://internal-name:8080/movies/", "http://NAS.local:8097/top.mkv", "/shows/"],
        ])
        let items = try await source(tree).library()
        #expect(tree.listed.contains("/movies/"))
        #expect(tree.requests.allSatisfy { $0.url?.host() == "nas.local" })
        #expect(items.contains { $0.entry.file.name == "top.mkv" })
        #expect(items.contains { $0.entry.file.name == "Sintel (2010).mkv" })
        #expect(items.contains { $0.entry.file.name == "Flash Gordon S01E01.mp4" })
    }

    @Test func aTimeoutInASubfolderSkipsItButNotInTheTop() async throws {
        let tree = DAVTree(davLibrary, timingOut: ["/shows/"])
        let items = try await source(tree).library()
        #expect(items.count == 4)
        let top = DAVTree(davLibrary, timingOut: ["/"])
        await #expect(throws: AppError.timeout(service: "webdav")) { try await source(top).library() }
    }

    @Test func showFolderSkipsSeasonFolders() {
        #expect(FolderRules.showFolderName(path: "/Show/Season 01/E01.mkv") == "Show")
        #expect(FolderRules.showFolderName(path: "/tv/Show (2020)/Specials/E01.mkv") == "Show (2020)")
        #expect(FolderRules.showFolderName(path: "/Show/Staffel 2/Season 2/E01.mkv") == "Show")
        #expect(FolderRules.showFolderName(path: "/movies/Sintel (2010)/Sintel (2010).mkv") == "Sintel (2010)")
        #expect(FolderRules.showFolderName(path: "/top.mkv") == nil)
        #expect(FolderRules.showFolderName(path: "/Season 1/E01.mkv") == "Season 1")
        for name in ["Season 1", "season01", "S2", "Series 3", "Saison 12", "Staffel 4", "SPECIALS"] { #expect(FolderRules.isSeasonFolder(name), "\(name)") }
        for name in ["Seasoned", "Season", "Sintel (2010)", "S", "Seasons 1-3", "Show S01"] { #expect(!FolderRules.isSeasonFolder(name), "\(name)") }
    }

    @Test func credentialsNeverPrintThePassword() {
        let credentials = WebDAVCredentials(username: "me", password: "hunter2")
        let session = WebDAVSessionCredential(host: "nas.local", port: 80, scheme: "http", realm: nil, username: "me", password: "hunter2")
        for text in ["\(credentials)", String(reflecting: credentials), "\(session)", String(reflecting: session)] {
            #expect(!text.contains("hunter2"))
            #expect(text.contains("•••"))
            #expect(text.contains("me"))
        }
    }

    @Test func listingsAreSignedInWithTheServersCredentials() async throws {
        let tree = DAVTree(davLibrary)
        _ = try await source(tree, server: locked, password: "pw").library()
        #expect(tree.requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("me:pw".utf8).base64EncodedString() })
    }

    @Test func playsTheFileFromAnOpenServerAsItIs() async throws {
        let stored = CredentialLog()
        let tree = DAVTree(davLibrary)
        let entry = davEntry("/movies/Sintel (2010)/Sintel (2010).mkv")
        for preference in [PlaybackPreference.original, .hls] {
            let playback = try await source(tree, stored: stored).playback(for: entry, prefer: preference)
            // There's no transcode: the original even when HLS is asked for (the player's retry then ends).
            #expect(playback.kind == .original)
            #expect(playback.url.absoluteString == "http://nas.local:8097/movies/Sintel%20%282010%29/Sintel%20%282010%29.mkv")
            #expect(playback.builtInHeaders.isEmpty)
            #expect(playback.fileSize == 1000)
            #expect(playback.refresh == nil)
        }
        #expect(stored.all.isEmpty)
        #expect(tree.requests.isEmpty)
    }

    @Test func aSignedInServersCredentialGoesToTheSessionsStorageAndTheBuiltInPlayersHeaders() async throws {
        let stored = CredentialLog()
        let tree = DAVTree(davLibrary, headStatus: 401, challenge: #"Basic realm="""#)
        let dav = source(tree, server: locked, password: "p@ss", stored: stored)
        let playback = try await dav.playback(for: davEntry("/a b.mkv", server: "D2"), prefer: .original)
        // The URL itself never carries the credential.
        #expect(playback.url.absoluteString == "http://nas.local:8098/a%20b.mkv")
        #expect(playback.kind == .original)
        #expect(playback.builtInHeaders == ["Authorization": "Basic " + Data("me:p@ss".utf8).base64EncodedString()])
        #expect(stored.all == [WebDAVSessionCredential(host: "nas.local", port: 8098, scheme: "http", realm: "",
                                                       username: "me", password: "p@ss")])
        #expect(stored.all.first?.protectionSpace.authenticationMethod == NSURLAuthenticationMethodHTTPBasic)
        // The realm is asked for once per source; the credential is stored again for every playback.
        _ = try await dav.playback(for: davEntry("/b.mkv", server: "D2"), prefer: .original)
        #expect(tree.requests.filter { $0.httpMethod == "HEAD" }.count == 1)
        #expect(stored.all.count == 2)
    }

    @Test func aNamedRealmIsStoredAndOnlyBasicIsAnswered() async throws {
        let stored = CredentialLog()
        let tree = DAVTree(davLibrary, headStatus: 401, challenge: #"Digest realm="digest", nonce="n", Basic realm="files""#)
        let server = WebDAVServer(id: "D3", name: "Secure", address: URL(string: "https://dav.example.com/remote")!, username: "u")
        _ = try await source(tree, server: server, password: "p", stored: stored).playback(for: davEntry("/x.mp4", server: "D3"),
                                                                                             prefer: .original)
        #expect(stored.all.map(\.realm) == ["files"])
        #expect(stored.all.allSatisfy { $0.port == 443 && $0.scheme == "https" && $0.host == "dav.example.com" })
        // A server that asks only for Digest: the Basic credential with no realm (it can't sign in with Digest).
        let digest = CredentialLog()
        let digestOnly = DAVTree(davLibrary, headStatus: 401, challenge: #"Digest realm="digest", nonce="n""#)
        _ = try await source(digestOnly, server: server, password: "p", stored: digest).playback(for: davEntry("/x.mp4", server: "D3"),
                                                                                                 prefer: .original)
        #expect(digest.all.map(\.realm) == [nil])
    }

    @Test func whenTheRealmCantBeReadTheEmptyRealmIsUsedAndAskedAgainNextTime() async throws {
        let stored = CredentialLog()
        let tree = DAVTree(davLibrary, headStatus: 200)
        let dav = source(tree, server: locked, password: "pw", stored: stored)
        _ = try await dav.playback(for: davEntry("/x.mp4", server: "D2"), prefer: .original)
        #expect(stored.all.map(\.realm) == [nil])
    }

    @Test func anotherSourcesEntryIsRefused() async {
        let entry = davEntry("/x.mp4", server: "OTHER")
        await #expect(throws: AppError.self) { try await source(DAVTree([:])).playback(for: entry, prefer: .original) }
    }

    @Test func noPositionsReportsOrSubtitlesFromTheServer() async throws {
        let tree = DAVTree(davLibrary)
        let dav = source(tree)
        let entry = davEntry("/movies/Sintel (2010)/Sintel (2010).mkv")
        let position = try await dav.position(for: entry)
        #expect(position.seconds == 0)
        #expect(!position.played)
        #expect(position.lastPlayedAt == nil)
        await dav.report(.started(seconds: 5), for: entry)
        await dav.report(.played, for: entry)
        #expect(try await dav.subtitles(for: entry).isEmpty)
        #expect(tree.requests.isEmpty)
        #expect(!dav.canTranscode)
        #expect(dav.key == .webdav(id: "D1"))
        #expect(dav.displayName == "NAS")
    }

    @Test func mediaInfoComesFromTheFileExtension() {
        #expect(EntrySource.webdav(WebDAVRef(sourceID: "D1", path: "/a/Film.MKV", size: nil)).mediaInfo
            == SourceMediaInfo(container: "mkv", videoCodec: nil, audioCodec: nil))
        #expect(EntrySource.webdav(WebDAVRef(sourceID: "D1", path: "/a/noext", size: nil)).mediaInfo
            == SourceMediaInfo(container: nil, videoCodec: nil, audioCodec: nil))
        // No codecs: routed by the extension.
        #expect(SourceRoute.applePlays(.webdav(WebDAVRef(sourceID: "D1", path: "/a.mp4", size: nil))))
        #expect(!SourceRoute.applePlays(.webdav(WebDAVRef(sourceID: "D1", path: "/a.mkv", size: nil))))
    }

    /// How a WebDAV entry is saved (the library cache, other devices' copies): pinned.
    @Test func entrySourceEncoding() throws {
        let ref = WebDAVRef(sourceID: "D1", path: "/movies/Sintel (2010)/Sintel (2010).mkv", size: 14_625_077)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = #"{"webdav":{"_0":{"path":"/movies/Sintel (2010)/Sintel (2010).mkv","size":14625077,"sourceID":"D1"}}}"#
        #expect(String(decoding: try encoder.encode(EntrySource.webdav(ref)), as: UTF8.self) == json)
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(json.utf8)) == .webdav(ref))
        let minimal = #"{"webdav":{"_0":{"path":"/a.mp4","sourceID":"D1"}}}"#
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(minimal.utf8)) == .webdav(WebDAVRef(sourceID: "D1", path: "/a.mp4", size: nil)))
        // The other sources' saved forms still decode as before.
        let jf = #"{"jellyfin":{"_0":{"itemID":"abc","serverID":"srv"}}}"#
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(jf.utf8)) == .jellyfin(JellyfinRef(serverID: "srv", itemID: "abc")))
        let px = #"{"plex":{"_0":{"ratingKey":"101","serverID":"srv"}}}"#
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(px.utf8)) == .plex(PlexRef(serverID: "srv", ratingKey: "101")))
        // The id is pinned too (every device must make the same one).
        #expect(SourceID.stable("dav:D1:/movies/Sintel (2010)/Sintel (2010).mkv") == WebDAVSource.itemID(sourceID: "D1", path: ref.path))
        let entry = davEntry(ref.path)
        let decoded = try JSONDecoder().decode(LibraryEntry.self, from: JSONEncoder().encode(entry))
        #expect(decoded == entry)
        #expect(!decoded.isPutio)
        #expect(decoded.sourceKey == .webdav(id: "D1"))
        // The source key is saved the same way.
        #expect(String(decoding: try encoder.encode(SourceKey.webdav(id: "D1")), as: UTF8.self) == #"{"webdav":{"id":"D1"}}"#)
    }

    @Test func folderRules() {
        for name in ["a.mp4", "a.M4V", "a.mov", "a.mkv", "a.avi", "a.webm", "a.ts", "a.m2ts", "a.wmv", "a.flv", "a.mpg"] {
            #expect(FolderRules.isVideo(name), "\(name)")
        }
        for name in ["a.srt", "a.jpg", "a.nfo", "mp4", "a.mp4.part"] { #expect(!FolderRules.isVideo(name), "\(name)") }
        for name in [".git", "@eaDir", "#recycle", "#Recycle", ".Trash-1000", ".Trashes", "Sample", "Subs"] {
            #expect(FolderRules.skipsFolder(name), "\(name)")
        }
        for name in ["Movies", "Season 01", "Trash Talk (2020)"] { #expect(!FolderRules.skipsFolder(name), "\(name)") }
        #expect(FolderRules.skipsFile("._Movie.mkv"))
        #expect(FolderRules.maxDepth == 6)
        #expect(FolderRules.maxFiles == 20_000)
    }
}
