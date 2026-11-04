import Foundation
import Testing
@testable import AMDBCore

private func fixture(_ name: String) throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/Plex"))
    return try Data(contentsOf: url)
}

private func auth(token: String? = nil, deviceName: String = "iPad") -> PlexAuth {
    PlexAuth(deviceName: deviceName, deviceID: "dev-1", appVersion: "1.2", platform: "iOS", token: token)
}
private func plexTV(_ transport: StubTransport, token: String? = nil, deviceName: String = "iPad") -> PlexClient {
    PlexClient(auth: auth(token: token, deviceName: deviceName), transport: transport)
}
private let base = URL(string: "http://192.168.1.20:32400")!
private func server(_ transport: StubTransport, base: URL = base) -> PlexServerClient {
    PlexServerClient(baseURL: base, token: "SRVTOKEN", auth: auth(token: "ACCOUNT"), transport: transport)
}
private func respond(_ pairs: [String: String]) throws -> StubTransport {
    let bodies = try pairs.mapValues { try fixture($0) }
    return StubTransport { request in
        guard let body = bodies[request.url!.path] else { return (404, Data()) }
        return (200, body)
    }
}

@Suite struct PlexClientTests {
    // MARK: plex.tv

    @Test func startPin() async throws {
        let stub = try respond(["/api/v2/pins": "pin"])
        let pin = try await plexTV(stub).startPin()
        #expect(pin == PlexPin(id: 1_234_567_890, code: "AB12"))
        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://plex.tv/api/v2/pins")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Product") == "Putio and Chill")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Version") == "1.2")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Client-Identifier") == "dev-1")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Platform") == "iOS")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Device-Name") == "iPad")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Token") == nil)
    }

    @Test func checkPinIsNilUntilClaimed() async throws {
        let waiting = StubTransport { _ in (200, try fixture("pin")) }
        #expect(try await plexTV(waiting).checkPin(1_234_567_890) == nil)
        let request = try #require(waiting.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "https://plex.tv/api/v2/pins/1234567890")
        let claimed = StubTransport { _ in (200, try fixture("pin-claimed")) }
        #expect(try await plexTV(claimed).checkPin(1_234_567_890) == "ACCOUNTTOKEN")
    }

    @Test func userDecodes() async throws {
        let stub = try respond(["/api/v2/user": "user"])
        let user = try await plexTV(stub, token: "ACCOUNT").user()
        #expect(user == PlexUser(username: "amir", uuid: "0123456789abcdef"))
        #expect(stub.requests.first?.value(forHTTPHeaderField: "X-Plex-Token") == "ACCOUNT")
    }

    @Test func serversKeepOnlyServersAndTheirConnections() async throws {
        let stub = try respond(["/api/v2/resources": "resources"])
        let servers = try await plexTV(stub, token: "ACCOUNT").servers()
        let request = try #require(stub.requests.first)
        #expect(request.queryItems["includeHttps"] == "1" && request.queryItems["includeRelay"] == "1")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Version") == "1.2")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Platform") == "iOS")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Device-Name") == "iPad")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Token") == "ACCOUNT")
        #expect(servers.map(\.clientIdentifier) == ["srv-aaa", "srv-bbb"])
        let home = servers[0]
        #expect(home.name == "Living Room Server")
        #expect(home.accessToken == "SERVERTOKEN-A")
        #expect(home.connections.map(\.uri.absoluteString) == [
            "http://192.168.1.20:32400", "https://203-0-113-5.abc.plex.direct:32400", "https://relay.plex.direct:8443/media",
        ])
        #expect(home.connections.map(\.isLocal) == [true, false, false])
        #expect(home.connections.map(\.isRelay) == [false, false, true])
        #expect(home.connections[0].port == 32400 && home.connections[0].protocolName == "http")
        // A connection with a bad uri is dropped, the server stays.
        #expect(servers[1].connections.count == 1)
    }

    @Test func plexTVUnauthorized() async {
        let stub = StubTransport(status: 401, json: "{}")
        await #expect(throws: AppError.unauthorized(service: "plex")) { try await plexTV(stub).user() }
    }

    // MARK: Headers

    @Test func headersSurviveAwkwardDeviceNames() async throws {
        let stub = try respond(["/api/v2/user": "user"])
        _ = try await plexTV(stub, deviceName: "Amir’s \"iPad\"\n").user()
        let value = try #require(stub.requests.first?.value(forHTTPHeaderField: "X-Plex-Device-Name"))
        #expect(value == "Amir's \"iPad\"")
        #expect(value.unicodeScalars.allSatisfy { $0.isASCII && $0.value >= 0x20 })
        #expect(PlexHeaders.safe("Café ☃ iPad\r\n") == "Cafe  iPad")
    }

    @Test func aDeviceNameWithNothingLeftIsTheAppsName() async throws {
        let stub = try respond(["/api/v2/user": "user"])
        _ = try await plexTV(stub, deviceName: "☃📺 \n").user()
        #expect(stub.requests.first?.value(forHTTPHeaderField: "X-Plex-Device-Name") == "Putio and Chill")
        #expect(PlexHeaders.deviceName("") == "Putio and Chill")
        #expect(PlexHeaders.deviceName("  ") == "Putio and Chill")
        #expect(PlexHeaders.deviceName("Amir’s iPad") == "Amir's iPad")
    }

    // MARK: Server

    @Test func identity() async throws {
        let stub = try respond(["/identity": "identity"])
        let identity = try await server(stub).identity()
        #expect(identity == PlexIdentity(machineIdentifier: "srv-aaa", version: "1.41.0.8992-8463ad060"))
        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "http://192.168.1.20:32400/identity")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Token") == nil)  // probes go out tokenless
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Client-Identifier") == "dev-1")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Version") == "1.2")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Platform") == "iOS")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Device-Name") == "iPad")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Product") == "Putio and Chill")
    }

    @Test func sectionsKeepMoviesAndShows() async throws {
        let stub = try respond(["/library/sections": "sections"])
        let sections = try await server(stub).sections()
        #expect(sections == [PlexSection(key: "1", title: "Movies", type: "movie"), PlexSection(key: "2", title: "TV Shows", type: "show")])
    }

    @Test func moviesDecode() async throws {
        let stub = try respond(["/library/sections/1/all": "movies"])
        let items = try await server(stub).items(sectionKey: "1", type: .movie)
        let query = try #require(stub.requests.first?.queryItems)
        #expect(query["type"] == "1" && query["includeGuids"] == "1")
        #expect(query["X-Plex-Container-Start"] == "0" && query["X-Plex-Container-Size"] == "500")
        #expect(items.map(\.ratingKey) == ["101", "102", "103", "104"])  // the entry without a ratingKey is skipped

        let bunny = items[0]
        #expect(bunny.title == "Big Buck Bunny" && bunny.year == 2008 && bunny.type == "movie")
        #expect(bunny.tmdbID == 10378 && bunny.imdbID == "tt1254207")
        #expect(bunny.runTimeSeconds == 596)
        #expect(bunny.positionSeconds == 60 && bunny.viewCount == 0 && !bunny.played)
        #expect(bunny.addedAt == Date(timeIntervalSince1970: 1_760_000_000))
        #expect(bunny.lastViewedAt == Date(timeIntervalSince1970: 1_760_500_000))
        #expect(bunny.media?.container == "mp4" && bunny.media?.videoCodec == "h264" && bunny.media?.audioCodec == "aac")
        #expect(bunny.media?.partKey == "/library/parts/7001/1760000000/file.mp4")
        #expect(bunny.media?.size == 276_134_947)
        #expect(bunny.media?.subtitles.isEmpty == true)

        // Two Media versions: the first one wins. Listings carry no streams.
        let sintel = items[1]
        #expect(sintel.played && sintel.viewCount == 2 && sintel.positionSeconds == nil)
        #expect(sintel.media?.container == "mkv" && sintel.media?.videoCodec == "hevc" && sintel.media?.audioCodec == "eac3")
        #expect(sintel.media?.partKey == "/library/parts/7002/1760000100/file.mkv")
        #expect(sintel.media?.subtitles.isEmpty == true)

        // No Guids at all, plus unknown fields.
        #expect(items[2].tmdbID == nil && items[2].imdbID == nil)
        #expect(items[2].media?.partKey == "/library/parts/7004/1/file.mkv")
        // Numeric ratingKey, unusable Guids, no title-level media codecs.
        #expect(items[3].tmdbID == nil)
        #expect(items[3].media?.videoCodec == nil)
    }

    @Test func showsDecode() async throws {
        let stub = try respond(["/library/sections/2/all": "shows"])
        let items = try await server(stub).items(sectionKey: "2", type: .show)
        #expect(stub.requests.first?.queryItems["type"] == "2")
        #expect(items.map(\.ratingKey) == ["200", "201"])
        #expect(items[0].tmdbID == 15116 && items[0].type == "show" && items[0].media == nil)
        #expect(items[1].tmdbID == nil)
    }

    @Test func episodesDecode() async throws {
        let stub = try respond(["/library/sections/2/all": "episodes"])
        let items = try await server(stub).items(sectionKey: "2", type: .episode)
        #expect(stub.requests.first?.queryItems["type"] == "4")
        #expect(items.count == 3)
        let pilot = items[0]
        #expect(pilot.showRatingKey == "200" && pilot.showTitle == "Flash Gordon")
        #expect(pilot.season == 1 && pilot.episode == 1 && pilot.tmdbID == 534688)
        #expect(pilot.played && pilot.positionSeconds == 0)
        #expect(pilot.media?.audioCodec == "ac3")
        // No `index`; position in ms -> s.
        let special = items[1]
        #expect(special.season == 0 && special.episode == nil && special.positionSeconds == 420)
        #expect(special.media?.videoCodec == "h264" && special.media?.audioCodec == "aac")
        // A Part without Stream.
        #expect(items[2].media?.partKey == "/library/parts/8003/1/file.mkv")
        #expect(items[2].media?.subtitles.isEmpty == true)
        #expect(items[2].media?.videoCodec == nil)
    }

    @Test func metadataCarriesStreams() async throws {
        let stub = try respond(["/library/metadata/102": "metadata"])
        let item = try await server(stub).metadata(ratingKey: "102")
        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.absoluteString == "http://192.168.1.20:32400/library/metadata/102")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Token") == "SRVTOKEN")
        #expect(item.ratingKey == "102" && item.title == "Sintel")
        // Media has no codecs here: they fall back to the Part's streams.
        #expect(item.media?.container == "mkv" && item.media?.videoCodec == "hevc" && item.media?.audioCodec == "eac3")
        let subs = try #require(item.media?.subtitles)
        #expect(subs.map(\.id) == [12, 13, 14])
        #expect(subs.map(\.key) == ["/library/streams/12", nil, "/library/streams/14"])
        #expect(subs.map(\.isExternal) == [true, false, true])
        #expect(subs.map(\.isForced) == [false, false, true])
        #expect(subs.map(\.language) == ["eng", "fra", "spa"])
        #expect(subs[0].title == "English (SRT External)")
    }

    @Test func metadataMissingItemThrows() async {
        let stub = StubTransport(json: #"{"MediaContainer":{"size":0}}"#)
        await #expect(throws: AppError.self) { try await server(stub).metadata(ratingKey: "1") }
    }

    @Test func emptySectionDecodes() async throws {
        let stub = try respond(["/library/sections/9/all": "empty-section"])
        #expect(try await server(stub).items(sectionKey: "9", type: .movie).isEmpty)
        #expect(stub.requests.count == 1)
    }

    @Test func itemsPageFiveHundredAtATime() async throws {
        @Sendable func page(_ range: Range<Int>) -> Data {
            let rows = range.map { #"{"ratingKey":"\#($0)","type":"movie","title":"M\#($0)"}"# }.joined(separator: ",")
            return Data(#"{"MediaContainer":{"size":\#(range.count),"totalSize":503,"Metadata":[\#(rows)]}}"#.utf8)
        }
        let stub = StubTransport { request in
            request.queryItems["X-Plex-Container-Start"] == "0" ? (200, page(0..<500)) : (200, page(500..<503))
        }
        let items = try await server(stub).items(sectionKey: "1", type: .movie)
        #expect(items.count == 503)
        #expect(stub.requests.count == 2)
        #expect(stub.requests[1].queryItems["X-Plex-Container-Start"] == "500")
    }

    @Test func pagingStopsAtTotalSize() async throws {
        // A full page that is also the whole library: no second request.
        let rows = (0..<500).map { #"{"ratingKey":"\#($0)","title":"M"}"# }.joined(separator: ",")
        let stub = StubTransport(json: #"{"MediaContainer":{"size":500,"totalSize":500,"Metadata":[\#(rows)]}}"#)
        #expect(try await server(stub).items(sectionKey: "1", type: .movie).count == 500)
        #expect(stub.requests.count == 1)
    }

    @Test func shortPageWithTotalSizeKeepsPaging() async throws {
        // totalSize says more remain, so a short page does not end the walk.
        let stub = StubTransport { request in
            request.queryItems["X-Plex-Container-Start"] == "0"
                ? (200, Data(#"{"MediaContainer":{"size":2,"totalSize":3,"Metadata":[{"ratingKey":"1","title":"A"},{"ratingKey":"2","title":"B"}]}}"#.utf8))
                : (200, Data(#"{"MediaContainer":{"size":1,"totalSize":3,"Metadata":[{"ratingKey":"3","title":"C"}]}}"#.utf8))
        }
        let items = try await server(stub).items(sectionKey: "1", type: .movie)
        #expect(items.map(\.ratingKey) == ["1", "2", "3"])
        #expect(stub.requests[1].queryItems["X-Plex-Container-Start"] == "2")
    }

    @Test func shortPageWithoutTotalSizeStops() async throws {
        let stub = StubTransport(json: #"{"MediaContainer":{"size":1,"Metadata":[{"ratingKey":"1","title":"A"}]}}"#)
        #expect(try await server(stub).items(sectionKey: "1", type: .movie).count == 1)
        #expect(stub.requests.count == 1)
    }

    @Test func pagingCountsSkippedEntries() async throws {
        let good = #"{"ratingKey":"1","title":"A"}"#
        let bad = #"{"title":"no key"}"#
        let rows = ([good] + Array(repeating: bad, count: 499)).joined(separator: ",")
        let stub = StubTransport { request in
            request.queryItems["X-Plex-Container-Start"] == "0"
                ? (200, Data(#"{"MediaContainer":{"size":500,"totalSize":501,"Metadata":[\#(rows)]}}"#.utf8))
                : (200, Data(#"{"MediaContainer":{"size":1,"totalSize":501,"Metadata":[{"ratingKey":"2","title":"B"}]}}"#.utf8))
        }
        let items = try await server(stub).items(sectionKey: "1", type: .movie)
        #expect(items.map(\.ratingKey) == ["1", "2"])
        #expect(stub.requests[1].queryItems["X-Plex-Container-Start"] == "500")
    }

    @Test func serverUnauthorized() async {
        let stub = StubTransport(status: 401, json: "")
        await #expect(throws: AppError.unauthorized(service: "plex")) { try await server(stub).sections() }
        await #expect(throws: AppError.unauthorized(service: "plex")) { try await server(stub).scrobble(ratingKey: "1") }
    }

    @Test func serverErrorStatus() async {
        let stub = StubTransport(status: 500, json: "")
        await #expect(throws: AppError.http(service: "plex", status: 500)) { try await server(stub).identity() }
    }

    // MARK: Watch state

    @Test func timelineReports() async throws {
        let stub = StubTransport(json: "")
        try await server(stub).timeline(ratingKey: "101", state: .playing, timeMs: 61_500, durationMs: 596_000)
        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "GET")
        #expect(request.url?.path == "/:/timeline")
        let query = request.queryItems
        #expect(query["ratingKey"] == "101" && query["key"] == "/library/metadata/101")
        #expect(query["identifier"] == "com.plexapp.plugins.library")
        #expect(query["state"] == "playing" && query["time"] == "61500" && query["duration"] == "596000")
        #expect(request.value(forHTTPHeaderField: "X-Plex-Token") == "SRVTOKEN")
    }

    @Test func scrobbleAndUnscrobble() async throws {
        let stub = StubTransport(json: "")
        let client = server(stub)
        try await client.scrobble(ratingKey: "101")
        try await client.unscrobble(ratingKey: "101")
        let requests = stub.requests
        #expect(requests[0].url?.path == "/:/scrobble" && requests[1].url?.path == "/:/unscrobble")
        for request in requests {
            #expect(request.httpMethod == "GET")
            #expect(request.queryItems["identifier"] == "com.plexapp.plugins.library")
            #expect(request.queryItems["key"] == "101")
        }
    }

    // MARK: URLs

    @Test func originalURL() {
        let client = server(StubTransport(json: ""))
        #expect(client.originalURL(partKey: "/library/parts/7001/1760000000/file.mp4").absoluteString
                == "http://192.168.1.20:32400/library/parts/7001/1760000000/file.mp4?X-Plex-Token=SRVTOKEN")
        // Keys arrive percent-encoded already: not encoded twice.
        #expect(client.originalURL(partKey: "/library/parts/1/2/My%20Movie.mkv").absoluteString
                == "http://192.168.1.20:32400/library/parts/1/2/My%20Movie.mkv?X-Plex-Token=SRVTOKEN")
    }

    @Test func keysWithInvalidPathCharactersDoNotCrash() {
        let client = server(StubTransport(json: ""))
        let url = client.originalURL(partKey: "/library/parts/1/2/My Moviée.mkv")
        #expect(url.absoluteString == "http://192.168.1.20:32400/library/parts/1/2/My%20Movi%C3%A9e.mkv?X-Plex-Token=SRVTOKEN")
    }

    @Test func keyQueryIsKeptAsIs() {
        let client = server(StubTransport(json: ""))
        let url = client.subtitleURL(streamKey: "/library/streams/12?format=srt&x=a%2Bb")
        #expect(url.absoluteString == "http://192.168.1.20:32400/library/streams/12?format=srt&x=a%2Bb&X-Plex-Token=SRVTOKEN")
    }

    @Test func urlsKeepTheBasePathWithoutDoubleSlashes() {
        for base in ["https://host.example:443/plex", "https://host.example:443/plex/"] {
            let client = server(StubTransport(json: ""), base: URL(string: base)!)
            #expect(client.originalURL(partKey: "/library/parts/1/2/f.mkv").absoluteString
                    == "https://host.example:443/plex/library/parts/1/2/f.mkv?X-Plex-Token=SRVTOKEN")
            #expect(client.subtitleURL(streamKey: "/library/streams/12").absoluteString
                    == "https://host.example:443/plex/library/streams/12?X-Plex-Token=SRVTOKEN")
        }
        let client = server(StubTransport(json: ""), base: URL(string: "https://host.example/plex/")!)
        #expect(client.hlsURL(ratingKey: "1", session: "s").absoluteString.hasPrefix("https://host.example/plex/video/"))
    }

    @Test func requestURLsKeepTheBasePath() async throws {
        let stub = try respond(["/plex/identity": "identity"])
        _ = try await server(stub, base: URL(string: "https://host.example/plex/")!).identity()
        #expect(stub.requests.first?.url?.absoluteString == "https://host.example/plex/identity")
    }

    @Test func subtitleURL() {
        let client = server(StubTransport(json: ""))
        #expect(client.subtitleURL(streamKey: "/library/streams/12").absoluteString
                == "http://192.168.1.20:32400/library/streams/12?X-Plex-Token=SRVTOKEN")
    }

    private func query(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [])
            .map { ($0.name, $0.value ?? "") })
    }

    @Test func hlsURL() throws {
        let client = server(StubTransport(json: ""))
        let url = client.hlsURL(ratingKey: "101", session: "SESSION-UUID", videoCodec: "h264")
        #expect(url.path == "/video/:/transcode/universal/start.m3u8")
        let query = query(url)
        #expect(query["path"] == "/library/metadata/101")
        #expect(query["mediaIndex"] == "0" && query["partIndex"] == "0" && query["protocol"] == "hls")
        #expect(query["fastSeek"] == "1")
        // H.264 video passes through; audio too when it fits.
        #expect(query["directPlay"] == "0" && query["directStream"] == "1" && query["directStreamAudio"] == "1")
        #expect(query["videoCodec"] == "h264" && query["audioCodec"] == "aac")
        #expect(query["session"] == "SESSION-UUID" && query["X-Plex-Session-Identifier"] == "SESSION-UUID")
        #expect(query["X-Plex-Client-Identifier"] == "dev-1" && query["X-Plex-Token"] == "SRVTOKEN")
        #expect(query["X-Plex-Product"] == "Putio and Chill" && query["X-Plex-Platform"] == "iOS")
        #expect(query["maxVideoBitrate"] == nil && query["videoResolution"] == nil)
    }

    @Test func hlsURLAsksForTheAppleProfile() throws {
        let url = server(StubTransport(json: "")).hlsURL(ratingKey: "101", session: "S")
        #expect(query(url)["X-Plex-Client-Profile-Extra"] ==
            "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mpegts&videoCodec=h264&audioCodec=aac)"
            + "+add-limitation(scope=videoCodec&scopeName=*&type=upperBound&name=video.bitDepth&value=8)")
        // Encoded so its own & = + don't split or change the query.
        let raw = try #require(url.query(percentEncoded: true))
        let item = try #require(raw.split(separator: "&").first { $0.hasPrefix("X-Plex-Client-Profile-Extra=") })
        #expect(!item.dropFirst("X-Plex-Client-Profile-Extra=".count).contains { "&=+ ".contains($0) })
        #expect(item.contains("%2Badd-limitation"))
    }

    @Test func hlsURLTranscodesVideoThatIsntH264() {
        let client = server(StubTransport(json: ""))
        for codec in ["hevc", "vp9", "av1", "mpeg2video", nil] as [String?] {
            let query = query(client.hlsURL(ratingKey: "101", session: "S", videoCodec: codec))
            #expect(query["directStream"] == "0", "\(codec ?? "nil")")
            #expect(query["directStreamAudio"] == "1" && query["videoCodec"] == "h264")
        }
        #expect(query(client.hlsURL(ratingKey: "101", session: "S", videoCodec: "H264"))["directStream"] == "1")
    }

    @Test func hlsURLIsIOSOnEveryPlatform() {
        // Apple TV and the Mac app ask as Plex for iOS too, so the server picks a stream AVPlayer plays.
        for platform in ["tvOS", "macOS"] {
            let client = PlexServerClient(baseURL: base, token: "SRVTOKEN",
                                          auth: PlexAuth(deviceName: "TV", deviceID: "dev-1", appVersion: "1", platform: platform, token: nil),
                                          transport: StubTransport(json: ""))
            let query = query(client.hlsURL(ratingKey: "1", session: "S"))
            #expect(query["X-Plex-Platform"] == "iOS" && query["X-Plex-Product"] == "Putio and Chill")
        }
    }

    @Test func hlsURLWithARelayLimit() {
        let query = query(server(StubTransport(json: "")).hlsURL(ratingKey: "101", session: "S", videoCodec: "h264", limit: .relay))
        #expect(query["maxVideoBitrate"] == "2000" && query["videoResolution"] == "1280x720")
    }

    @Test func serverURLsUseTheServerToken() {
        // The server client authenticates with the server's token, not the account's.
        let stub = StubTransport(json: "")
        let client = server(stub)
        #expect(!client.originalURL(partKey: "/a").absoluteString.contains("ACCOUNT"))
    }
}
