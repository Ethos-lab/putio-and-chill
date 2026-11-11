import Foundation

/// A Jellyfin server (10.9 and later): sign-in, libraries, items with watch state, playback reports and stream URLs.
public struct JellyfinClient: Sendable {
    static let ticksPerSecond: Int64 = 10_000_000
    static let pageSize = 500
    static let itemFields = "ProviderIds,MediaSources,DateCreated,Path"

    private let baseURL: URL
    private let auth: JellyfinAuth
    private let http: HTTPRequester

    public init(baseURL: URL, auth: JellyfinAuth, transport: any HTTPTransport) {
        self.baseURL = baseURL
        self.auth = auth
        self.http = HTTPRequester(service: "jellyfin", transport: transport)
    }

    // MARK: Server and sign-in

    public func publicInfo() async throws -> JellyfinServerInfo {
        try await http.decode(JellyfinServerInfo.self, get("System/Info/Public"))
    }

    public func signIn(username: String, password: String) async throws -> JellyfinSession {
        let request = try post("Users/AuthenticateByName", body: ["Username": username, "Pw": password])
        return try await session(request)
    }

    public func quickConnectEnabled() async throws -> Bool {
        try await http.decode(Bool.self, get("QuickConnect/Enabled"))
    }

    public func startQuickConnect() async throws -> JellyfinQuickConnect {
        struct Response: Decodable { let secret: String; let code: String
            enum CodingKeys: String, CodingKey { case secret = "Secret", code = "Code" } }
        let response = try await http.decode(Response.self, post("QuickConnect/Initiate"))
        return JellyfinQuickConnect(secret: response.secret, code: response.code)
    }

    public func quickConnectApproved(secret: String) async throws -> Bool {
        struct Response: Decodable { let authenticated: Bool
            enum CodingKeys: String, CodingKey { case authenticated = "Authenticated" } }
        return try await http.decode(Response.self, get("QuickConnect/Connect", query: [("secret", secret)])).authenticated
    }

    public func signIn(quickConnectSecret: String) async throws -> JellyfinSession {
        try await session(post("Users/AuthenticateWithQuickConnect", body: ["Secret": quickConnectSecret]))
    }

    /// Ends this device's session on the server (its token stops working there).
    public func logout() async throws {
        _ = try await http.data(post("Sessions/Logout"))
    }

    private func session(_ request: URLRequest) async throws -> JellyfinSession {
        struct Response: Decodable {
            struct User: Decodable { let id: String; let name: String; let serverID: String?
                enum CodingKeys: String, CodingKey { case id = "Id", name = "Name", serverID = "ServerId" } }
            let accessToken: String; let user: User; let serverID: String?
            enum CodingKeys: String, CodingKey { case accessToken = "AccessToken", user = "User", serverID = "ServerId" }
        }
        let response = try await http.decode(Response.self, request)
        return JellyfinSession(token: response.accessToken, userID: response.user.id,
                               serverID: response.serverID ?? response.user.serverID ?? "", userName: response.user.name)
    }

    // MARK: Library

    public func views(userID: String) async throws -> [JellyfinView] {
        let response = try await http.decode(JellyfinViewsResponse.self, get("UserViews", query: [("userId", userID)]))
        return response.items.compactMap(\.value).filter { $0.collectionType == "movies" || $0.collectionType == "tvshows" }
    }

    /// Everything of `types` under a library, 500 per request. Entries of an unexpected shape are skipped.
    public func items(userID: String, parentID: String, types: [String]) async throws -> [JellyfinItem] {
        var result: [JellyfinItem] = []
        var start = 0
        while true {
            let page = try await http.decode(JellyfinItemsPage.self, get("Items", query: [
                ("userId", userID), ("parentId", parentID), ("recursive", "true"),
                ("includeItemTypes", types.joined(separator: ",")), ("fields", Self.itemFields),
                ("enableUserData", "true"), ("sortBy", "SortName"),
                ("startIndex", String(start)), ("limit", String(Self.pageSize)),
            ]))
            result += page.items.compactMap(\.value)
            start += page.items.count
            if page.items.count < Self.pageSize || start >= (page.totalRecordCount ?? .max) { break }
        }
        return result
    }

    public func item(userID: String, id: String) async throws -> JellyfinItem {
        try await http.decode(JellyfinItem.self, get("Items/\(id)", query: [("userId", userID)]))
    }

    /// Media segments of the given types (`Outro`, `Intro`, ...): Jellyfin 10.10 and later. An older server answers 404:
    /// no segments.
    public func mediaSegments(itemID: String, types: [String]) async throws -> [JellyfinMediaSegment] {
        do {
            let page = try await http.decode(JellyfinSegmentsPage.self,
                                             get("MediaSegments/\(itemID)", query: [("includeSegmentTypes", types.joined(separator: ","))]))
            return page.items.compactMap(\.value)
        } catch AppError.http(_, 404) {
            return []
        }
    }

    // MARK: Watch state

    public func reportStart(itemID: String, mediaSourceID: String?, positionSeconds: Int, playSessionID: String) async throws {
        _ = try await http.data(post("Sessions/Playing", body: report(itemID, mediaSourceID, positionSeconds, playSessionID)))
    }

    public func reportProgress(itemID: String, mediaSourceID: String?, positionSeconds: Int, isPaused: Bool,
                               playSessionID: String) async throws {
        var body = report(itemID, mediaSourceID, positionSeconds, playSessionID)
        body["IsPaused"] = isPaused
        _ = try await http.data(post("Sessions/Playing/Progress", body: body))
    }

    public func reportStopped(itemID: String, mediaSourceID: String?, positionSeconds: Int, playSessionID: String) async throws {
        _ = try await http.data(post("Sessions/Playing/Stopped", body: report(itemID, mediaSourceID, positionSeconds, playSessionID)))
    }

    public func setPlayed(_ played: Bool, itemID: String, userID: String) async throws {
        var request = post("UserPlayedItems/\(itemID)", query: [("userId", userID)])
        if !played { request.httpMethod = "DELETE" }
        _ = try await http.data(request)
    }

    private func report(_ itemID: String, _ mediaSourceID: String?, _ seconds: Int, _ playSessionID: String) -> [String: any Sendable] {
        var body: [String: any Sendable] = ["ItemId": itemID, "PositionTicks": Int64(seconds) * Self.ticksPerSecond,
                                            "PlaySessionId": playSessionID]
        if let mediaSourceID { body["MediaSourceId"] = mediaSourceID }
        return body
    }

    // MARK: Playback URLs (the token rides in `ApiKey`: master.m3u8 refuses the lowercase `api_key`)

    /// The original file, as stored.
    public func streamURL(itemID: String, mediaSourceID: String?) -> URL {
        var query = [("static", "true")]
        if let mediaSourceID { query.append(("mediaSourceId", mediaSourceID)) }
        return url("Videos/\(itemID)/stream", query: query + apiKey)
    }

    /// An HLS transcode (H.264/AAC), for devices that can't play the original.
    public func hlsURL(itemID: String, mediaSourceID: String?, playSessionID: String) -> URL {
        var query: [(String, String)] = []
        if let mediaSourceID { query.append(("mediaSourceId", mediaSourceID)) }
        query += [("videoCodec", "h264"), ("audioCodec", "aac"), ("playSessionId", playSessionID)]
        return url("Videos/\(itemID)/master.m3u8", query: query + apiKey)
    }

    public func subtitleURL(itemID: String, mediaSourceID: String, index: Int) -> URL {
        url("Videos/\(itemID)/\(mediaSourceID)/Subtitles/\(index)/0/Stream.vtt", query: apiKey)
    }

    private var apiKey: [(String, String)] { auth.token.map { [("ApiKey", $0)] } ?? [] }

    // MARK: Requests

    private func url(_ path: String, query: [(String, String)] = []) -> URL {
        var components = URLComponents(url: baseURL.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        return components.url!
    }

    private var headers: [String: String] {
        var value = "MediaBrowser Client=\"Putio and Chill\", Device=\"\(auth.deviceName)\", DeviceId=\"\(auth.deviceID)\", Version=\"\(auth.appVersion)\""
        if let token = auth.token { value += ", Token=\"\(token)\"" }
        return ["Authorization": value]
    }

    private func get(_ path: String, query: [(String, String)] = []) -> URLRequest {
        .get(url(path, query: query), headers: headers)
    }

    private func post(_ path: String, query: [(String, String)] = []) -> URLRequest {
        var request = get(path, query: query)
        request.httpMethod = "POST"
        return request
    }

    private func post(_ path: String, body: [String: any Sendable]) throws -> URLRequest {
        var request = post(path)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }
}
