import Foundation

/// How this install introduces itself to a Jellyfin server (the `Authorization: MediaBrowser` header).
public struct JellyfinAuth: Sendable, Hashable {
    public let deviceName: String
    public let deviceID: String
    public let appVersion: String
    public let token: String?

    public init(deviceName: String, deviceID: String, appVersion: String, token: String?) {
        self.deviceName = deviceName
        self.deviceID = deviceID
        self.appVersion = appVersion
        self.token = token
    }
}

public struct JellyfinServerInfo: Decodable, Sendable, Hashable {
    public let id: String
    public let serverName: String
    public let version: String

    enum CodingKeys: String, CodingKey { case id = "Id", serverName = "ServerName", version = "Version" }
}

public struct JellyfinSession: Sendable, Hashable {
    public let token: String
    public let userID: String
    public let serverID: String
    public let userName: String

    public init(token: String, userID: String, serverID: String, userName: String) {
        self.token = token
        self.userID = userID
        self.serverID = serverID
        self.userName = userName
    }
}

public struct JellyfinQuickConnect: Sendable, Hashable {
    public let secret: String
    public let code: String
    public init(secret: String, code: String) { self.secret = secret; self.code = code }
}

public struct JellyfinView: Sendable, Hashable {
    public let id: String
    public let name: String
    public let collectionType: String?
    public init(id: String, name: String, collectionType: String?) {
        self.id = id
        self.name = name
        self.collectionType = collectionType
    }
}

/// A Movie, Episode or Series.
public struct JellyfinItem: Sendable, Hashable {
    public let id: String, name: String, type: String
    public let tmdbID: Int?
    public let seriesID: String?, seriesName: String?, season: Int?, episode: Int?
    public let path: String?, dateCreated: Date?, runTimeSeconds: Int?
    public let positionSeconds: Int?, played: Bool
    /// When the signed-in user last played it, on any client (the server's clock); nil if never.
    public let lastPlayedAt: Date?
    public let mediaSource: JellyfinMediaSource?

    public init(id: String, name: String, type: String, tmdbID: Int? = nil, seriesID: String? = nil, seriesName: String? = nil,
                season: Int? = nil, episode: Int? = nil, path: String? = nil, dateCreated: Date? = nil, runTimeSeconds: Int? = nil,
                positionSeconds: Int? = nil, played: Bool = false, lastPlayedAt: Date? = nil,
                mediaSource: JellyfinMediaSource? = nil) {
        self.id = id; self.name = name; self.type = type; self.tmdbID = tmdbID
        self.seriesID = seriesID; self.seriesName = seriesName; self.season = season; self.episode = episode
        self.path = path; self.dateCreated = dateCreated; self.runTimeSeconds = runTimeSeconds
        self.positionSeconds = positionSeconds; self.played = played; self.lastPlayedAt = lastPlayedAt
        self.mediaSource = mediaSource
    }
}

public struct JellyfinMediaSource: Sendable, Hashable {
    public let id: String, container: String?, size: Int64?
    public let videoCodec: String?, audioCodec: String?
    public let subtitles: [JellyfinSubtitleStream]

    public init(id: String, container: String? = nil, size: Int64? = nil, videoCodec: String? = nil, audioCodec: String? = nil,
                subtitles: [JellyfinSubtitleStream] = []) {
        self.id = id; self.container = container; self.size = size
        self.videoCodec = videoCodec; self.audioCodec = audioCodec; self.subtitles = subtitles
    }
}

public struct JellyfinSubtitleStream: Sendable, Hashable {
    public let index: Int
    public let language: String?
    public let title: String
    public let isForced: Bool
    public let isExternal: Bool

    public init(index: Int, language: String?, title: String, isForced: Bool, isExternal: Bool) {
        self.index = index; self.language = language; self.title = title; self.isForced = isForced; self.isExternal = isExternal
    }
}

// MARK: - Wire shapes

/// Dates as Jellyfin writes them: ISO 8601, often with 6 or 7 fraction digits that `ISO8601DateFormatter` rejects.
enum JellyfinDates {
    static func parse(_ text: String) -> Date? {
        var whole = text
        var fraction = 0.0
        if let dot = text.firstIndex(of: ".") {
            let digits = text[text.index(after: dot)...].prefix { $0.isNumber }
            let rest = text[text.index(dot, offsetBy: 1 + digits.count)...]
            whole = String(text[..<dot]) + rest
            fraction = Double("0." + digits) ?? 0
        }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: whole) else { return nil }
        return date.addingTimeInterval(fraction)
    }
}

/// Decodes to nil instead of failing, so one odd entry doesn't sink a page of items.
struct JellyfinLenient<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
}

struct JellyfinItemsPage: Decodable {
    let items: [JellyfinLenient<JellyfinItem>]
    let totalRecordCount: Int?
    enum CodingKeys: String, CodingKey { case items = "Items", totalRecordCount = "TotalRecordCount" }
}

struct JellyfinViewsResponse: Decodable {
    let items: [JellyfinLenient<JellyfinView>]
    enum CodingKeys: String, CodingKey { case items = "Items" }
}

extension JellyfinView: Decodable {
    enum CodingKeys: String, CodingKey { case id = "Id", name = "Name", collectionType = "CollectionType" }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(String.self, forKey: .id), name: try c.decode(String.self, forKey: .name),
                  collectionType: try? c.decodeIfPresent(String.self, forKey: .collectionType))
    }
}

extension JellyfinItem: Decodable {
    enum CodingKeys: String, CodingKey {
        case id = "Id", name = "Name", type = "Type", providerIDs = "ProviderIds", seriesID = "SeriesId", seriesName = "SeriesName"
        case season = "ParentIndexNumber", episode = "IndexNumber", path = "Path", dateCreated = "DateCreated"
        case runTimeTicks = "RunTimeTicks", userData = "UserData", mediaSources = "MediaSources"
    }
    struct UserData: Decodable {
        let playbackPositionTicks: Int64?
        let played: Bool?
        let lastPlayedDate: String?
        enum CodingKeys: String, CodingKey {
            case playbackPositionTicks = "PlaybackPositionTicks", played = "Played", lastPlayedDate = "LastPlayedDate"
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let providers = (try? c.decodeIfPresent([String: String].self, forKey: .providerIDs)) ?? nil
        let user = (try? c.decodeIfPresent(UserData.self, forKey: .userData)) ?? nil
        let ticks = (try? c.decodeIfPresent(Int64.self, forKey: .runTimeTicks)) ?? nil
        let sources = (try? c.decodeIfPresent([JellyfinLenient<JellyfinMediaSource>].self, forKey: .mediaSources)) ?? nil
        self.init(
            id: try c.decode(String.self, forKey: .id),
            name: try c.decode(String.self, forKey: .name),
            type: try c.decode(String.self, forKey: .type),
            tmdbID: providers?.first { $0.key.lowercased() == "tmdb" }.flatMap { Int($0.value) },
            seriesID: (try? c.decodeIfPresent(String.self, forKey: .seriesID)) ?? nil,
            seriesName: (try? c.decodeIfPresent(String.self, forKey: .seriesName)) ?? nil,
            season: (try? c.decodeIfPresent(Int.self, forKey: .season)) ?? nil,
            episode: (try? c.decodeIfPresent(Int.self, forKey: .episode)) ?? nil,
            path: (try? c.decodeIfPresent(String.self, forKey: .path)) ?? nil,
            dateCreated: ((try? c.decodeIfPresent(String.self, forKey: .dateCreated)) ?? nil).flatMap(JellyfinDates.parse),
            runTimeSeconds: ticks.map { Int($0 / JellyfinClient.ticksPerSecond) },
            positionSeconds: user?.playbackPositionTicks.map { Int($0 / JellyfinClient.ticksPerSecond) },
            played: user?.played ?? false,
            lastPlayedAt: user?.lastPlayedDate.flatMap(JellyfinDates.parse),
            mediaSource: sources?.compactMap(\.value).first)
    }
}

extension JellyfinMediaSource: Decodable {
    enum CodingKeys: String, CodingKey { case id = "Id", container = "Container", size = "Size", streams = "MediaStreams" }
    struct Stream: Decodable {
        let type: String?, codec: String?, language: String?, title: String?, displayTitle: String?
        let index: Int?, isForced: Bool?, isExternal: Bool?
        enum CodingKeys: String, CodingKey {
            case type = "Type", codec = "Codec", language = "Language", title = "Title", displayTitle = "DisplayTitle"
            case index = "Index", isForced = "IsForced", isExternal = "IsExternal"
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let streams = ((try? c.decodeIfPresent([JellyfinLenient<Stream>].self, forKey: .streams)) ?? nil)?.compactMap(\.value) ?? []
        let subtitles = streams.filter { $0.type == "Subtitle" }.compactMap { stream -> JellyfinSubtitleStream? in
            guard let index = stream.index else { return nil }
            let language = stream.language.flatMap { $0.isEmpty ? nil : $0 }
            let title = [stream.title, stream.displayTitle, language].compactMap { $0 }.first { !$0.isEmpty } ?? "Subtitle"
            return JellyfinSubtitleStream(index: index, language: language, title: title,
                                          isForced: stream.isForced ?? false, isExternal: stream.isExternal ?? false)
        }
        self.init(id: try c.decode(String.self, forKey: .id),
                  container: (try? c.decodeIfPresent(String.self, forKey: .container)) ?? nil,
                  size: (try? c.decodeIfPresent(Int64.self, forKey: .size)) ?? nil,
                  videoCodec: streams.first { $0.type == "Video" }?.codec,
                  audioCodec: streams.first { $0.type == "Audio" }?.codec,
                  subtitles: subtitles)
    }
}

/// A stretch of an item the server marked (an intro, an outro); times in seconds.
public struct JellyfinMediaSegment: Sendable, Hashable, Decodable {
    public let type: String, startSeconds: Double
    /// Where the segment ends; nil when the server doesn't say.
    public let endSeconds: Double?

    public init(type: String, startSeconds: Double, endSeconds: Double? = nil) {
        self.type = type; self.startSeconds = startSeconds; self.endSeconds = endSeconds
    }

    enum CodingKeys: String, CodingKey { case type = "Type", startTicks = "StartTicks", endTicks = "EndTicks" }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        startSeconds = Double(try c.decode(Int64.self, forKey: .startTicks)) / Double(JellyfinClient.ticksPerSecond)
        endSeconds = ((try? c.decodeIfPresent(Int64.self, forKey: .endTicks)) ?? nil).map { Double($0) / Double(JellyfinClient.ticksPerSecond) }
    }
}

struct JellyfinSegmentsPage: Decodable {
    let items: [JellyfinLenient<JellyfinMediaSegment>]
    enum CodingKeys: String, CodingKey { case items = "Items" }
}
