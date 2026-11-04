import Foundation
import Testing
@testable import AMDBCore

private func fixture(_ name: String, _ ext: String = "json") throws -> Data {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures/Jellyfin"))
    return try Data(contentsOf: url)
}

private let base = URL(string: "http://jf.local:8096")!
private func auth(token: String? = nil) -> JellyfinAuth {
    JellyfinAuth(deviceName: "iPad", deviceID: "dev-1", appVersion: "1.2", token: token)
}
private func client(_ transport: StubTransport, token: String? = nil) -> JellyfinClient {
    JellyfinClient(baseURL: base, auth: auth(token: token), transport: transport)
}
private func respond(_ pairs: [String: String]) throws -> StubTransport {
    let bodies = try pairs.mapValues { try fixture($0) }
    return StubTransport { request in
        let path = request.url!.path
        guard let body = bodies[path] else { return (404, Data()) }
        return (200, body)
    }
}

@Suite struct JellyfinClientTests {
    @Test func publicInfoDecodes() async throws {
        let stub = try respond(["/System/Info/Public": "system-info-public"])
        let info = try await client(stub).publicInfo()
        #expect(info.id == "SERVERID")
        #expect(info.version == "12.4.0")
        #expect(info.serverName == "7cf7117e9d3d")
        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "GET")
        let header = try #require(request.value(forHTTPHeaderField: "Authorization"))
        #expect(header == #"MediaBrowser Client="Putio and Chill", Device="iPad", DeviceId="dev-1", Version="1.2""#)
    }

    @Test func passwordSignIn() async throws {
        let stub = try respond(["/Users/AuthenticateByName": "authenticate"])
        let session = try await client(stub).signIn(username: "chilltest", password: "p\"w")
        #expect(session == JellyfinSession(token: "TOKEN", userID: "USERID", serverID: "SERVERID", userName: "chilltest"))
        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/Users/AuthenticateByName")
        let header = try #require(request.value(forHTTPHeaderField: "Authorization"))
        #expect(header.contains(#"Client="Putio and Chill""#))
        #expect(!header.contains("Token"))
        let body = try #require(JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: String])
        #expect(body == ["Username": "chilltest", "Pw": "p\"w"])
    }

    @Test func requestsCarryTheTokenOnceSignedIn() async throws {
        let stub = try respond(["/UserViews": "user-views"])
        _ = try await client(stub, token: "abc").views(userID: "USERID")
        let header = try #require(stub.requests.first?.value(forHTTPHeaderField: "Authorization"))
        #expect(header.hasSuffix(#"Version="1.2", Token="abc""#))
    }

    @Test func quickConnect() async throws {
        let stub = StubTransport { request in
            switch request.url!.path {
            case "/QuickConnect/Enabled": return (200, try fixture("quickconnect-enabled"))
            case "/QuickConnect/Initiate": return (200, try fixture("quickconnect-initiate"))
            case "/QuickConnect/Connect": return (200, Data(#"{"Authenticated":true,"Secret":"S"}"#.utf8))
            case "/Users/AuthenticateWithQuickConnect": return (200, try fixture("authenticate"))
            default: return (404, Data())
            }
        }
        let jf = client(stub)
        let enabled = try await jf.quickConnectEnabled()
        #expect(enabled)
        let qc = try await jf.startQuickConnect()
        #expect(qc.code == "374684")
        #expect(qc.secret.hasPrefix("BC3C58"))
        let approved = try await jf.quickConnectApproved(secret: qc.secret)
        #expect(approved)
        let session = try await jf.signIn(quickConnectSecret: qc.secret)
        #expect(session.token == "TOKEN")
        let requests = stub.requests
        #expect(requests[1].httpMethod == "POST")
        #expect(requests[2].queryItems["secret"] == qc.secret)
        #expect(requests[3].httpMethod == "POST")
        let body = try #require(JSONSerialization.jsonObject(with: requests[3].httpBody ?? Data()) as? [String: String])
        #expect(body == ["Secret": qc.secret])
    }

    @Test func viewsKeepMoviesAndShows() async throws {
        let stub = try respond(["/UserViews": "user-views"])
        let views = try await client(stub).views(userID: "USERID")
        #expect(views.map(\.id) == ["f137a2dd21bbc1b99aa5c0f6bf02a805", "a656b907eb3a73532e40e44b968d0225"])
        #expect(views.map(\.collectionType) == ["movies", "tvshows"])
        #expect(stub.requests.first?.queryItems["userId"] == "USERID")
    }

    @Test func moviesDecode() async throws {
        let stub = try respond(["/Items": "items-movies"])
        let items = try await client(stub).items(userID: "USERID", parentID: "P", types: ["Movie"])
        #expect(items.count == 3)
        let query = try #require(stub.requests.first?.queryItems)
        #expect(query["parentId"] == "P" && query["userId"] == "USERID")
        #expect(query["includeItemTypes"] == "Movie")
        #expect(query["recursive"] == "true")
        #expect(query["enableUserData"] == "true")
        #expect(query["limit"] == "500" && query["startIndex"] == "0")
        #expect(query["fields"] == "ProviderIds,MediaSources,DateCreated,Path")
        let bunny = try #require(items.first { $0.name == "Big Buck Bunny" })
        #expect(bunny.id == "4216013f95730304f9d9979a8c67a36f")
        #expect(bunny.type == "Movie")
        #expect(bunny.tmdbID == 10378)
        #expect(bunny.path == "/media/movies/Big Buck Bunny (2008)/Big Buck Bunny (2008).mp4")
        #expect(bunny.mediaSource?.container == "mp4")
        #expect(bunny.mediaSource?.videoCodec == "h264")
        #expect(bunny.mediaSource?.audioCodec == "aac")
        #expect(bunny.runTimeSeconds == 596)
        #expect(bunny.played == false)
        #expect(bunny.dateCreated != nil)
        #expect(Set(items.compactMap(\.tmdbID)) == [10378, 45745, 9761])
    }

    @Test func itemDetailHasSubtitles() async throws {
        let stub = try respond(["/Items/4d9bae7ba369f70422265cc2c7634e95": "item-detail-sintel"])
        let sintel = try await client(stub).item(userID: "USERID", id: "4d9bae7ba369f70422265cc2c7634e95")
        #expect(sintel.tmdbID == 45745)
        let source = try #require(sintel.mediaSource)
        #expect(source.id == "4d9bae7ba369f70422265cc2c7634e95")
        #expect(source.container == "mkv")
        #expect(source.size == 14_625_077)
        #expect(source.videoCodec == "h264" && source.audioCodec == "aac")
        #expect(source.subtitles.map(\.index) == [2, 3])
        #expect(source.subtitles.map(\.language) == ["eng", "fra"])
        #expect(source.subtitles.map(\.title) == ["English", "French"])
        #expect(source.subtitles.allSatisfy { !$0.isForced && !$0.isExternal })
        #expect(stub.requests.first?.queryItems["userId"] == "USERID")
    }

    @Test func episodesDecode() async throws {
        let stub = try respond(["/Items": "items-episodes"])
        let items = try await client(stub).items(userID: "USERID", parentID: "P", types: ["Episode", "Movie"])
        #expect(stub.requests.first?.queryItems["includeItemTypes"] == "Episode,Movie")
        let first = try #require(items.first)
        #expect(first.type == "Episode")
        #expect(first.seriesID == "54119ad70728f661a31b74b212c2375d")
        #expect(first.seriesName == "Flash Gordon")
        #expect(first.season == 1 && first.episode == 1)
        #expect(first.tmdbID == 534688)
        #expect(items.map(\.episode) == [1, 2, 3])
    }

    @Test func seriesDecode() async throws {
        let stub = try respond(["/Items": "items-series"])
        let items = try await client(stub).items(userID: "USERID", parentID: "P", types: ["Series"])
        let series = try #require(items.first)
        #expect(series.type == "Series")
        #expect(series.id == "54119ad70728f661a31b74b212c2375d")
        #expect(series.tmdbID == 15116)
    }

    @Test func positionAndPlayedFromUserData() async throws {
        let stub = try respond(["/Items/4216013f95730304f9d9979a8c67a36f": "item-after-progress"])
        let item = try await client(stub).item(userID: "USERID", id: "4216013f95730304f9d9979a8c67a36f")
        #expect(item.positionSeconds == 60)
        #expect(item.played == false)
        #expect(item.lastPlayedAt == JellyfinDates.parse("2026-10-29T21:16:16.8217283Z"))
        #expect(item.lastPlayedAt != nil)
    }

    @Test func oddItemsAreSkippedNotFatal() async throws {
        let json = #"{"Items":[{"Id":5,"Name":"Bad"},{"Id":"a","Name":"Good","Type":"Movie","DateCreated":"garbage","UserData":{"Played":true}}],"TotalRecordCount":2}"#
        let items = try await client(StubTransport(json: json)).items(userID: "u", parentID: "p", types: ["Movie"])
        #expect(items.map(\.id) == ["a"])
        #expect(items[0].dateCreated == nil)
        #expect(items[0].played)
    }

    @Test func dateCreatedToleratesSevenFractionDigits() throws {
        let seven = JellyfinDates.parse("2026-10-29T20:51:31.1234567Z")
        let six = JellyfinDates.parse("2026-10-29T21:13:18.284666Z")
        let none = JellyfinDates.parse("2026-10-29T20:51:31Z")
        #expect(none == Date(timeIntervalSince1970: 1_793_307_091))
        let sevenDate = try #require(seven), noneDate = try #require(none)
        #expect(abs(sevenDate.timeIntervalSince(noneDate) - 0.1234567) < 0.001)
        #expect(six != nil)
        #expect(JellyfinDates.parse("nope") == nil)
    }

    @Test func itemsPageFiveHundredAtATime() async throws {
        @Sendable func page(_ range: Range<Int>) -> Data {
            let rows = range.map { #"{"Id":"i\#($0)","Name":"M\#($0)","Type":"Movie"}"# }.joined(separator: ",")
            return Data(#"{"Items":[\#(rows)],"TotalRecordCount":503}"#.utf8)
        }
        let stub = StubTransport { request in
            request.queryItems["startIndex"] == "0" ? (200, page(0..<500)) : (200, page(500..<503))
        }
        let items = try await client(stub).items(userID: "u", parentID: "p", types: ["Movie"])
        #expect(items.count == 503)
        #expect(stub.requests.count == 2)
        #expect(stub.requests[1].queryItems["startIndex"] == "500")
    }

    @Test func reportsPlayback() async throws {
        let stub = StubTransport(status: 204, json: "")
        let jf = client(stub, token: "t")
        try await jf.reportStart(itemID: "I", mediaSourceID: "M", positionSeconds: 12, playSessionID: "PS")
        try await jf.reportProgress(itemID: "I", mediaSourceID: nil, positionSeconds: 30, isPaused: true, playSessionID: "PS")
        try await jf.reportStopped(itemID: "I", mediaSourceID: "M", positionSeconds: 60, playSessionID: "PS")
        let r = stub.requests
        #expect(r.map { $0.url!.path } == ["/Sessions/Playing", "/Sessions/Playing/Progress", "/Sessions/Playing/Stopped"])
        #expect(r.allSatisfy { $0.httpMethod == "POST" })
        let start = try #require(JSONSerialization.jsonObject(with: r[0].httpBody!) as? [String: Any])
        #expect(start["ItemId"] as? String == "I")
        #expect(start["MediaSourceId"] as? String == "M")
        #expect(start["PlaySessionId"] as? String == "PS")
        #expect(start["PositionTicks"] as? Int == 120_000_000)
        let progress = try #require(JSONSerialization.jsonObject(with: r[1].httpBody!) as? [String: Any])
        #expect(progress["PositionTicks"] as? Int == 300_000_000)
        #expect(progress["IsPaused"] as? Bool == true)
        #expect(progress["MediaSourceId"] == nil)
        let stopped = try #require(JSONSerialization.jsonObject(with: r[2].httpBody!) as? [String: Any])
        #expect(stopped["PositionTicks"] as? Int == 600_000_000)
    }

    @Test func setPlayed() async throws {
        let stub = StubTransport(json: "{}")
        let jf = client(stub)
        try await jf.setPlayed(true, itemID: "I", userID: "U")
        try await jf.setPlayed(false, itemID: "I", userID: "U")
        let r = stub.requests
        #expect(r.map { $0.httpMethod } == ["POST", "DELETE"])
        #expect(r.allSatisfy { $0.url?.path == "/UserPlayedItems/I" && $0.queryItems["userId"] == "U" })
    }

    @Test func logoutEndsTheSession() async throws {
        let stub = StubTransport(status: 204, json: "")
        try await client(stub, token: "t").logout()
        let request = try #require(stub.requests.first)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/Sessions/Logout")
        #expect(request.value(forHTTPHeaderField: "Authorization")?.contains(#"Token="t""#) == true)
    }

    @Test func urlsUseApiKey() {
        let jf = client(StubTransport(json: "{}"), token: "TOK")
        #expect(jf.streamURL(itemID: "I", mediaSourceID: "M").absoluteString
                == "http://jf.local:8096/Videos/I/stream?static=true&mediaSourceId=M&ApiKey=TOK")
        #expect(jf.streamURL(itemID: "I", mediaSourceID: nil).absoluteString
                == "http://jf.local:8096/Videos/I/stream?static=true&ApiKey=TOK")
        #expect(jf.hlsURL(itemID: "I", mediaSourceID: "M", playSessionID: "PS").absoluteString
                == "http://jf.local:8096/Videos/I/master.m3u8?mediaSourceId=M&videoCodec=h264&audioCodec=aac&playSessionId=PS&ApiKey=TOK")
        #expect(jf.subtitleURL(itemID: "I", mediaSourceID: "M", index: 2).absoluteString
                == "http://jf.local:8096/Videos/I/M/Subtitles/2/0/Stream.vtt?ApiKey=TOK")
    }

    @Test func urlsKeepAServerPathPrefix() {
        let jf = JellyfinClient(baseURL: URL(string: "https://example.com/jellyfin/")!, auth: auth(token: "T"), transport: StubTransport(json: "{}"))
        #expect(jf.subtitleURL(itemID: "I", mediaSourceID: "M", index: 0).absoluteString
                == "https://example.com/jellyfin/Videos/I/M/Subtitles/0/0/Stream.vtt?ApiKey=T")
    }

    @Test func unauthorizedMapsToAppError() async {
        let stub = StubTransport(status: 401, json: "")
        await #expect(throws: AppError.unauthorized(service: "jellyfin")) {
            _ = try await client(stub).views(userID: "U")
        }
        await #expect(throws: AppError.unauthorized(service: "jellyfin")) {
            _ = try await client(stub).signIn(username: "a", password: "b")
        }
    }
}
