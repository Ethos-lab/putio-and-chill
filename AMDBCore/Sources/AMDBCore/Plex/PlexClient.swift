import Foundation

/// plex.tv: PIN sign-in, the account and the servers it can reach.
public struct PlexClient: Sendable {
    static let apiBase = URL(string: "https://plex.tv/api/v2")!

    private let auth: PlexAuth
    private let http: HTTPRequester

    public init(auth: PlexAuth, transport: any HTTPTransport) {
        self.auth = auth
        self.http = HTTPRequester(service: "plex", transport: transport)
    }

    /// A 4-character code to enter at plex.tv/link.
    public func startPin() async throws -> PlexPin {
        var request = URLRequest.get(url("pins"), headers: PlexHeaders.make(auth))
        request.httpMethod = "POST"
        return try await http.decode(PlexPin.self, request)
    }

    /// The account token once the PIN is claimed; nil until then.
    public func checkPin(_ id: Int) async throws -> String? {
        struct Response: Decodable { let authToken: String? }
        let token = try await http.decode(Response.self, .get(url("pins/\(id)"), headers: PlexHeaders.make(auth))).authToken
        return token.flatMap { $0.isEmpty ? nil : $0 }
    }

    public func user() async throws -> PlexUser {
        try await http.decode(PlexUser.self, .get(url("user"), headers: PlexHeaders.make(auth)))
    }

    /// Resources that are Plex Media Servers (players and other clients are left out).
    public func servers() async throws -> [PlexServer] {
        let request = URLRequest.get(url("resources", query: [("includeHttps", "1"), ("includeRelay", "1")]),
                                     headers: PlexHeaders.make(auth))
        let resources = try await http.decode([PlexLenient<PlexServer>].self, request)
        return resources.compactMap(\.value)
    }

    private func url(_ path: String, query: [(String, String)] = []) -> URL {
        var components = URLComponents(url: Self.apiBase.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        return components.url!
    }
}

enum PlexHeaders {
    /// Header values must be plain printable ASCII: control characters are dropped, curly quotes and diacritics folded
    /// (`Amir’s iPad` -> `Amir's iPad`), anything still non-ASCII removed. Quotes stay.
    static func safe(_ value: String) -> String {
        let folded = value
            .replacingOccurrences(of: "\u{2018}", with: "'").replacingOccurrences(of: "\u{2019}", with: "'")
            .replacingOccurrences(of: "\u{201C}", with: "\"").replacingOccurrences(of: "\u{201D}", with: "\"")
        let latin = folded.applyingTransform(.toLatin, reverse: false) ?? folded
        let plain = latin.applyingTransform(.stripDiacritics, reverse: false) ?? latin
        return String(String.UnicodeScalarView(plain.unicodeScalars.filter { $0.isASCII && $0.value >= 0x20 && $0.value != 0x7F }))
    }

    /// The device's name as a header; one with nothing left after `safe` (all emoji or another script) is "Putio and Chill".
    static func deviceName(_ name: String) -> String {
        let plain = safe(name).trimmingCharacters(in: .whitespaces)
        return plain.isEmpty ? "Putio and Chill" : plain
    }

    static func make(_ auth: PlexAuth) -> [String: String] {
        var headers = [
            "X-Plex-Product": "Putio and Chill",
            "X-Plex-Version": safe(auth.appVersion),
            "X-Plex-Client-Identifier": safe(auth.deviceID),
            "X-Plex-Platform": safe(auth.platform),
            "X-Plex-Device-Name": deviceName(auth.deviceName),
        ]
        if let token = auth.token { headers["X-Plex-Token"] = safe(token) }
        return headers
    }
}

/// One Plex Media Server, at one of its connection URLs.
public struct PlexServerClient: Sendable {
    static let pageSize = 500
    static let libraryIdentifier = "com.plexapp.plugins.library"

    private let baseURL: URL
    private let token: String
    private let auth: PlexAuth
    private let http: HTTPRequester

    /// `token` is the server's `accessToken` from plex.tv; `auth` supplies the device headers (its own token is ignored).
    public init(baseURL: URL, token: String, auth: PlexAuth, transport: any HTTPTransport) {
        self.baseURL = baseURL
        self.token = token
        self.auth = auth.with(token: token)
        self.http = HTTPRequester(service: "plex", transport: transport)
    }

    public func identity() async throws -> PlexIdentity {
        struct Response: Decodable {
            struct Container: Decodable { let machineIdentifier: String; let version: String? }
            let mediaContainer: Container
            enum CodingKeys: String, CodingKey { case mediaContainer = "MediaContainer" }
        }
        // No token: the address is unverified (on a foreign network anything may answer at a LAN IP), so the
        // server's token must not leave the device before the machine identifier matches.
        let container = try await http.decode(Response.self, get("identity", authenticated: false)).mediaContainer
        return PlexIdentity(machineIdentifier: container.machineIdentifier, version: container.version)
    }

    /// Movie and show libraries.
    public func sections() async throws -> [PlexSection] {
        let container = try await http.decode(PlexContainer<PlexSection>.self, get("library/sections"))
        return container.entries.compactMap(\.value).filter { $0.type == "movie" || $0.type == "show" }
    }

    /// Everything of `type` in a library, 500 per request. Entries of an unexpected shape are skipped.
    public func items(sectionKey: String, type: PlexItemType) async throws -> [PlexItem] {
        var result: [PlexItem] = []
        var start = 0
        while true {
            let page = try await http.decode(PlexContainer<PlexItem>.self, get("library/sections/\(sectionKey)/all", query: [
                ("type", String(type.rawValue)), ("includeGuids", "1"),
                ("X-Plex-Container-Start", String(start)), ("X-Plex-Container-Size", String(Self.pageSize)),
            ]))
            result += page.entries.compactMap(\.value)
            let count = page.entries.count
            start += count
            if count == 0 { break }
            if let total = page.totalSize { if start >= total { break } } else if count < Self.pageSize { break }
        }
        return result
    }

    /// One item in full, including `Part.Stream` (subtitles, audio and video streams), which listings leave out.
    /// `includeMarkers` adds the server's intro and credits markers (`PlexItem.markers`).
    public func metadata(ratingKey: String, includeMarkers: Bool = false) async throws -> PlexItem {
        let query = includeMarkers ? [("includeMarkers", "1")] : []
        let container = try await http.decode(PlexContainer<PlexItem>.self, get("library/metadata/\(ratingKey)", query: query))
        guard let item = container.entries.compactMap(\.value).first else {
            throw AppError.decoding(service: "plex", detail: "no metadata for \(ratingKey)")
        }
        return item
    }

    // MARK: Watch state

    public enum TimelineState: String, Sendable { case playing, paused, stopped }

    /// `durationMs` is left out when unknown; `session` ties the call to an HLS transcode.
    public func timeline(ratingKey: String, state: TimelineState, timeMs: Int, durationMs: Int?, session: String? = nil) async throws {
        var query = [
            ("identifier", Self.libraryIdentifier), ("ratingKey", ratingKey), ("key", "/library/metadata/\(ratingKey)"),
            ("state", state.rawValue), ("time", String(timeMs)),
        ]
        if let durationMs, durationMs > 0 { query.append(("duration", String(durationMs))) }
        if let session { query.append(("X-Plex-Session-Identifier", session)) }
        _ = try await http.data(get(":/timeline", query: query))
    }

    /// Ends an HLS transcode so the server stops working for a playback that is over.
    public func stopTranscode(session: String) async throws {
        _ = try await http.data(get("video/:/transcode/universal/stop", query: [("session", session)]))
    }

    public func scrobble(ratingKey: String) async throws {
        _ = try await http.data(get(":/scrobble", query: [("identifier", Self.libraryIdentifier), ("key", ratingKey)]))
    }

    public func unscrobble(ratingKey: String) async throws {
        _ = try await http.data(get(":/unscrobble", query: [("identifier", Self.libraryIdentifier), ("key", ratingKey)]))
    }

    // MARK: Playback URLs (players can't send headers, so the token rides in the query)

    /// The original file, as stored. `partKey` is `Part.key`, e.g. `/library/parts/9/1600000000/file.mkv`.
    public func originalURL(partKey: String) -> URL { url(partKey, query: tokenQuery) }

    /// What the transcoder is told about the player (Apple's AVPlayer): HLS in MPEG-TS with H.264 video and AAC
    /// audio, and no more than 8-bit video (10-bit H.264 doesn't decode on Apple devices).
    public static let appleProfileExtra = [
        "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mpegts&videoCodec=h264&audioCodec=aac)",
        "add-limitation(scope=videoCodec&scopeName=*&type=upperBound&name=video.bitDepth&value=8)",
    ].joined(separator: "+")

    /// Caps for a transcode over a slow link (Plex's relay): kbps and width x height.
    public struct StreamLimit: Sendable, Equatable {
        public let maxVideoBitrate: Int
        public let videoResolution: String
        public init(maxVideoBitrate: Int, videoResolution: String) {
            self.maxVideoBitrate = maxVideoBitrate; self.videoResolution = videoResolution
        }
        /// Plex's relay carries about 2 Mbps.
        public static let relay = StreamLimit(maxVideoBitrate: 2000, videoResolution: "1280x720")
    }

    /// An HLS transcode (H.264/AAC), for devices that can't play the original; `session` is one UUID per playback.
    ///
    /// Asked for as Plex for iOS (`X-Plex-Platform=iOS`, on Apple TV and Mac too) with the Apple profile above, so the
    /// server picks a stream AVPlayer plays. H.264 video is passed through (`directStream=1`); other video (HEVC, VP9,
    /// AV1, MPEG-2...) is transcoded to H.264 (`directStream=0`); audio is passed through when it fits the profile
    /// (`directStreamAudio=1`). `fastSeek=1` lets seeks start at the nearest keyframe.
    /// Unverified against a live Plex Media Server: built from Plex's web and iOS clients' requests, tested only
    /// against fixtures.
    /// - Parameter videoCodec: the file's video codec (`Media.videoCodec`); nil is treated as not H.264.
    public func hlsURL(ratingKey: String, session: String, videoCodec: String? = nil, limit: StreamLimit? = nil) -> URL {
        let h264 = ["h264", "avc", "avc1"].contains(videoCodec?.lowercased() ?? "")
        var query = [
            ("path", "/library/metadata/\(ratingKey)"), ("mediaIndex", "0"), ("partIndex", "0"), ("protocol", "hls"),
            ("fastSeek", "1"), ("directPlay", "0"), ("directStream", h264 ? "1" : "0"), ("directStreamAudio", "1"),
            ("videoCodec", "h264"), ("audioCodec", "aac"),
        ]
        if let limit {
            query += [("maxVideoBitrate", String(limit.maxVideoBitrate)), ("videoResolution", limit.videoResolution)]
        }
        query += [
            ("session", session), ("X-Plex-Session-Identifier", session),
            ("X-Plex-Product", "Putio and Chill"), ("X-Plex-Platform", "iOS"),
            ("X-Plex-Client-Identifier", auth.deviceID), ("X-Plex-Client-Profile-Extra", Self.appleProfileExtra),
        ]
        return url("video/:/transcode/universal/start.m3u8", query: query + tokenQuery)
    }

    /// An external subtitle file (`Stream.key`).
    public func subtitleURL(streamKey: String) -> URL { url(streamKey, query: tokenQuery) }

    private var tokenQuery: [(String, String)] { [("X-Plex-Token", token)] }

    // MARK: Requests

    /// `path` may carry its own query (Plex keys sometimes do) and is already percent-encoded where it came from Plex.
    private func url(_ path: String, query: [(String, String)] = []) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        let pieces = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let pathPart = String(pieces[0])
        let ownQuery = pieces.count > 1 ? Self.escape(String(pieces[1]), allowed: .urlQueryAllowed) : nil
        let joined = (components.percentEncodedPath.split(separator: "/").map(String.init)
                      + pathPart.split(separator: "/").map { Self.escape(String($0), allowed: .urlPathAllowed) }).joined(separator: "/")
        components.percentEncodedPath = "/" + joined
        // The key's own query is kept byte for byte; the extra items are appended encoded.
        var extraComponents = URLComponents()
        extraComponents.queryItems = query.isEmpty ? nil : query.map { URLQueryItem(name: $0.0, value: $0.1) }
        // `+` too: a server reading the query as a form would take a literal one for a space.
        let extra = extraComponents.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        let joinedQuery = [ownQuery, extra].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "&")
        components.percentEncodedQuery = joinedQuery.isEmpty ? nil : joinedQuery
        return components.url!
    }

    /// Percent-encodes characters outside `allowed`, keeping existing `%XX` escapes (never traps on raw spaces or non-ASCII).
    private static func escape(_ segment: String, allowed: CharacterSet) -> String {
        let scalars = Array(segment.unicodeScalars)
        var out = ""
        var i = 0
        while i < scalars.count {
            let s = scalars[i]
            if s == "%", i + 2 < scalars.count, scalars[i + 1].properties.isASCIIHexDigit, scalars[i + 2].properties.isASCIIHexDigit {
                out.unicodeScalars.append(contentsOf: scalars[i...i + 2])
                i += 3
            } else {
                let one = String(s)
                out += allowed.contains(s) && s != "%" ? one
                    : one.addingPercentEncoding(withAllowedCharacters: CharacterSet()) ?? one
                i += 1
            }
        }
        return out
    }

    private func get(_ path: String, query: [(String, String)] = [], authenticated: Bool = true) -> URLRequest {
        .get(url(path, query: query), headers: PlexHeaders.make(authenticated ? auth : auth.with(token: nil)))
    }
}
