import Foundation

/// How this install introduces itself to Plex (the `X-Plex-*` headers).
public struct PlexAuth: Sendable, Hashable {
    public let deviceName: String
    public let deviceID: String
    public let appVersion: String
    /// "iOS", "tvOS" or "macOS".
    public let platform: String
    public let token: String?

    public init(deviceName: String, deviceID: String, appVersion: String, platform: String, token: String?) {
        self.deviceName = deviceName
        self.deviceID = deviceID
        self.appVersion = appVersion
        self.platform = platform
        self.token = token
    }

    public func with(token: String?) -> PlexAuth {
        PlexAuth(deviceName: deviceName, deviceID: deviceID, appVersion: appVersion, platform: platform, token: token)
    }
}

public struct PlexPin: Sendable, Hashable, Decodable {
    public let id: Int
    public let code: String
    public init(id: Int, code: String) { self.id = id; self.code = code }
}

public struct PlexUser: Sendable, Hashable, Decodable {
    public let username: String
    public let uuid: String
    public init(username: String, uuid: String) { self.username = username; self.uuid = uuid }
}

public struct PlexConnection: Sendable, Hashable {
    public let uri: URL
    public let isLocal: Bool
    public let isRelay: Bool
    public let protocolName: String?
    public let address: String?
    public let port: Int?

    public init(uri: URL, isLocal: Bool, isRelay: Bool, protocolName: String? = nil, address: String? = nil, port: Int? = nil) {
        self.uri = uri; self.isLocal = isLocal; self.isRelay = isRelay
        self.protocolName = protocolName; self.address = address; self.port = port
    }
}

public struct PlexServer: Sendable, Hashable {
    public let name: String
    public let clientIdentifier: String
    public let accessToken: String
    public let connections: [PlexConnection]

    public init(name: String, clientIdentifier: String, accessToken: String, connections: [PlexConnection]) {
        self.name = name; self.clientIdentifier = clientIdentifier
        self.accessToken = accessToken; self.connections = connections
    }
}

public struct PlexIdentity: Sendable, Hashable {
    public let machineIdentifier: String
    public let version: String?
    public init(machineIdentifier: String, version: String?) { self.machineIdentifier = machineIdentifier; self.version = version }
}

/// A movie or show library.
public struct PlexSection: Sendable, Hashable {
    public let key: String
    public let title: String
    /// "movie" or "show".
    public let type: String
    public init(key: String, title: String, type: String) { self.key = key; self.title = title; self.type = type }
}

/// What `items(sectionKey:type:)` lists (Plex's numeric `type` query).
public enum PlexItemType: Int, Sendable {
    case movie = 1, show = 2, episode = 4
}

/// A movie, show or episode.
public struct PlexItem: Sendable, Hashable {
    public let ratingKey: String, title: String, type: String
    public let year: Int?
    public let tmdbID: Int?, imdbID: String?
    public let showRatingKey: String?, showTitle: String?, season: Int?, episode: Int?
    public let addedAt: Date?, runTimeSeconds: Int?
    public let positionSeconds: Int?, viewCount: Int
    public let lastViewedAt: Date?
    public let media: PlexMedia?
    public let markers: [PlexMarker]

    public var played: Bool { viewCount > 0 }

    /// Where the server says the credits start, in seconds: the credits marker flagged final if there is one, else the
    /// one that starts last. Intro and other markers don't count.
    public var creditsStartSeconds: Double? {
        let credits = markers.filter { $0.type == "credits" }
        let pick = credits.last(where: \.isFinal) ?? credits.max(by: { $0.startMs < $1.startMs })
        return pick.map { Double($0.startMs) / 1000 }
    }

    /// Where the server says the intro is, in seconds: the first intro marker with an end after its start.
    public var introSeconds: ClosedRange<Double>? {
        for marker in markers where marker.type == "intro" {
            guard let endMs = marker.endMs, endMs > marker.startMs else { continue }
            return Double(marker.startMs) / 1000...Double(endMs) / 1000
        }
        return nil
    }

    public init(ratingKey: String, title: String, type: String, year: Int? = nil, tmdbID: Int? = nil, imdbID: String? = nil,
                showRatingKey: String? = nil, showTitle: String? = nil, season: Int? = nil, episode: Int? = nil,
                addedAt: Date? = nil, runTimeSeconds: Int? = nil, positionSeconds: Int? = nil, viewCount: Int = 0,
                lastViewedAt: Date? = nil, media: PlexMedia? = nil, markers: [PlexMarker] = []) {
        self.ratingKey = ratingKey; self.title = title; self.type = type; self.year = year
        self.tmdbID = tmdbID; self.imdbID = imdbID
        self.showRatingKey = showRatingKey; self.showTitle = showTitle; self.season = season; self.episode = episode
        self.addedAt = addedAt; self.runTimeSeconds = runTimeSeconds
        self.positionSeconds = positionSeconds; self.viewCount = viewCount
        self.lastViewedAt = lastViewedAt; self.media = media; self.markers = markers
    }
}

/// A server-detected marker (intro, credits) inside an item's metadata; offsets are milliseconds.
public struct PlexMarker: Sendable, Hashable, Decodable {
    public let type: String, startMs: Int64, isFinal: Bool
    /// Where the marker ends (`endTimeOffset`); nil when the server doesn't say.
    public let endMs: Int64?

    public init(type: String, startMs: Int64, endMs: Int64? = nil, isFinal: Bool = false) {
        self.type = type; self.startMs = startMs; self.endMs = endMs; self.isFinal = isFinal
    }

    enum CodingKeys: String, CodingKey { case type, startTimeOffset, endTimeOffset, final }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        type = try c.decode(String.self, forKey: .type)
        startMs = try c.decode(PlexLooseInt.self, forKey: .startTimeOffset).value
        endMs = ((try? c.decodeIfPresent(PlexLooseInt.self, forKey: .endTimeOffset)) ?? nil)?.value
        isFinal = ((try? c.decodeIfPresent(PlexLooseBool.self, forKey: .final)) ?? nil)?.value ?? false
    }
}

private struct PlexLooseInt: Decodable {
    let value: Int64
    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let n = try? c.decode(Int64.self) { value = n }
        else if let text = try? c.decode(String.self), let n = Int64(text) { value = n }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "not a number") }
    }
}

/// The first `Media` version of an item (its first `Part`).
public struct PlexMedia: Sendable, Hashable {
    public let container: String?, videoCodec: String?, audioCodec: String?
    public let partKey: String?, file: String?, size: Int64?
    public let subtitles: [PlexSubtitleStream]

    public init(container: String? = nil, videoCodec: String? = nil, audioCodec: String? = nil, partKey: String? = nil,
                file: String? = nil, size: Int64? = nil, subtitles: [PlexSubtitleStream] = []) {
        self.container = container; self.videoCodec = videoCodec; self.audioCodec = audioCodec
        self.partKey = partKey; self.file = file; self.size = size; self.subtitles = subtitles
    }
}

public struct PlexSubtitleStream: Sendable, Hashable {
    public let id: Int
    public let language: String?
    public let title: String
    public let isForced: Bool
    public let codec: String?
    /// Set for external (sidecar) subtitles: fetch with `subtitleURL(streamKey:)`. Embedded ones have none.
    public let key: String?
    public var isExternal: Bool { key != nil }

    public init(id: Int, language: String?, title: String, isForced: Bool, codec: String? = nil, key: String?) {
        self.id = id; self.language = language; self.title = title; self.isForced = isForced; self.codec = codec; self.key = key
    }
}

// MARK: - Wire shapes

/// Decodes to nil instead of failing, so one odd entry doesn't sink a page of items.
struct PlexLenient<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
}

/// A string Plex sometimes sends as a number (`ratingKey`, section `key`).
struct PlexLooseString: Decodable {
    let value: String
    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let text = try? c.decode(String.self) { value = text }
        else { value = String(try c.decode(Int64.self)) }
    }
}

private struct PlexLooseBool: Decodable {
    let value: Bool
    init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let flag = try? c.decode(Bool.self) { value = flag }
        else if let number = try? c.decode(Int.self) { value = number != 0 }
        else if let text = try? c.decode(String.self) { value = ["1", "true"].contains(text.lowercased()) }
        else { value = false }
    }
}

struct PlexContainer<Entry: Decodable>: Decodable {
    let size: Int?
    let totalSize: Int?
    let entries: [PlexLenient<Entry>]

    private struct Keys: CodingKey {
        var stringValue: String; var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
    enum Outer: String, CodingKey { case mediaContainer = "MediaContainer" }
    enum Inner: String, CodingKey { case size, totalSize, metadata = "Metadata", directory = "Directory" }

    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: Outer.self).nestedContainer(keyedBy: Inner.self, forKey: .mediaContainer)
        size = (try? c.decodeIfPresent(Int.self, forKey: .size)) ?? nil
        totalSize = (try? c.decodeIfPresent(Int.self, forKey: .totalSize)) ?? nil
        let list = try? c.decodeIfPresent([PlexLenient<Entry>].self, forKey: .metadata)
        let dirs = try? c.decodeIfPresent([PlexLenient<Entry>].self, forKey: .directory)
        entries = (list ?? nil) ?? (dirs ?? nil) ?? []
    }
}

extension PlexSection: Decodable {
    enum CodingKeys: String, CodingKey { case key, title, type }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(key: try c.decode(PlexLooseString.self, forKey: .key).value,
                  title: try c.decode(String.self, forKey: .title), type: try c.decode(String.self, forKey: .type))
    }
}

extension PlexConnection: Decodable {
    enum CodingKeys: String, CodingKey { case uri, local, relay, protocolName = "protocol", address, port }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let uri = URL(string: try c.decode(String.self, forKey: .uri)), uri.host() != nil else {
            throw DecodingError.dataCorruptedError(forKey: .uri, in: c, debugDescription: "bad uri")
        }
        self.init(uri: uri,
                  isLocal: (try? c.decodeIfPresent(PlexLooseBool.self, forKey: .local))??.value ?? false,
                  isRelay: (try? c.decodeIfPresent(PlexLooseBool.self, forKey: .relay))??.value ?? false,
                  protocolName: (try? c.decodeIfPresent(String.self, forKey: .protocolName)) ?? nil,
                  address: (try? c.decodeIfPresent(String.self, forKey: .address)) ?? nil,
                  port: (try? c.decodeIfPresent(Int.self, forKey: .port)) ?? nil)
    }
}

extension PlexServer: Decodable {
    enum CodingKeys: String, CodingKey { case name, clientIdentifier, provides, accessToken, connections }
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let provides = (try? c.decodeIfPresent(String.self, forKey: .provides)) ?? nil ?? ""
        guard provides.split(separator: ",").contains("server") else {
            throw DecodingError.dataCorruptedError(forKey: .provides, in: c, debugDescription: "not a server")
        }
        let connections = ((try? c.decodeIfPresent([PlexLenient<PlexConnection>].self, forKey: .connections)) ?? nil) ?? []
        self.init(name: try c.decode(String.self, forKey: .name),
                  clientIdentifier: try c.decode(String.self, forKey: .clientIdentifier),
                  accessToken: try c.decode(String.self, forKey: .accessToken),
                  connections: connections.compactMap(\.value))
    }
}

extension PlexItem: Decodable {
    enum CodingKeys: String, CodingKey {
        case ratingKey, title, type, year, guids = "Guid", grandparentRatingKey, grandparentTitle
        case season = "parentIndex", episode = "index", addedAt, duration, viewOffset, viewCount, lastViewedAt
        case media = "Media", markers = "Marker"
    }
    struct Guid: Decodable { let id: String? }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let guids = (((try? c.decodeIfPresent([PlexLenient<Guid>].self, forKey: .guids)) ?? nil) ?? []).compactMap { $0.value?.id }
        func number(_ key: CodingKeys) -> Int64? { (try? c.decodeIfPresent(Int64.self, forKey: key)) ?? nil }
        func text(_ key: CodingKeys) -> String? { (try? c.decodeIfPresent(String.self, forKey: key)) ?? nil }
        let medias = ((try? c.decodeIfPresent([PlexLenient<PlexMedia>].self, forKey: .media)) ?? nil) ?? []
        self.init(
            ratingKey: try c.decode(PlexLooseString.self, forKey: .ratingKey).value,
            title: try c.decode(String.self, forKey: .title),
            type: text(.type) ?? "",
            year: number(.year).map(Int.init),
            tmdbID: guids.lazy.compactMap { $0.hasPrefix("tmdb://") ? Int($0.dropFirst(7)) : nil }.first,
            imdbID: guids.lazy.compactMap { $0.hasPrefix("imdb://") ? String($0.dropFirst(7)) : nil }.first,
            showRatingKey: (try? c.decodeIfPresent(PlexLooseString.self, forKey: .grandparentRatingKey))??.value,
            showTitle: text(.grandparentTitle),
            season: number(.season).map(Int.init), episode: number(.episode).map(Int.init),
            addedAt: number(.addedAt).map { Date(timeIntervalSince1970: TimeInterval($0)) },
            runTimeSeconds: number(.duration).map { Int($0 / 1000) },
            positionSeconds: number(.viewOffset).map { Int($0 / 1000) },
            viewCount: number(.viewCount).map(Int.init) ?? 0,
            lastViewedAt: number(.lastViewedAt).map { Date(timeIntervalSince1970: TimeInterval($0)) },
            media: medias.compactMap(\.value).first,
            markers: (((try? c.decodeIfPresent([PlexLenient<PlexMarker>].self, forKey: .markers)) ?? nil) ?? []).compactMap(\.value))
    }
}

extension PlexMedia: Decodable {
    enum CodingKeys: String, CodingKey { case container, videoCodec, audioCodec, parts = "Part" }
    struct Part: Decodable {
        let key: String?, file: String?, size: Int64?
        let streams: [PlexLenient<Stream>]?
        enum CodingKeys: String, CodingKey { case key, file, size, streams = "Stream" }
    }
    struct Stream: Decodable {
        let id: Int?, streamType: Int?, codec: String?, languageCode: String?, language: String?
        let displayTitle: String?, title: String?, key: String?
        let forced: Bool
        enum CodingKeys: String, CodingKey {
            case id, streamType, codec, languageCode, language, displayTitle, title, key, forced
        }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = (try? c.decodeIfPresent(Int.self, forKey: .id)) ?? nil
            streamType = (try? c.decodeIfPresent(Int.self, forKey: .streamType)) ?? nil
            codec = (try? c.decodeIfPresent(String.self, forKey: .codec)) ?? nil
            languageCode = (try? c.decodeIfPresent(String.self, forKey: .languageCode)) ?? nil
            language = (try? c.decodeIfPresent(String.self, forKey: .language)) ?? nil
            displayTitle = (try? c.decodeIfPresent(String.self, forKey: .displayTitle)) ?? nil
            title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? nil
            key = (try? c.decodeIfPresent(String.self, forKey: .key)) ?? nil
            forced = (try? c.decodeIfPresent(PlexLooseBool.self, forKey: .forced))??.value ?? false
        }
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let parts = (((try? c.decodeIfPresent([PlexLenient<Part>].self, forKey: .parts)) ?? nil) ?? []).compactMap(\.value)
        let part = parts.first
        let streams = (part?.streams ?? []).compactMap(\.value)
        let subtitles = streams.compactMap { stream -> PlexSubtitleStream? in
            guard stream.streamType == 3, let id = stream.id else { return nil }
            let language = stream.languageCode.flatMap { $0.isEmpty ? nil : $0 }
            let title = [stream.displayTitle, stream.title, stream.language, language].compactMap { $0 }.first { !$0.isEmpty } ?? "Subtitle"
            return PlexSubtitleStream(id: id, language: language, title: title, isForced: stream.forced, codec: stream.codec,
                                      key: stream.key.flatMap { $0.isEmpty ? nil : $0 })
        }
        func text(_ key: CodingKeys) -> String? { (try? c.decodeIfPresent(String.self, forKey: key)) ?? nil }
        self.init(container: text(.container),
                  videoCodec: text(.videoCodec) ?? streams.first { $0.streamType == 1 }?.codec,
                  audioCodec: text(.audioCodec) ?? streams.first { $0.streamType == 2 }?.codec,
                  partKey: part?.key, file: part?.file, size: part?.size, subtitles: subtitles)
    }
}
