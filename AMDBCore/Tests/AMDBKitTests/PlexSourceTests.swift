import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// Answers by host and path; records every request.
final class PlexTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let handler: @Sendable (URLRequest) async throws -> (Int, Data)
    init(_ handler: @escaping @Sendable (URLRequest) async throws -> (Int, Data)) { self.handler = handler }
    var requests: [URLRequest] { lock.withLock { recorded } }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { recorded.append(request) }
        let (status, data) = try await handler(request)
        return (data, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    func retire() {}
}

/// A server that says who it is (`/identity`, as `srv-aaa`) and answers everything else with `handler`: a plain-http
/// address proves who it is before it gets the token.
func plexIdentified(_ handler: @escaping @Sendable (URLRequest) async throws -> (Int, Data)) -> PlexTransport {
    PlexTransport { request in
        request.url!.path.hasSuffix("/identity") ? (200, plexFixture("identity")) : try await handler(request)
    }
}

extension PlexTransport {
    /// Every request but the identity checks.
    var calls: [URLRequest] { requests.filter { !$0.url!.path.hasSuffix("/identity") } }
}

func plexFixture(_ name: String) -> Data {
    let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/Plex")!
    return try! Data(contentsOf: url)
}

func plexQuery(_ url: URL) -> [String: String] {
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
}

let plexLocal = URL(string: "http://192.168.1.20:32400")!
let plexRemote = URL(string: "https://203-0-113-5.abc.plex.direct:32400")!
let plexRelay = URL(string: "https://relay.plex.direct:8443/media")!

let plexRecord = PlexServerRecord(
    serverID: "srv-aaa", name: "Living Room Server",
    connections: [
        PlexEndpoint(uri: plexRelay, isLocal: false, isRelay: true),
        PlexEndpoint(uri: plexRemote, isLocal: false, isRelay: false),
        PlexEndpoint(uri: plexLocal, isLocal: true, isRelay: false),
    ])

/// A server at `plexLocal` with the fixtures' libraries.
func plexLibraryResponse(_ request: URLRequest) -> (Int, Data) {
    let q = plexQuery(request.url!)
    switch request.url!.path {
    case "/identity": return (200, plexFixture("identity"))
    case "/library/sections": return (200, plexFixture("sections"))
    case "/library/sections/1/all" where q["type"] == "1": return (200, plexFixture("movies"))
    case "/library/sections/2/all" where q["type"] == "2": return (200, plexFixture("shows"))
    case "/library/sections/2/all" where q["type"] == "4": return (200, plexFixture("episodes"))
    case "/library/metadata/102": return (200, plexFixture("metadata"))
    default: return (404, Data())
    }
}

private let auth = PlexAuth(deviceName: "iPad", deviceID: "dev-1", appVersion: "1", platform: "iOS", token: nil)

private func source(_ transport: PlexTransport, server: PlexServerRecord = plexRecord, connection: URL? = plexLocal,
                    probeTimeout: Duration = .seconds(5), reverifyAfter: Duration = PlexSource.defaultReverifyAfter,
                    onConnection: @escaping @Sendable (URL) async -> Void = { _ in }) -> PlexSource {
    var server = server
    server.connection = connection
    return PlexSource(server: server, makeClient: { PlexServerClient(baseURL: $0, token: "SRVTOKEN", auth: auth, transport: transport) },
                      probeTimeout: probeTimeout, reverifyAfter: reverifyAfter, onConnection: onConnection)
}

private func pxEntry(_ ratingKey: String = "102", partKey: String? = "/library/parts/7002/1760000100/file.mkv",
                     server serverID: String = "srv-aaa", duration: Double? = 888) -> LibraryEntry {
    let file = PutioFile(id: SourceID.stable("px:\(serverID):\(ratingKey)"), name: "Sintel 4K.mkv", size: 14625077,
                         videoMetadata: duration.map { .init(duration: $0) })
    return LibraryEntry(file: file, match: nil, folderName: nil,
                        source: .plex(PlexRef(serverID: serverID, ratingKey: ratingKey, partKey: partKey, container: "mkv")))
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isOn: Bool { lock.withLock { value } }
    func set(_ on: Bool) { lock.withLock { value = on } }
}

private final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [URL] = []
    var urls: [URL] { lock.withLock { stored } }
    func add(_ url: URL) { lock.withLock { stored.append(url) } }
}

@Suite struct PlexSourceTests {
    // MARK: Library

    @Test func libraryMapsMoviesAndEpisodesWithNegativeIDs() async throws {
        let items = try await source(PlexTransport { plexLibraryResponse($0) }).library()
        // 4 movies (one without a ratingKey is skipped by the client) and 3 episodes; shows aren't videos.
        #expect(items.count == 7)
        #expect(items.allSatisfy { $0.entry.id < 0 && !$0.entry.isPutio })
        #expect(Set(items.map(\.entry.id)).count == 7)
        #expect(items.allSatisfy { $0.entry.sourceKey == .plex(serverID: "srv-aaa") })
    }

    @Test func moviesKeepFileDetailsAndKnownMatch() async throws {
        let items = try await source(PlexTransport { plexLibraryResponse($0) }).library()
        let bunny = try #require(items.first { $0.entry.file.name == "Big Buck Bunny (2008).mp4" })
        #expect(bunny.entry.id == SourceID.stable("px:srv-aaa:101"))
        #expect(bunny.entry.folderName == nil)
        #expect(bunny.entry.file.size == 276134947)
        #expect(bunny.entry.file.videoMetadata?.duration == 596)
        #expect(bunny.entry.file.startFrom == 60)
        #expect(PutioDate.parse(bunny.entry.file.createdAt) != nil)
        #expect(bunny.entry.file.createdAt == JellyfinSource.dateString(Date(timeIntervalSince1970: 1_760_000_000)))
        #expect(bunny.known == KnownMatch(tmdbID: 10378, kind: .movie))
        guard case let .plex(ref)? = bunny.entry.source else { Issue.record("no ref"); return }
        #expect(ref == PlexRef(serverID: "srv-aaa", ratingKey: "101", partKey: "/library/parts/7001/1760000000/file.mp4",
                               container: "mp4", videoCodec: "h264", audioCodec: "aac"))
        // The first Media version is the one played.
        let sintel = try #require(items.first { $0.entry.id == SourceID.stable("px:srv-aaa:102") })
        #expect(sintel.entry.file.name == "Sintel 4K.mkv")
        #expect(items.compactMap(\.known).filter { $0.kind == .movie }.map(\.tmdbID).sorted() == [10378, 45745])
        // No file path: "<title>.<container>".
        let numeric = try #require(items.first { $0.entry.id == SourceID.stable("px:srv-aaa:104") })
        #expect(numeric.entry.file.name == "Numeric Key Movie.mkv")
        #expect(numeric.known == nil)
    }

    @Test func episodesUseTheShowsTMDBIDAndFolderName() async throws {
        let items = try await source(PlexTransport { plexLibraryResponse($0) }).library()
        let episodes = items.filter { $0.entry.folderName != nil }
        #expect(episodes.count == 3)
        #expect(episodes.allSatisfy { $0.entry.folderName == "Flash Gordon" })
        let pilot = try #require(episodes.first { $0.entry.id == SourceID.stable("px:srv-aaa:301") })
        #expect(pilot.known == KnownMatch(tmdbID: 15116, kind: .tv, season: 1, episode: 1))
        let third = try #require(episodes.first { $0.entry.id == SourceID.stable("px:srv-aaa:303") })
        #expect(third.known == KnownMatch(tmdbID: 15116, kind: .tv, season: 1, episode: 3))
        // No episode number: matched by name instead.
        let special = try #require(episodes.first { $0.entry.id == SourceID.stable("px:srv-aaa:302") })
        #expect(special.known == nil)
    }

    @Test func episodeOfAShowWithoutTMDBHasNoMatch() async throws {
        let transport = PlexTransport { request in
            if request.url!.path == "/library/sections/2/all", plexQuery(request.url!)["type"] == "2" {
                return (200, plexFixture("empty-section"))
            }
            return plexLibraryResponse(request)
        }
        let items = try await source(transport).library()
        #expect(items.filter { $0.entry.folderName != nil }.allSatisfy { $0.known == nil })
    }

    @Test func libraryItemsCarryTheServersWatchState() async throws {
        let items = try await source(PlexTransport { plexLibraryResponse($0) }).library()
        func progress(_ key: String) -> SourceProgress? { items.first { $0.entry.id == SourceID.stable("px:srv-aaa:\(key)") }?.progress }
        #expect(progress("101") == SourceProgress(seconds: 60, played: false, lastPlayedAt: Date(timeIntervalSince1970: 1_760_500_000)))
        #expect(progress("102") == SourceProgress(seconds: 0, played: true))
        #expect(progress("103") == SourceProgress(seconds: 0, played: false))
        #expect(progress("301") == SourceProgress(seconds: 0, played: true, lastPlayedAt: Date(timeIntervalSince1970: 1_760_600_000)))
        #expect(progress("302")?.seconds == 420)
    }

    @MainActor @Test func positionsFlowIntoTheLibrary() async throws {
        let store = LocalStore(fileURL: nil)
        let library = LibraryIndex(store: store)
        library.configure(sources: [source(PlexTransport { plexLibraryResponse($0) })], putio: nil, catalog: FakeCatalog())
        await library.refresh()
        #expect(library.resumeSeconds(fileID: SourceID.stable("px:srv-aaa:101")) == 60)
        #expect(library.isWatched(fileID: SourceID.stable("px:srv-aaa:102")))
        #expect(!library.isWatched(fileID: SourceID.stable("px:srv-aaa:103")))
    }

    // MARK: Connection choice

    @Test func picksLocalThenRemoteThenRelayAndRemembersTheWinner() async throws {
        let remembered = Recorder()
        // The local address doesn't answer; the remote one does.
        let transport = PlexTransport { request in
            if request.url!.host() == plexLocal.host() { throw URLError(.cannotConnectToHost) }
            return plexLibraryResponse(request)
        }
        let px = source(transport, connection: nil, onConnection: { remembered.add($0) })
        let items = try await px.library()
        #expect(items.count == 7)
        let identities = transport.requests.filter { $0.url!.path.hasSuffix("/identity") }.map { $0.url!.host()! }
        #expect(identities == [plexLocal.host()!, plexRemote.host()!])
        #expect(remembered.urls == [plexRemote])
        #expect(transport.requests.last?.url?.host() == plexRemote.host())
    }

    @Test func relayIsTheLastResort() async throws {
        let transport = PlexTransport { request in
            guard request.url!.host() == plexRelay.host() else { throw URLError(.timedOut) }
            if request.url!.path == "/media/identity" { return (200, plexFixture("identity")) }
            return (404, Data())
        }
        let remembered = Recorder()
        let px = source(transport, connection: nil, onConnection: { remembered.add($0) })
        _ = try? await px.library()
        #expect(transport.requests.filter { $0.url!.path.hasSuffix("/identity") }.map { $0.url!.host()! }
                == [plexLocal.host()!, plexRemote.host()!, plexRelay.host()!])
        #expect(remembered.urls == [plexRelay])
    }

    @Test func aDifferentServerAtTheAddressIsSkipped() async throws {
        let transport = PlexTransport { request in
            if request.url!.host() == plexLocal.host(), request.url!.path == "/identity" {
                return (200, Data(#"{"MediaContainer":{"machineIdentifier":"someone-else"}}"#.utf8))
            }
            return plexLibraryResponse(request)
        }
        let remembered = Recorder()
        _ = try await source(transport, connection: nil, onConnection: { remembered.add($0) }).library()
        #expect(remembered.urls == [plexRemote])
    }

    @Test func aProbeThatHangsGivesUpAfterTheTimeout() async throws {
        let transport = PlexTransport { request in
            if request.url!.host() == plexLocal.host() { try await Task.sleep(for: .seconds(30)) }
            return plexLibraryResponse(request)
        }
        let remembered = Recorder()
        let clock = ContinuousClock()
        let started = clock.now
        _ = try await source(transport, connection: nil, probeTimeout: .milliseconds(100), onConnection: { remembered.add($0) }).library()
        #expect(clock.now - started < .seconds(5))
        #expect(remembered.urls == [plexRemote])
    }

    @Test func aNetworkFailureRepicksTheConnection() async throws {
        // Remembered: the local address, which has stopped answering (left home).
        let transport = PlexTransport { request in
            if request.url!.host() == plexLocal.host() { throw URLError(.networkConnectionLost) }
            return plexLibraryResponse(request)
        }
        let remembered = Recorder()
        let px = source(transport, connection: plexLocal, onConnection: { remembered.add($0) })
        let items = try await px.library()
        #expect(items.count == 7)
        #expect(remembered.urls == [plexRemote])
        // The next read goes straight to the new one.
        let before = transport.requests.count
        _ = try await px.library()
        // (A background probe may look at the local address again; reads stay on the remote one.)
        #expect(transport.requests[before...].filter { !$0.url!.path.hasSuffix("/identity") }
            .allSatisfy { $0.url!.host() == plexRemote.host() })
    }

    @Test func aServerErrorDoesntRepick() async throws {
        let transport = PlexTransport { request in
            request.url!.path == "/library/sections" ? (500, Data()) : plexLibraryResponse(request)
        }
        await #expect(throws: AppError.http(service: "plex", status: 500)) {
            try await source(transport).library()
        }
        // The plain-http address proves who it is once; the error isn't taken for a lost address (no other is probed).
        #expect(transport.requests.filter { $0.url!.path.hasSuffix("/identity") }.map { $0.url!.host() } == [plexLocal.host()])
    }

    @Test func noConnectionAnsweringFails() async {
        let transport = PlexTransport { _ in throw URLError(.cannotConnectToHost) }
        await #expect(throws: AppError.self) { try await source(transport, connection: nil).library() }
    }

    // MARK: Playback

    @Test func playbackURLs() async throws {
        let px = source(plexIdentified { _ in (404, Data()) })
        let original = try await px.playback(for: pxEntry(), prefer: .original)
        #expect(original.kind == .original)
        #expect(original.fileSize == 14625077)
        #expect(original.url.absoluteString == "http://192.168.1.20:32400/library/parts/7002/1760000100/file.mkv?X-Plex-Token=SRVTOKEN")
        let hls = try await px.playback(for: pxEntry(), prefer: .hls)
        #expect(hls.kind == .hls)
        #expect(hls.url.path == "/video/:/transcode/universal/start.m3u8")
        #expect(plexQuery(hls.url)["path"] == "/library/metadata/102")
        #expect(plexQuery(hls.url)["X-Plex-Token"] == "SRVTOKEN")
        // One session per playback: asked again while it plays, the same one.
        let again = try await px.playback(for: pxEntry(), prefer: .hls)
        #expect(plexQuery(again.url)["session"] == plexQuery(hls.url)["session"])
        #expect(UUID(uuidString: plexQuery(hls.url)["session"] ?? "") != nil)
    }

    @Test func aNewPlaybackGetsANewTranscodeSession() async throws {
        let px = source(plexIdentified { _ in (200, Data()) })
        let first = try await px.playback(for: pxEntry(), prefer: .hls)
        await px.report(.stopped(seconds: 10), for: pxEntry())
        let second = try await px.playback(for: pxEntry(), prefer: .hls)
        #expect(plexQuery(first.url)["session"] != plexQuery(second.url)["session"])
    }

    @Test func overTheRelayTheOriginalIsATranscodeAt720p() async throws {
        let px = source(PlexTransport { _ in (404, Data()) }, connection: plexRelay)
        let playback = try await px.playback(for: pxEntry(), prefer: .original)
        #expect(playback.kind == .hls)
        #expect(playback.url.path == "/media/video/:/transcode/universal/start.m3u8")
        let query = plexQuery(playback.url)
        #expect(query["maxVideoBitrate"] == "2000" && query["videoResolution"] == "1280x720")
        #expect(query["path"] == "/library/metadata/102" && query["X-Plex-Token"] == "SRVTOKEN")
        // Asked for the transcode, the same caps.
        let hls = try await px.playback(for: pxEntry(), prefer: .hls)
        #expect(plexQuery(hls.url)["maxVideoBitrate"] == "2000")
        // A transcode isn't the file: no OpenSubtitles hash of it.
        let hashed = PlexTransport { _ in (200, Data(count: 65536)) }
        #expect(await PutioSubtitleSource.hasher(of: px, entry: pxEntry(), transport: hashed)?() == nil)
        #expect(hashed.requests.isEmpty)
        // It's a transcode session: reports carry it and the stop ends it.
        let transport = plexIdentified { _ in (200, Data()) }
        let relayed = source(transport, connection: plexRelay)
        let stream = try await relayed.playback(for: pxEntry(), prefer: .original)
        await relayed.report(.stopped(seconds: 5), for: pxEntry())
        #expect(transport.calls.last?.url?.path == "/media/video/:/transcode/universal/stop")
        #expect(plexQuery(transport.calls.last!.url!)["session"] == plexQuery(stream.url)["session"])
    }

    @Test func overADirectRemoteAddressTheOriginalStays() async throws {
        let px = source(PlexTransport { _ in (404, Data()) }, connection: plexRemote)
        let playback = try await px.playback(for: pxEntry(), prefer: .original)
        #expect(playback.kind == .original)
        #expect(playback.url.absoluteString == "https://203-0-113-5.abc.plex.direct:32400/library/parts/7002/1760000100/file.mkv?X-Plex-Token=SRVTOKEN")
        let hls = try await px.playback(for: pxEntry(), prefer: .hls)
        #expect(plexQuery(hls.url)["maxVideoBitrate"] == nil && plexQuery(hls.url)["videoResolution"] == nil)
    }

    @Test func theTranscodeKnowsTheFilesVideoCodec() async throws {
        let px = source(PlexTransport { _ in (404, Data()) }, connection: plexRemote)
        func entry(_ codec: String) -> LibraryEntry {
            let file = PutioFile(id: SourceID.stable("px:srv-aaa:102"), name: "x.mkv")
            return LibraryEntry(file: file, match: nil, folderName: nil, source: .plex(PlexRef(
                serverID: "srv-aaa", ratingKey: "102", partKey: "/library/parts/1/2/x.mkv", container: "mkv", videoCodec: codec)))
        }
        #expect(plexQuery(try await px.playback(for: entry("hevc"), prefer: .hls).url)["directStream"] == "0")
        #expect(plexQuery(try await px.playback(for: entry("h264"), prefer: .hls).url)["directStream"] == "1")
    }

    @Test func originalWithoutAPartFails() async {
        let px = source(plexIdentified { _ in (404, Data()) })
        await #expect(throws: AppError.self) { try await px.playback(for: pxEntry(partKey: nil), prefer: .original) }
    }

    @Test func foreignEntriesThrow() async {
        let px = source(plexIdentified { _ in (404, Data()) })
        await #expect(throws: AppError.self) {
            try await px.position(for: LibraryEntry(file: PutioFile(id: 5, name: "a"), match: nil, folderName: nil))
        }
        await #expect(throws: AppError.self) { try await px.position(for: pxEntry(server: "OTHER")) }
        await #expect(throws: AppError.self) { try await px.playback(for: pxEntry(server: "OTHER"), prefer: .original) }
    }

    // MARK: Reports

    @Test func reportsGoToTimelineAndScrobbleOnce() async throws {
        let transport = plexIdentified { _ in (200, Data()) }
        let px = source(transport)
        let entry = pxEntry()
        await px.report(.started(seconds: 5), for: entry)
        await px.report(.progress(seconds: 30, paused: true), for: entry)
        await px.report(.progress(seconds: 31, paused: false), for: entry)
        await px.report(.played, for: entry)
        await px.report(.played, for: entry)
        await px.report(.stopped(seconds: 40), for: entry)
        await px.report(.progress(seconds: 41, paused: false), for: entry)
        let r = transport.calls
        #expect(r.map { $0.url!.path } == ["/:/timeline", "/:/timeline", "/:/timeline", "/:/scrobble", "/:/timeline"])
        let timelines = r.filter { $0.url!.path == "/:/timeline" }.map { plexQuery($0.url!) }
        #expect(timelines.map { $0["state"] } == ["playing", "paused", "playing", "stopped"])
        #expect(timelines.map { $0["time"] } == ["5000", "30000", "31000", "40000"])
        #expect(timelines.allSatisfy { $0["duration"] == "888000" && $0["ratingKey"] == "102" })
        #expect(plexQuery(r[3].url!)["key"] == "102")
        #expect(r.allSatisfy { $0.value(forHTTPHeaderField: "X-Plex-Token") == "SRVTOKEN" })
    }

    /// Mark as Watched / Unwatched: scrobble or unscrobble, every time (not once per playback).
    @Test func markingPlayedAndUnplayedByHand() async {
        let transport = plexIdentified { _ in (200, Data()) }
        let px = source(transport)
        await px.setPlayed(true, for: pxEntry())
        await px.setPlayed(false, for: pxEntry())
        await px.setPlayed(true, for: pxEntry())
        let r = transport.calls
        #expect(r.map { $0.url!.path } == ["/:/scrobble", "/:/unscrobble", "/:/scrobble"])
        #expect(r.allSatisfy { plexQuery($0.url!)["key"] == "102" })
    }

    @Test func aRewatchScrobblesAgain() async {
        let transport = plexIdentified { _ in (200, Data()) }
        let px = source(transport)
        await px.report(.started(seconds: 0), for: pxEntry())
        await px.report(.played, for: pxEntry())
        await px.report(.stopped(seconds: 880), for: pxEntry())
        await px.report(.started(seconds: 0), for: pxEntry())
        await px.report(.played, for: pxEntry())
        #expect(transport.calls.filter { $0.url!.path == "/:/scrobble" }.count == 2)
    }

    @Test func noScrobbleWhenTheServerAlreadyCountedTheView() async {
        // The server marks an item played once a timeline passes about 90%: a scrobble on top would be a second view.
        let transport = plexIdentified { _ in (200, Data()) }
        let px = source(transport)
        await px.report(.started(seconds: 0), for: pxEntry())
        await px.report(.progress(seconds: 800, paused: false), for: pxEntry())   // 90.1% of 888 s
        await px.report(.played, for: pxEntry())
        await px.report(.stopped(seconds: 820), for: pxEntry())
        #expect(transport.calls.map { $0.url!.path } == ["/:/timeline", "/:/timeline", "/:/timeline"])
    }

    @Test func theStopAfterASkippedScrobbleSendsTheRealLastPosition() async {
        let transport = plexIdentified { _ in (200, Data()) }
        let px = source(transport)
        await px.report(.started(seconds: 0), for: pxEntry())
        await px.report(.progress(seconds: 820, paused: false), for: pxEntry())
        await px.report(.played, for: pxEntry())
        await px.report(.stopped(seconds: 0), for: pxEntry())   // watched to the end: the session says 0
        let times = transport.calls.filter { $0.url!.path == "/:/timeline" }.map { plexQuery($0.url!) }
        #expect(times.last?["state"] == "stopped")
        #expect(times.last?["time"] == "820000")
    }

    @Test func scrobblesWhenTheLastTimelineWasShortOfNinetyPercent() async {
        let transport = plexIdentified { _ in (200, Data()) }
        let px = source(transport)
        await px.report(.started(seconds: 0), for: pxEntry())
        await px.report(.progress(seconds: 790, paused: false), for: pxEntry())   // 89%
        await px.report(.played, for: pxEntry())
        #expect(transport.calls.filter { $0.url!.path == "/:/scrobble" }.count == 1)
    }

    @Test func aTimelineTheServerRefusedDoesntCountAsReported() async {
        let transport = plexIdentified { request in request.url!.path == "/:/timeline" ? (500, Data()) : (200, Data()) }
        let px = source(transport)
        await px.report(.started(seconds: 0), for: pxEntry())
        await px.report(.progress(seconds: 850, paused: false), for: pxEntry())
        await px.report(.played, for: pxEntry())
        #expect(transport.calls.filter { $0.url!.path == "/:/scrobble" }.count == 1)
    }

    @Test func progressWithoutASessionIsDropped() async {
        let transport = plexIdentified { _ in (200, Data()) }
        await source(transport).report(.progress(seconds: 3, paused: false), for: pxEntry())
        #expect(transport.calls.isEmpty)
    }

    @Test func reportingSurvivesAFailingServer() async {
        let px = source(plexIdentified { _ in (500, Data()) })
        await px.report(.started(seconds: 0), for: pxEntry())
        await px.report(.played, for: pxEntry())
        await px.report(.stopped(seconds: 9), for: pxEntry())
    }

    // MARK: Position and subtitles (from the item's metadata)

    @Test func positionFromTheMetadata() async throws {
        let transport = plexIdentified { request in
            request.url!.path == "/library/metadata/101"
                ? (200, Data(#"{"MediaContainer":{"Metadata":[{"ratingKey":"101","title":"Big Buck Bunny","viewOffset":125000,"viewCount":1,"lastViewedAt":1760700000}]}}"#.utf8))
                : (404, Data())
        }
        let state = try await source(transport).position(for: pxEntry("101"))
        #expect(state == SourceProgress(seconds: 125, played: true, lastPlayedAt: Date(timeIntervalSince1970: 1_760_700_000)))
    }

    @Test func subtitlesAreTheExternalStreams() async throws {
        let px = source(PlexTransport { plexLibraryResponse($0) })
        let subs = try await px.subtitles(for: pxEntry())
        #expect(subs.map(\.id) == ["12", "14"])
        #expect(subs.map(\.language) == ["eng", "spa"])
        #expect(subs.map(\.title) == ["English (SRT External)", "Spanish (SRT External)"])
        #expect(subs.map(\.isForced) == [false, true])
        #expect(subs[0].url.absoluteString == "http://192.168.1.20:32400/library/streams/12?X-Plex-Token=SRVTOKEN")
    }

    // MARK: Fix 1: tokenless probes, going back home, retries

    @Test func probesCarryNoToken() async throws {
        let transport = PlexTransport { plexLibraryResponse($0) }
        _ = try await source(transport, connection: nil).library()
        let probes = transport.requests.filter { $0.url!.path == "/identity" }
        #expect(!probes.isEmpty)
        #expect(probes.allSatisfy { $0.value(forHTTPHeaderField: "X-Plex-Token") == nil && plexQuery($0.url!)["X-Plex-Token"] == nil })
        #expect(transport.requests.filter { $0.url!.path == "/library/sections" }
            .allSatisfy { $0.value(forHTTPHeaderField: "X-Plex-Token") == "SRVTOKEN" })
    }

    @Test func httpsAddressesAreTriedBeforeHttpWithinAClass() async throws {
        let http = URL(string: "http://192.168.1.20:32400")!
        let https = URL(string: "https://192-168-1-20.abc.plex.direct:32400")!
        let record = PlexServerRecord(serverID: "srv-aaa", name: "S", connections: [
            PlexEndpoint(uri: http, isLocal: true, isRelay: false), PlexEndpoint(uri: https, isLocal: true, isRelay: false)])
        #expect(record.preferredConnections.map(\.uri) == [https, http])
    }

    @Test func httpsGetsAHeadStartOverAFasterHttpAddress() async throws {
        let http = URL(string: "http://192.168.1.20:32400")!
        let https = URL(string: "https://192-168-1-20.abc.plex.direct:32400")!
        let record = PlexServerRecord(serverID: "srv-aaa", name: "S", connections: [
            PlexEndpoint(uri: http, isLocal: true, isRelay: false), PlexEndpoint(uri: https, isLocal: true, isRelay: false)])
        // http answers at once; https takes 100 ms, inside the head start.
        let transport = PlexTransport { request in
            if request.url!.host() == https.host() { try await Task.sleep(for: .milliseconds(100)) }
            return plexLibraryResponse(request)
        }
        let remembered = Recorder()
        _ = try await source(transport, server: record, connection: nil, onConnection: { remembered.add($0) }).library()
        #expect(remembered.urls == [https])
    }

    @Test func httpStillAnswersWhenHttpsIsDown() async throws {
        let http = URL(string: "http://192.168.1.20:32400")!
        let https = URL(string: "https://192-168-1-20.abc.plex.direct:32400")!
        let record = PlexServerRecord(serverID: "srv-aaa", name: "S", connections: [
            PlexEndpoint(uri: http, isLocal: true, isRelay: false), PlexEndpoint(uri: https, isLocal: true, isRelay: false)])
        let transport = PlexTransport { request in
            if request.url!.host() == https.host() { throw URLError(.cannotConnectToHost) }
            return plexLibraryResponse(request)
        }
        let remembered = Recorder()
        _ = try await source(transport, server: record, connection: nil, onConnection: { remembered.add($0) }).library()
        #expect(remembered.urls == [http])
    }

    @Test func rememberedRemoteGoesBackToLocalOnceItAnswers() async throws {
        let remembered = Recorder()
        let transport = PlexTransport { plexLibraryResponse($0) }   // everything answers
        let px = source(transport, connection: plexRemote, onConnection: { remembered.add($0) })
        _ = try await px.library()
        for _ in 0..<100 where remembered.urls.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        #expect(remembered.urls == [plexLocal])
        let before = transport.requests.count
        _ = try await px.library()
        #expect(transport.requests[before...].filter { $0.url!.path == "/library/sections" }.allSatisfy { $0.url!.host() == plexLocal.host() })
    }

    @Test func aRememberedLocalAddressIsVerifiedOnceAndKeptWithoutProbingOthers() async throws {
        let transport = PlexTransport { plexLibraryResponse($0) }
        let remembered = Recorder()
        let px = source(transport, connection: plexLocal, onConnection: { remembered.add($0) })
        _ = try await px.library()
        _ = try await px.library()
        try await Task.sleep(for: .milliseconds(100))
        // Plain http: it proves who it is once before the token goes to it, then not again within the 10 minutes; no
        // other address is probed and the local one stays.
        let identities = transport.requests.filter { $0.url!.path == "/identity" }
        #expect(identities.map { $0.url!.host() } == [plexLocal.host()])
        #expect(transport.requests.first?.url?.path == "/identity")
        #expect(remembered.urls.isEmpty)
    }

    @Test func aRememberedHttpsAddressIsntReverified() async throws {
        let https = URL(string: "https://192-168-1-20.abc.plex.direct:32400")!
        let record = PlexServerRecord(serverID: "srv-aaa", name: "S", connections: [PlexEndpoint(uri: https, isLocal: true, isRelay: false)])
        let transport = PlexTransport { plexLibraryResponse($0) }
        _ = try await source(transport, server: record, connection: https).library()
        // TLS vouches for it.
        #expect(!transport.requests.contains { $0.url!.path == "/identity" })
    }

    @Test func aRememberedHttpAddressThatIsAnotherServerIsReplacedWithoutTheToken() async throws {
        // Away from home, someone else's server answers at the home address.
        let transport = PlexTransport { request in
            if request.url!.host() == plexLocal.host() {
                return request.url!.path == "/identity"
                    ? (200, Data(#"{"MediaContainer":{"machineIdentifier":"someone-else"}}"#.utf8)) : (200, Data())
            }
            return plexLibraryResponse(request)
        }
        let remembered = Recorder()
        let items = try await source(transport, connection: plexLocal, onConnection: { remembered.add($0) }).library()
        #expect(items.count == 7)
        #expect(remembered.urls == [plexRemote])
        let toLocal = transport.requests.filter { $0.url!.host() == plexLocal.host() }
        #expect(toLocal.allSatisfy { $0.url!.path == "/identity" && $0.value(forHTTPHeaderField: "X-Plex-Token") == nil })
    }

    @Test func aPlainHttpAddressIsReverifiedOnceTheCheckIsOld() async throws {
        let transport = PlexTransport { plexLibraryResponse($0) }
        let px = source(transport, connection: plexLocal, reverifyAfter: .milliseconds(50))
        _ = try await px.library()
        _ = try await px.library()
        #expect(transport.requests.filter { $0.url!.path == "/identity" }.count == 1)
        try await Task.sleep(for: .milliseconds(120))
        let before = transport.requests.count
        _ = try await px.library()
        #expect(transport.requests[before].url!.path == "/identity")
        #expect(transport.requests.filter { $0.url!.path == "/identity" }.count == 2)
    }

    @Test func aPlainHttpAddressIsReverifiedAfterANetworkFailure() async throws {
        let down = Flag()
        let transport = PlexTransport { request in
            if down.isOn { throw URLError(.networkConnectionLost) }
            return plexLibraryResponse(request)
        }
        let px = source(transport, connection: plexLocal, probeTimeout: .milliseconds(200))
        _ = try await px.library()
        down.set(true)
        _ = try? await px.library()
        down.set(false)
        let before = transport.requests.count
        _ = try await px.library()
        // Before the token goes out again, the address says who it is.
        #expect(transport.requests[before].url!.path == "/identity")
        #expect(transport.requests[before].value(forHTTPHeaderField: "X-Plex-Token") == nil)
    }

    // MARK: Plain http only at home

    @Test func plainHttpAwayFromHomeIsLeftOut() async throws {
        let httpRemote = URL(string: "http://203.0.113.5:32400")!
        let httpRelay = URL(string: "http://relay.example:8080")!
        let record = PlexServerRecord(serverID: "srv-aaa", name: "S", connections: [
            PlexEndpoint(uri: httpRelay, isLocal: false, isRelay: true),
            PlexEndpoint(uri: httpRemote, isLocal: false, isRelay: false),
            PlexEndpoint(uri: plexRemote, isLocal: false, isRelay: false),
            PlexEndpoint(uri: plexRelay, isLocal: false, isRelay: true),
            PlexEndpoint(uri: plexLocal, isLocal: true, isRelay: false),
        ])
        #expect(record.preferredConnections.map(\.uri) == [plexLocal, plexRemote, plexRelay])
        // One remembered from before isn't used: another address is picked.
        let transport = PlexTransport { request in
            if request.url!.host() == plexLocal.host() { throw URLError(.cannotConnectToHost) }
            return plexLibraryResponse(request)
        }
        let remembered = Recorder()
        _ = try await source(transport, server: record, connection: httpRemote, onConnection: { remembered.add($0) }).library()
        #expect(!transport.requests.contains { $0.url!.host() == httpRemote.host() || $0.url!.host() == httpRelay.host() })
        #expect(remembered.urls == [plexRemote])
    }

    @Test func theBackgroundProbeDoesntBlockTheRead() async throws {
        let transport = PlexTransport { request in
            if request.url!.path == "/identity" { try await Task.sleep(for: .seconds(30)) }
            return plexLibraryResponse(request)
        }
        let clock = ContinuousClock()
        let started = clock.now
        _ = try await source(transport, connection: plexRemote).library()
        #expect(clock.now - started < .seconds(3))
    }

    @Test func playbackAndPositionRepickOnceOnANetworkError() async throws {
        let transport = PlexTransport { request in
            if request.url!.host() == plexLocal.host() { throw URLError(.networkConnectionLost) }
            return plexLibraryResponse(request)
        }
        let px = source(transport, connection: plexLocal)
        let state = try await px.position(for: pxEntry())
        #expect(state.seconds == 0)
        let subs = try await px.subtitles(for: pxEntry())
        #expect(subs.count == 2)
        #expect(subs[0].url.host() == plexRemote.host())
        await px.report(.started(seconds: 1), for: pxEntry())
        #expect(transport.requests.last?.url?.path == "/:/timeline")
        #expect(transport.requests.last?.url?.host() == plexRemote.host())
    }

    @Test func aSlowFirstAddressDoesntDelayTheOthers() async throws {
        let slow = URL(string: "https://slow.abc.plex.direct:32400")!
        let fast = URL(string: "https://fast.abc.plex.direct:32400")!
        let record = PlexServerRecord(serverID: "srv-aaa", name: "S", connections: [
            PlexEndpoint(uri: slow, isLocal: false, isRelay: false), PlexEndpoint(uri: fast, isLocal: false, isRelay: false)])
        let transport = PlexTransport { request in
            if request.url!.host() == slow.host() { try await Task.sleep(for: .seconds(30)) }
            return plexLibraryResponse(request)
        }
        let remembered = Recorder()
        let clock = ContinuousClock()
        let started = clock.now
        _ = try await source(transport, server: record, connection: nil, probeTimeout: .seconds(5),
                             onConnection: { remembered.add($0) }).library()
        #expect(clock.now - started < .seconds(2))
        #expect(remembered.urls == [fast])
    }

    // MARK: Fix 1: HLS sessions and durations

    @Test func hlsPlaybackTiesTimelineToTheTranscodeAndStopsIt() async throws {
        let transport = plexIdentified { _ in (200, Data()) }
        let px = source(transport)
        let hls = try await px.playback(for: pxEntry(), prefer: .hls)
        let session = try #require(plexQuery(hls.url)["session"])
        await px.report(.started(seconds: 0), for: pxEntry())
        await px.report(.progress(seconds: 5, paused: false), for: pxEntry())
        await px.report(.stopped(seconds: 9), for: pxEntry())
        let timelines = transport.calls.filter { $0.url!.path == "/:/timeline" }.map { plexQuery($0.url!) }
        #expect(timelines.count == 3)
        #expect(timelines.allSatisfy { $0["X-Plex-Session-Identifier"] == session })
        let stop = try #require(transport.calls.last)
        #expect(stop.url!.path == "/video/:/transcode/universal/stop")
        #expect(plexQuery(stop.url!)["session"] == session)
        #expect(stop.value(forHTTPHeaderField: "X-Plex-Token") == "SRVTOKEN")
    }

    @Test func directPlaybackSendsNoSessionAndNoStop() async {
        let transport = plexIdentified { _ in (200, Data()) }
        let px = source(transport)
        await px.report(.started(seconds: 0), for: pxEntry())
        await px.report(.stopped(seconds: 9), for: pxEntry())
        #expect(transport.calls.allSatisfy { $0.url!.path == "/:/timeline" && plexQuery($0.url!)["X-Plex-Session-Identifier"] == nil })
    }

    @Test func unknownDurationIsLeftOut() async {
        let transport = plexIdentified { _ in (200, Data()) }
        let px = source(transport)
        await px.report(.started(seconds: 0), for: pxEntry(duration: nil))
        await px.report(.progress(seconds: 1, paused: false), for: pxEntry(duration: 0))
        #expect(transport.calls.count == 2)
        #expect(transport.calls.allSatisfy { plexQuery($0.url!)["duration"] == nil })
    }
}
