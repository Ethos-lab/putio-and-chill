import AMDBCore
import Foundation
import os

/// One Jellyfin server as a library source. Movies and episodes come with the TMDB ids Jellyfin already knows.
public struct JellyfinSource: MediaSource {
    public let server: JellyfinServer
    let client: JellyfinClient
    /// How long the library read waits for the server's first answer: one that's off or unreachable fails within it
    /// (the update shows the other sources meanwhile, and keeps this one's last entries).
    let reachTimeout: Duration
    private let sessions = PlaySessions()

    public static let defaultReachTimeout: Duration = .seconds(8)

    public init(server: JellyfinServer, client: JellyfinClient, reachTimeout: Duration = defaultReachTimeout) {
        self.server = server
        self.client = client
        self.reachTimeout = reachTimeout
    }

    public var key: SourceKey { .jellyfin(serverID: server.serverID) }
    /// The server transcodes what Apple's player can't play (HLS).
    public var canTranscode: Bool { true }
    public var displayName: String { server.name }

    // MARK: Library

    public func library() async throws -> [SourceItem] {
        let client = client, userID = server.userID
        let views = try await LibraryIndex.withTimeout(reachTimeout, service: "jellyfin") { try await client.views(userID: userID) }
        var items: [SourceItem] = []
        for view in views {
            let videos = try await client.items(userID: server.userID, parentID: view.id, types: ["Movie", "Episode"])
            var seriesTMDB: [String: Int] = [:]
            if view.collectionType == "tvshows" {
                let series = try await client.items(userID: server.userID, parentID: view.id, types: ["Series"])
                for show in series { if let tmdb = show.tmdbID { seriesTMDB[show.id] = tmdb } }
            }
            items += videos.map { sourceItem($0, seriesTMDB: seriesTMDB) }
        }
        return items
    }

    func sourceItem(_ item: JellyfinItem, seriesTMDB: [String: Int]) -> SourceItem {
        let media = item.mediaSource
        let ref = JellyfinRef(serverID: server.serverID, itemID: item.id, mediaSourceID: media?.id,
                              container: media?.container, videoCodec: media?.videoCodec, audioCodec: media?.audioCodec)
        let file = PutioFile(
            id: SourceID.stable("jf:\(server.serverID):\(item.id)"), name: Self.fileName(item), contentType: nil,
            size: media?.size, createdAt: item.dateCreated.map(Self.dateString), startFrom: item.positionSeconds,
            videoMetadata: item.runTimeSeconds.map { .init(duration: Double($0)) })
        let isEpisode = item.type == "Episode"
        let entry = LibraryEntry(file: file, match: nil, folderName: isEpisode ? item.seriesName : nil, source: .jellyfin(ref))
        return SourceItem(entry: entry, known: Self.known(item, seriesTMDB: seriesTMDB), progress: Self.progress(item))
    }

    /// The server's watch state for the signed-in user.
    static func progress(_ item: JellyfinItem) -> SourceProgress {
        SourceProgress(seconds: item.positionSeconds ?? 0, played: item.played, lastPlayedAt: item.lastPlayedAt)
    }

    private static func known(_ item: JellyfinItem, seriesTMDB: [String: Int]) -> KnownMatch? {
        switch item.type {
        case "Movie":
            return item.tmdbID.map { KnownMatch(tmdbID: $0, kind: .movie) }
        case "Episode":
            guard let seriesID = item.seriesID, let tmdb = seriesTMDB[seriesID],
                  let season = item.season, let episode = item.episode else { return nil }
            return KnownMatch(tmdbID: tmdb, kind: .tv, season: season, episode: episode)
        default:
            return nil
        }
    }

    /// The server-side file's name; without a path, "<title>.<container>".
    static func fileName(_ item: JellyfinItem) -> String {
        if let path = item.path, let last = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last { return String(last) }
        let formats = (item.mediaSource?.container ?? "").split(separator: ",").map(String.init)
        guard let format = formats.contains("mp4") ? "mp4" : formats.first else { return item.name }
        return "\(item.name).\(format)"
    }

    /// Like put.io's dates: UTC, "2026-10-14T10:00:00".
    static func dateString(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withYear, .withMonth, .withDay, .withDashSeparatorInDate, .withTime, .withColonSeparatorInTime]
        return formatter.string(from: date)
    }

    // MARK: Playback

    private func ref(_ entry: LibraryEntry) throws -> JellyfinRef {
        guard case let .jellyfin(ref)? = entry.source, ref.serverID == server.serverID else {
            throw AppError.decoding(service: "jellyfin", detail: "entry \(entry.id) is not from this server")
        }
        return ref
    }

    public func playback(for entry: LibraryEntry, prefer: PlaybackPreference) async throws -> SourcePlayback {
        let ref = try ref(entry)
        switch prefer {
        case .original:
            return SourcePlayback(url: client.streamURL(itemID: ref.itemID, mediaSourceID: ref.mediaSourceID), kind: .original,
                                  fileSize: entry.file.size)
        case .hls:
            let session = await sessions.id(for: ref.itemID)
            return SourcePlayback(url: client.hlsURL(itemID: ref.itemID, mediaSourceID: ref.mediaSourceID, playSessionID: session),
                                  kind: .hls, fileSize: entry.file.size)
        }
    }

    public func position(for entry: LibraryEntry) async throws -> SourceProgress {
        let ref = try ref(entry)
        return Self.progress(try await client.item(userID: server.userID, id: ref.itemID))
    }

    public func report(_ event: PlaybackReport, for entry: LibraryEntry) async {
        guard let ref = try? ref(entry) else { return }
        let item = ref.itemID, media = ref.mediaSourceID
        do {
            switch event {
            case let .started(seconds):
                let session = await sessions.start(item)
                try await client.reportStart(itemID: item, mediaSourceID: media, positionSeconds: seconds, playSessionID: session)
            case let .progress(seconds, paused):
                // Only while a session exists: one that already ended (or never started) isn't brought back by a late tick.
                guard let session = await sessions.existing(item) else { return }
                try await client.reportProgress(itemID: item, mediaSourceID: media, positionSeconds: seconds, isPaused: paused,
                                                playSessionID: session)
            case let .stopped(seconds):
                let session = await sessions.id(for: item)
                await sessions.end(item)
                try await client.reportStopped(itemID: item, mediaSourceID: media, positionSeconds: seconds, playSessionID: session)
            case .played:
                try await client.setPlayed(true, itemID: item, userID: server.userID)
            }
        } catch {
            Self.log.error("jellyfin report failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Played or unplayed for the signed-in user (`UserPlayedItems`: POST, or DELETE).
    public func setPlayed(_ played: Bool, for entry: LibraryEntry) async {
        guard let ref = try? ref(entry) else { return }
        do {
            try await client.setPlayed(played, itemID: ref.itemID, userID: server.userID)
        } catch {
            Self.log.error("jellyfin mark failed: \(String(describing: error), privacy: .public)")
        }
    }

    public func subtitles(for entry: LibraryEntry) async throws -> [SourceSubtitle] {
        let ref = try ref(entry)
        let item = try await client.item(userID: server.userID, id: ref.itemID)
        guard let media = item.mediaSource else { return [] }
        return media.subtitles.map { stream in
            SourceSubtitle(id: String(stream.index), language: stream.language, title: stream.title,
                           url: client.subtitleURL(itemID: ref.itemID, mediaSourceID: media.id, index: stream.index),
                           isForced: stream.isForced)
        }
    }

    public var canHaveCreditsMarker: Bool { true }

    public func creditsStart(for entry: LibraryEntry) async -> Double? {
        guard let ref = try? ref(entry),
              let segments = try? await client.mediaSegments(itemID: ref.itemID, types: ["Outro"]) else { return nil }
        return segments.filter { $0.type == "Outro" }.map(\.startSeconds).max()
    }

    /// The earliest Intro segment with an end after its start.
    public func introRange(for entry: LibraryEntry) async -> ClosedRange<Double>? {
        guard let ref = try? ref(entry),
              let segments = try? await client.mediaSegments(itemID: ref.itemID, types: ["Intro"]) else { return nil }
        let intro = segments
            .filter { $0.type == "Intro" && ($0.endSeconds ?? 0) > $0.startSeconds }
            .min { $0.startSeconds < $1.startSeconds }
        guard let intro, let end = intro.endSeconds else { return nil }
        return intro.startSeconds...end
    }

    private static let log = Logger(subsystem: "AMDB", category: "jellyfin")
}

/// One play session id per item while it plays (from asking for its stream, or its start, until it stops): the
/// transcode and the reports share it, so the server ends the transcode when playback stops.
private actor PlaySessions {
    private var ids: [String: String] = [:]

    func start(_ item: String) -> String {
        if let id = ids[item] { return id }
        let id = UUID().uuidString
        ids[item] = id
        return id
    }

    func id(for item: String) -> String {
        if let id = ids[item] { return id }
        return start(item)
    }

    func existing(_ item: String) -> String? { ids[item] }

    func end(_ item: String) { ids[item] = nil }
}
