import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

private final class Transport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let handler: @Sendable (URLRequest) -> (Int, Data)
    init(_ handler: @escaping @Sendable (URLRequest) -> (Int, Data)) { self.handler = handler }
    var requests: [URLRequest] { lock.withLock { recorded } }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { recorded.append(request) }
        let (status, data) = handler(request)
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    func retire() {}
}

private func fixture(_ name: String) -> Data {
    let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/Jellyfin")!
    return try! Data(contentsOf: url)
}

private func query(_ request: URLRequest) -> [String: String] {
    let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
}

private let server = JellyfinServer(serverID: "SERVERID", name: "Home", address: URL(string: "http://jf.local:8096")!,
                                    userID: "USERID", userName: "me")
private let moviesView = "f137a2dd21bbc1b99aa5c0f6bf02a805"
private let showsView = "a656b907eb3a73532e40e44b968d0225"

private func source(_ transport: Transport) -> JellyfinSource {
    let auth = JellyfinAuth(deviceName: "iPad", deviceID: "d", appVersion: "1", token: "TOK")
    return JellyfinSource(server: server, client: JellyfinClient(baseURL: server.address, auth: auth, transport: transport))
}

private func libraryTransport() -> Transport {
    Transport { request in
        let q = query(request)
        switch request.url!.path {
        case "/UserViews": return (200, fixture("user-views"))
        case "/Items":
            switch (q["parentId"], q["includeItemTypes"]) {
            case (moviesView, "Movie,Episode"): return (200, fixture("items-movies"))
            case (showsView, "Movie,Episode"): return (200, fixture("items-episodes"))
            case (showsView, "Series"): return (200, fixture("items-series"))
            default: return (404, Data())
            }
        default: return (404, Data())
        }
    }
}

private func jfEntry(item: String = "ITEM", media: String? = "MS", server serverID: String = "SERVERID") -> LibraryEntry {
    let file = PutioFile(id: SourceID.stable("jf:\(serverID):\(item)"), name: "x.mkv", size: 1234)
    return LibraryEntry(file: file, match: nil, folderName: nil,
                        source: .jellyfin(JellyfinRef(serverID: serverID, itemID: item, mediaSourceID: media)))
}

@Suite struct JellyfinSourceTests {
    @Test func libraryMapsEveryItemWithNegativeIDs() async throws {
        let items = try await source(libraryTransport()).library()
        #expect(items.count == 6)
        #expect(items.allSatisfy { $0.entry.id < 0 && !$0.entry.isPutio })
        #expect(Set(items.map(\.entry.id)).count == 6)
        #expect(items.allSatisfy { $0.entry.sourceKey == .jellyfin(serverID: "SERVERID") })
    }

    @Test func moviesKeepFileDetailsAndKnownMatch() async throws {
        let items = try await source(libraryTransport()).library()
        let sintel = try #require(items.first { $0.entry.file.name == "Sintel (2010).mkv" })
        #expect(sintel.entry.id == SourceID.stable("jf:SERVERID:4d9bae7ba369f70422265cc2c7634e95"))
        #expect(sintel.entry.folderName == nil)
        #expect(sintel.entry.file.size == 14625077)
        #expect(sintel.entry.file.videoMetadata?.duration == 52)
        #expect(sintel.entry.file.createdAt == "2026-10-29T21:13:07")
        #expect(PutioDate.parse(sintel.entry.file.createdAt) != nil)
        #expect(sintel.known == KnownMatch(tmdbID: 45745, kind: .movie))
        guard case let .jellyfin(ref)? = sintel.entry.source else { Issue.record("no ref"); return }
        #expect(ref == JellyfinRef(serverID: "SERVERID", itemID: "4d9bae7ba369f70422265cc2c7634e95",
                                   mediaSourceID: "4d9bae7ba369f70422265cc2c7634e95", container: "mkv",
                                   videoCodec: "h264", audioCodec: "aac"))
        #expect(items.compactMap(\.known).filter { $0.kind == .movie }.map(\.tmdbID).sorted() == [9761, 10378, 45745])
    }

    @Test func episodesUseTheSeriesTMDBIDAndFolderName() async throws {
        let items = try await source(libraryTransport()).library()
        let episodes = items.filter { $0.entry.folderName != nil }
        #expect(episodes.count == 3)
        #expect(episodes.allSatisfy { $0.entry.folderName == "Flash Gordon" })
        let known = episodes.compactMap(\.known)
        #expect(known.count == 3)
        #expect(known.allSatisfy { $0.tmdbID == 15116 && $0.kind == .tv && $0.season == 1 })
        #expect(known.compactMap(\.episode).sorted() == [1, 2, 3])
    }

    @Test func episodeWithoutKnownSeriesHasNoMatch() async throws {
        let transport = Transport { request in
            let q = query(request)
            switch request.url!.path {
            case "/UserViews": return (200, fixture("user-views"))
            case "/Items" where q["parentId"] == showsView && q["includeItemTypes"] == "Movie,Episode":
                return (200, fixture("items-episodes"))
            case "/Items": return (200, Data(#"{"Items":[],"TotalRecordCount":0}"#.utf8))
            default: return (404, Data())
            }
        }
        let items = try await source(transport).library()
        #expect(items.count == 3)
        #expect(items.allSatisfy { $0.known == nil })
    }

    @Test func fileNameFallsBackToTitleAndContainer() {
        let multi = JellyfinItem(id: "1", name: "Film", type: "Movie", mediaSource: .init(id: "m", container: "mov,mp4,m4a,3gp,3g2,mj2"))
        #expect(JellyfinSource.fileName(multi) == "Film.mp4")
        let mkv = JellyfinItem(id: "1", name: "Film", type: "Movie", mediaSource: .init(id: "m", container: "mkv"))
        #expect(JellyfinSource.fileName(mkv) == "Film.mkv")
        let pathed = JellyfinItem(id: "1", name: "Film", type: "Movie", path: "/media/a/b.avi")
        #expect(JellyfinSource.fileName(pathed) == "b.avi")
    }

    @Test func reportsGoToTheRightCallsWithOneSessionPerPlayback() async throws {
        let transport = Transport { _ in (204, Data()) }
        let jf = source(transport)
        let entry = jfEntry()
        await jf.report(.started(seconds: 5), for: entry)
        await jf.report(.progress(seconds: 30, paused: true), for: entry)
        await jf.report(.stopped(seconds: 40), for: entry)
        await jf.report(.played, for: entry)
        await jf.report(.progress(seconds: 1, paused: false), for: entry)
        let r = transport.requests
        #expect(r.map { "\($0.httpMethod ?? "") \($0.url!.path)" } == [
            "POST /Sessions/Playing", "POST /Sessions/Playing/Progress", "POST /Sessions/Playing/Stopped",
            "POST /UserPlayedItems/ITEM",
        ])
        func body(_ i: Int) -> [String: Any] { (try? JSONSerialization.jsonObject(with: r[i].httpBody ?? Data()) as? [String: Any]) ?? [:] }
        #expect(body(0)["PositionTicks"] as? Int64 == 50_000_000)
        #expect(body(0)["MediaSourceId"] as? String == "MS")
        #expect(body(1)["IsPaused"] as? Bool == true)
        let session = try #require(body(0)["PlaySessionId"] as? String)
        #expect(body(1)["PlaySessionId"] as? String == session)
        #expect(body(2)["PlaySessionId"] as? String == session)
        #expect(query(r[3])["userId"] == "USERID")
    }

    /// Mark as Watched / Unwatched: the user's played items, POST or DELETE.
    @Test func markingPlayedAndUnplayedByHand() async throws {
        let transport = Transport { _ in (204, Data()) }
        let jf = source(transport)
        await jf.setPlayed(true, for: jfEntry())
        await jf.setPlayed(false, for: jfEntry())
        let r = transport.requests
        #expect(r.map { "\($0.httpMethod ?? "") \($0.url!.path)" } == ["POST /UserPlayedItems/ITEM", "DELETE /UserPlayedItems/ITEM"])
        #expect(r.allSatisfy { query($0)["userId"] == "USERID" })
    }

    @Test func theTranscodeAndTheReportsShareOneSession() async throws {
        let transport = Transport { _ in (204, Data()) }
        let jf = source(transport)
        let entry = jfEntry()
        let hls = try await jf.playback(for: entry, prefer: .hls)
        let streamSession = try #require(query(URLRequest(url: hls.url))["playSessionId"])
        await jf.report(.started(seconds: 0), for: entry)
        await jf.report(.stopped(seconds: 10), for: entry)
        let r = transport.requests
        func body(_ i: Int) -> [String: Any] { (try? JSONSerialization.jsonObject(with: r[i].httpBody ?? Data()) as? [String: Any]) ?? [:] }
        #expect(body(0)["PlaySessionId"] as? String == streamSession)
        #expect(body(1)["PlaySessionId"] as? String == streamSession)
    }

    @Test func progressWithoutASessionIsDropped() async {
        let transport = Transport { _ in (204, Data()) }
        let jf = source(transport)
        await jf.report(.progress(seconds: 3, paused: false), for: jfEntry())
        #expect(transport.requests.isEmpty)
    }

    @Test func progressAfterStoppedIsDropped() async {
        let transport = Transport { _ in (204, Data()) }
        let jf = source(transport)
        let entry = jfEntry()
        await jf.report(.started(seconds: 0), for: entry)
        await jf.report(.stopped(seconds: 10), for: entry)
        await jf.report(.progress(seconds: 11, paused: false), for: entry)
        #expect(transport.requests.map { $0.url!.path } == ["/Sessions/Playing", "/Sessions/Playing/Stopped"])
    }

    @Test func reportingSurvivesAFailingServer() async {
        let jf = source(Transport { _ in (500, Data()) })
        await jf.report(.started(seconds: 0), for: jfEntry())
        await jf.report(.played, for: jfEntry())
        await jf.report(.stopped(seconds: 9), for: jfEntry())
    }

    @Test func playbackURLs() async throws {
        let jf = source(Transport { _ in (404, Data()) })
        let original = try await jf.playback(for: jfEntry(), prefer: .original)
        #expect(original.kind == .original)
        #expect(original.fileSize == 1234)
        #expect(original.url.path == "/Videos/ITEM/stream")
        #expect(query(URLRequest(url: original.url))["static"] == "true")
        #expect(query(URLRequest(url: original.url))["mediaSourceId"] == "MS")
        let hls = try await jf.playback(for: jfEntry(), prefer: .hls)
        #expect(hls.kind == .hls)
        #expect(hls.url.path == "/Videos/ITEM/master.m3u8")
        #expect(query(URLRequest(url: hls.url))["videoCodec"] == "h264")
    }

    @Test func foreignEntriesThrow() async {
        let jf = source(Transport { _ in (404, Data()) })
        await #expect(throws: AppError.self) { try await jf.position(for: LibraryEntry(file: PutioFile(id: 5, name: "a"), match: nil, folderName: nil)) }
        await #expect(throws: AppError.self) { try await jf.position(for: jfEntry(server: "OTHER")) }
        await #expect(throws: AppError.self) { try await jf.playback(for: jfEntry(server: "OTHER"), prefer: .original) }
    }

    @Test func positionAndPlayedFromTheItem() async throws {
        let jf = source(Transport { request in
            request.url!.path == "/Items/ITEM" ? (200, fixture("item-after-progress")) : (404, Data())
        })
        let state = try await jf.position(for: jfEntry())
        #expect(state.seconds == 60)
        #expect(state.played == false)
        // "2026-10-29T21:16:16.8217283Z"
        #expect(abs((state.lastPlayedAt?.timeIntervalSince1970 ?? 0) - 1_793_308_576.82) < 0.01)
    }

    @Test func libraryItemsCarryTheServersWatchState() async throws {
        let items = try await source(libraryTransport()).library()
        // The fixtures were read before anything was played.
        #expect(items.allSatisfy { $0.progress == SourceProgress(seconds: 0, played: false) })
        let played = JellyfinItem(id: "1", name: "Film", type: "Movie", positionSeconds: 0, played: true,
                                  lastPlayedAt: Date(timeIntervalSince1970: 1000))
        let item = source(Transport { _ in (404, Data()) }).sourceItem(played, seriesTMDB: [:])
        #expect(item.progress == SourceProgress(seconds: 0, played: true, lastPlayedAt: Date(timeIntervalSince1970: 1000)))
        let started = JellyfinItem(id: "2", name: "Film", type: "Movie", positionSeconds: 600, played: false)
        #expect(source(Transport { _ in (404, Data()) }).sourceItem(started, seriesTMDB: [:]).progress?.seconds == 600)
    }

    @Test func subtitlesFromTheItemDetail() async throws {
        let jf = source(Transport { request in
            request.url!.path == "/Items/ITEM" ? (200, fixture("item-detail-sintel")) : (404, Data())
        })
        let subs = try await jf.subtitles(for: jfEntry())
        #expect(subs.map(\.language) == ["eng", "fra"])
        #expect(subs.map(\.title) == ["English", "French"])
        #expect(subs[0].url.path.hasSuffix("/Subtitles/2/0/Stream.vtt"))
        #expect(subs[0].url.path.hasPrefix("/Videos/ITEM/"))
    }
}
