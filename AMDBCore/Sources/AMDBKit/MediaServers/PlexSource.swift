import AMDBCore
import Foundation
import os

/// The signed-in Plex account (its token lives in the keychain, account `plex.account`).
public struct PlexAccount: Codable, Hashable, Sendable {
    public let username: String
    public let uuid: String

    public init(username: String, uuid: String) { self.username = username; self.uuid = uuid }
}

/// One of the addresses plex.tv lists for a server.
public struct PlexEndpoint: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case local, remote, relay }

    public let uri: URL
    public let isLocal: Bool
    public let isRelay: Bool

    public init(uri: URL, isLocal: Bool, isRelay: Bool) { self.uri = uri; self.isLocal = isLocal; self.isRelay = isRelay }

    public var kind: Kind { isRelay ? .relay : isLocal ? .local : .remote }

    var isHTTPS: Bool { uri.scheme?.lowercased() == "https" }
}

/// A Plex Media Server the account reaches: its addresses, the one that answered last, and whether the user hid it
/// (its token lives in the keychain, account `plex.<serverID>`).
public struct PlexServerRecord: Codable, Hashable, Sendable {
    /// The server's `clientIdentifier`.
    public let serverID: String
    public var name: String
    /// As plex.tv listed them.
    public var connections: [PlexEndpoint]
    /// The address that answered last; nil until one did.
    public var connection: URL?
    /// Hidden servers stay listed but aren't sources (not read, not shown in the library).
    public var isHidden: Bool

    public init(serverID: String, name: String, connections: [PlexEndpoint], connection: URL? = nil, isHidden: Bool = false) {
        self.serverID = serverID; self.name = name; self.connections = connections
        self.connection = connection; self.isHidden = isHidden
    }

    public init(_ server: PlexServer) {
        self.init(serverID: server.clientIdentifier, name: server.name,
                  connections: server.connections.map { PlexEndpoint(uri: $0.uri, isLocal: $0.isLocal, isRelay: $0.isRelay) })
    }

    /// The order addresses are tried in: on the home network, then direct over the internet, then Plex's relay;
    /// within each class https (including `*.plex.direct`) before plain http. Plain http is used only on the home
    /// network (as with Jellyfin): a remote or relay address without TLS is left out, since its token and video
    /// would cross the internet in the clear.
    public var preferredConnections: [PlexEndpoint] {
        [PlexEndpoint.Kind.local, .remote, .relay].flatMap { kind in
            let group = connections.filter { $0.kind == kind }
            let https = group.filter { $0.isHTTPS }
            return kind == .local ? https + group.filter { !$0.isHTTPS } : https
        }
    }

    /// How the server is reached now (local, remote or relay); nil before any address answered.
    public var connectionKind: PlexEndpoint.Kind? {
        guard let connection else { return nil }
        return connections.first { $0.uri == connection }?.kind
    }

    enum CodingKeys: String, CodingKey { case serverID, name, connections, connection, isHidden }

    /// Only the id and name are required, so records saved by other versions keep loading.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        serverID = try c.decode(String.self, forKey: .serverID)
        name = try c.decode(String.self, forKey: .name)
        connections = (try? c.decodeIfPresent([PlexEndpoint].self, forKey: .connections)) ?? nil ?? []
        connection = (try? c.decodeIfPresent(URL.self, forKey: .connection)) ?? nil
        isHidden = (try? c.decodeIfPresent(Bool.self, forKey: .isHidden)) ?? nil ?? false
    }
}

/// One Plex Media Server as a library source. Movies and episodes come with the TMDB ids Plex already knows.
public struct PlexSource: MediaSource {
    public let server: PlexServerRecord
    /// A client for the server at one of its addresses (with the server's token).
    let makeClient: @Sendable (URL) -> PlexServerClient
    /// How long the library read waits for the server's first answer (like `JellyfinSource.reachTimeout`).
    let reachTimeout: Duration
    let connector: PlexConnector
    private let onLibraryRead: @Sendable () async -> Void
    private let sessions = PlexSessions()

    public static let defaultReachTimeout: Duration = .seconds(8)
    /// How long each address may take to say who it is when one is picked.
    public static let defaultProbeTimeout: Duration = .seconds(5)
    /// A plain-http address in use proves who it is again after this long (see `PlexConnector.base()`).
    public static let defaultReverifyAfter: Duration = .seconds(600)

    /// - Parameters:
    ///   - reverifyAfter: how long a plain-http address stays trusted after it last proved who it is.
    ///   - onConnection: told when another address than before answered (to remember it).
    ///   - onLibraryRead: told when a library read starts (the registry refreshes the account's servers then).
    public init(server: PlexServerRecord, makeClient: @escaping @Sendable (URL) -> PlexServerClient,
                reachTimeout: Duration = defaultReachTimeout, probeTimeout: Duration = defaultProbeTimeout,
                reverifyAfter: Duration = defaultReverifyAfter,
                onConnection: @escaping @Sendable (URL) async -> Void = { _ in },
                onLibraryRead: @escaping @Sendable () async -> Void = {}) {
        self.onLibraryRead = onLibraryRead
        self.server = server
        self.makeClient = makeClient
        self.reachTimeout = reachTimeout
        let endpoints = server.preferredConnections
        // A remembered address that's no longer one to use (plain http away from home) is picked again.
        let current = server.connection.flatMap { url in endpoints.contains { $0.uri == url } ? url : nil }
        connector = PlexConnector(serverID: server.serverID, endpoints: endpoints, current: current,
                                  probeTimeout: probeTimeout, reverifyAfter: reverifyAfter, makeClient: makeClient,
                                  onChange: onConnection)
    }

    public var key: SourceKey { .plex(serverID: server.serverID) }
    /// The server transcodes what Apple's player can't play (HLS).
    public var canTranscode: Bool { true }
    public var displayName: String { server.name }

    // MARK: Library

    /// Reads every movie and show library. When the server can't be reached at the address in use, another one is
    /// picked (left home: the remote address) and the read is tried once more there. When the address in use isn't a
    /// local one, the better classes are probed in the background (the read doesn't wait for it), so the next read
    /// goes back to the local address once home; a working local address is never swapped for a worse one.
    public func library() async throws -> [SourceItem] {
        await onLibraryRead()
        await connector.upgradeInBackground()
        return try await withClient { try await read($0) }
    }

    /// Runs `work` at the address in use; on a network error another address is picked and `work` runs once more.
    private func withClient<T>(_ work: (PlexServerClient) async throws -> T) async throws -> T {
        let base = try await connector.base()
        do {
            return try await work(makeClient(base))
        } catch where Self.isUnreachable(error) {
            guard let other = await connector.repick(), other != base else { throw error }
            return try await work(makeClient(other))
        }
    }

    private func read(_ client: PlexServerClient) async throws -> [SourceItem] {
        let sections = try await LibraryIndex.withTimeout(reachTimeout, service: "plex") { try await client.sections() }
        var items: [SourceItem] = []
        for section in sections {
            switch section.type {
            case "movie":
                items += try await client.items(sectionKey: section.key, type: .movie).map { sourceItem($0, showTMDB: [:]) }
            case "show":
                var showTMDB: [String: Int] = [:]
                for show in try await client.items(sectionKey: section.key, type: .show) {
                    if let tmdb = show.tmdbID { showTMDB[show.ratingKey] = tmdb }
                }
                items += try await client.items(sectionKey: section.key, type: .episode).map { sourceItem($0, showTMDB: showTMDB) }
            default:
                continue
            }
        }
        return items
    }

    func sourceItem(_ item: PlexItem, showTMDB: [String: Int]) -> SourceItem {
        let media = item.media
        let ref = PlexRef(serverID: server.serverID, ratingKey: item.ratingKey, partKey: media?.partKey,
                          container: media?.container, videoCodec: media?.videoCodec, audioCodec: media?.audioCodec)
        let file = PutioFile(
            id: SourceID.stable("px:\(server.serverID):\(item.ratingKey)"), name: Self.fileName(item), size: media?.size,
            createdAt: item.addedAt.map(JellyfinSource.dateString), startFrom: item.positionSeconds,
            videoMetadata: item.runTimeSeconds.map { .init(duration: Double($0)) })
        let isEpisode = item.type == "episode"
        let entry = LibraryEntry(file: file, match: nil, folderName: isEpisode ? item.showTitle : nil, source: .plex(ref))
        return SourceItem(entry: entry, known: Self.known(item, showTMDB: showTMDB), progress: Self.progress(item))
    }

    /// The server's watch state for the signed-in user.
    static func progress(_ item: PlexItem) -> SourceProgress {
        SourceProgress(seconds: item.positionSeconds ?? 0, played: item.played, lastPlayedAt: item.lastViewedAt)
    }

    private static func known(_ item: PlexItem, showTMDB: [String: Int]) -> KnownMatch? {
        switch item.type {
        case "movie":
            return item.tmdbID.map { KnownMatch(tmdbID: $0, kind: .movie) }
        case "episode":
            guard let show = item.showRatingKey, let tmdb = showTMDB[show],
                  let season = item.season, let episode = item.episode else { return nil }
            return KnownMatch(tmdbID: tmdb, kind: .tv, season: season, episode: episode)
        default:
            return nil
        }
    }

    /// The server-side file's name; without a path, "<title>.<container>".
    static func fileName(_ item: PlexItem) -> String {
        if let path = item.media?.file, let last = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last { return String(last) }
        guard let container = item.media?.container?.split(separator: ",").first else { return item.title }
        return "\(item.title).\(container)"
    }

    /// The address can't be reached (no answer, the connection dropped, a timeout); not a server that answered with
    /// an error.
    static func isUnreachable(_ error: any Error) -> Bool {
        switch error {
        case AppError.transport, AppError.timeout, AppError.offline: true
        case let error as URLError: error.code != .cancelled
        default: false
        }
    }

    // MARK: Playback

    private func ref(_ entry: LibraryEntry) throws -> PlexRef {
        guard case let .plex(ref)? = entry.source, ref.serverID == server.serverID else {
            throw AppError.decoding(service: "plex", detail: "entry \(entry.id) is not from this server")
        }
        return ref
    }

    /// The original file, or Plex's HLS transcode. Over Plex's relay (about 2 Mbps) the original isn't offered: the
    /// transcode comes instead, at 720p and 2 Mbps; a direct remote address keeps the original (most are fast enough).
    public func playback(for entry: LibraryEntry, prefer: PlaybackPreference) async throws -> SourcePlayback {
        let ref = try ref(entry)
        let base = try await connector.base()
        let relay = connector.kind(of: base) == .relay
        if prefer == .original, !relay {
            guard let partKey = ref.partKey else {
                throw AppError.decoding(service: "plex", detail: "item \(ref.ratingKey) has no file")
            }
            return SourcePlayback(url: makeClient(base).originalURL(partKey: partKey), kind: .original, fileSize: entry.file.size)
        }
        let session = await sessions.id(for: ref.ratingKey)
        let url = makeClient(base).hlsURL(ratingKey: ref.ratingKey, session: session, videoCodec: ref.videoCodec,
                                          limit: relay ? .relay : nil)
        return SourcePlayback(url: url, kind: .hls, fileSize: entry.file.size)
    }

    public func position(for entry: LibraryEntry) async throws -> SourceProgress {
        let ref = try ref(entry)
        return Self.progress(try await withClient { try await $0.metadata(ratingKey: ref.ratingKey) })
    }

    public func report(_ event: PlaybackReport, for entry: LibraryEntry) async {
        guard let ref = try? ref(entry) else { return }
        let key = ref.ratingKey
        let durationMs = entry.file.duration.map { $0 * 1000 }.flatMap { $0 > 0 ? $0 : nil }
        do {
            switch event {
            case let .started(seconds):
                await sessions.start(key)
                let hls = await sessions.transcode(key)
                try await withClient { try await $0.timeline(ratingKey: key, state: .playing, timeMs: seconds * 1000, durationMs: durationMs, session: hls) }
                await sessions.reported(key, seconds: seconds)
            case let .progress(seconds, paused):
                // Only while a playback is on: one that already ended (or never started) isn't brought back by a late tick.
                guard await sessions.existing(key) != nil else { return }
                let hls = await sessions.transcode(key)
                try await withClient {
                    try await $0.timeline(ratingKey: key, state: paused ? .paused : .playing, timeMs: seconds * 1000,
                                          durationMs: durationMs, session: hls)
                }
                await sessions.reported(key, seconds: seconds)
            case let .stopped(seconds):
                // Watched to the end the session reports 0; when the scrobble was skipped for a timeline at or past 90%,
                // the real last position goes instead (a server threshold above 90% would lose it).
                let seconds = seconds == 0 ? (await sessions.skippedScrobblePosition(key) ?? 0) : seconds
                let hls = await sessions.end(key)
                do {
                    try await withClient { try await $0.timeline(ratingKey: key, state: .stopped, timeMs: seconds * 1000, durationMs: durationMs, session: hls) }
                } catch {
                    Self.log.error("plex report failed: \(String(describing: error), privacy: .public)")
                }
                await stopTranscode(hls)
            case .played:
                // Once per playback: Plex counts every scrobble as another view.
                guard await sessions.markPlayed(key) else { return }
                // The server marks the item played itself once a timeline it was sent passes about 90%; a scrobble on
                // top would count a second view.
                if let duration = entry.file.duration, duration > 0, let last = await sessions.lastReported(key),
                   Double(last) >= Self.serverPlayedFraction * Double(duration) {
                    await sessions.skippedScrobble(key, at: last)
                    return
                }
                try await withClient { try await $0.scrobble(ratingKey: key) }
            }
        } catch {
            Self.log.error("plex report failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Where Plex Media Server counts an item played from the timeline alone.
    static let serverPlayedFraction = 0.9

    /// Played (scrobble) or unplayed (unscrobble), by hand.
    public func setPlayed(_ played: Bool, for entry: LibraryEntry) async {
        guard let ref = try? ref(entry) else { return }
        let key = ref.ratingKey
        do {
            if played {
                try await withClient { try await $0.scrobble(ratingKey: key) }
            } else {
                try await withClient { try await $0.unscrobble(ratingKey: key) }
            }
        } catch {
            Self.log.error("plex mark failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Best effort: the server also ends an idle transcode by itself.
    private func stopTranscode(_ session: String?) async {
        guard let session else { return }
        _ = try? await withClient { try await $0.stopTranscode(session: session) }
    }

    /// The external subtitle files the app reads (SRT and WebVTT, with a `key`); embedded tracks are the player's, and
    /// ASS or image subtitles (VobSub, PGS) don't parse as text.
    public func subtitles(for entry: LibraryEntry) async throws -> [SourceSubtitle] {
        let ref = try ref(entry)
        let (client, item) = try await withClient { client in (client, try await client.metadata(ratingKey: ref.ratingKey)) }
        return (item.media?.subtitles ?? []).compactMap { stream in
            guard let key = stream.key, Self.isTextSubtitle(stream.codec) else { return nil }
            return SourceSubtitle(id: String(stream.id), language: stream.language, title: stream.title,
                                  url: client.subtitleURL(streamKey: key), isForced: stream.isForced)
        }
    }

    public var canHaveCreditsMarker: Bool { true }

    public func creditsStart(for entry: LibraryEntry) async -> Double? {
        guard let ref = try? ref(entry) else { return nil }
        let item = try? await withClient { try await $0.metadata(ratingKey: ref.ratingKey, includeMarkers: true) }
        return item?.creditsStartSeconds
    }

    public func introRange(for entry: LibraryEntry) async -> ClosedRange<Double>? {
        guard let ref = try? ref(entry) else { return nil }
        let item = try? await withClient { try await $0.metadata(ratingKey: ref.ratingKey, includeMarkers: true) }
        return item?.introSeconds
    }

    /// SRT or WebVTT (what `SubtitleParser` reads); a file Plex names no codec for is tried too.
    static func isTextSubtitle(_ codec: String?) -> Bool {
        guard let codec = codec?.lowercased(), !codec.isEmpty else { return true }
        return ["srt", "subrip", "vtt", "webvtt"].contains(codec)
    }

    private static let log = Logger(subsystem: "AMDB", category: "plex")
}

/// Which of a server's addresses requests go to: the one that answered last, picked again when it stops answering,
/// and traded for a better class (local over remote over relay) once one answers.
///
/// The server's token goes only to an address that proved it is this server (`GET /identity`, tokenless, answering
/// with its `machineIdentifier`). An https address (including `*.plex.direct`) is held to that by TLS too; a plain-http
/// one (only ever on the home network) has nothing else, so before its first authenticated request after launch, again
/// once `reverifyAfter` has passed and after a network failure, it is asked who it is first; one that doesn't answer
/// as this server is replaced by a new pick. The limit: a device on the network that knows the machine identifier (it
/// isn't secret) could still answer as the server.
final actor PlexConnector {
    private let serverID: String
    private let endpoints: [PlexEndpoint]
    private let probeTimeout: Duration
    private let reverifyAfter: Duration
    private let makeClient: @Sendable (URL) -> PlexServerClient
    private let onChange: @Sendable (URL) async -> Void
    private(set) var current: URL?
    /// When `current` last proved who it is; nil when it hasn't since launch or a network failure.
    private var verifiedAt: ContinuousClock.Instant?
    private var picking: Task<URL?, Never>?
    private var verifying: (url: URL, task: Task<Bool, Never>)?
    private var upgrading = false

    init(serverID: String, endpoints: [PlexEndpoint], current: URL?, probeTimeout: Duration,
         reverifyAfter: Duration = PlexSource.defaultReverifyAfter,
         makeClient: @escaping @Sendable (URL) -> PlexServerClient, onChange: @escaping @Sendable (URL) async -> Void) {
        self.serverID = serverID; self.endpoints = endpoints; self.current = current
        self.probeTimeout = probeTimeout; self.reverifyAfter = reverifyAfter
        self.makeClient = makeClient; self.onChange = onChange
    }

    /// The address in use; the first time, one is picked. A plain-http address is checked first when it's due (see
    /// the type's comment); when it doesn't answer as this server, another one is picked.
    func base() async throws -> URL {
        if let url = current {
            if isTrusted(url) { return url }
            let ok = await verify(url)
            // A pick that finished meanwhile chose a proven address.
            if let now = current, now != url { return now }
            if ok { return url }
        }
        if let picked = await repick() { return picked }
        throw AppError.transport("plex: none of the server's addresses answered")
    }

    /// https relies on TLS; plain http on a check younger than `reverifyAfter`.
    private func isTrusted(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "https" { return true }
        guard let verifiedAt else { return false }
        return verifiedAt.duration(to: .now) < reverifyAfter
    }

    /// Asks `url` who it is (tokenless); callers at the same time share one check.
    private func verify(_ url: URL) async -> Bool {
        if let verifying, verifying.url == url { return await verifying.task.value }
        let (serverID, timeout, makeClient) = (serverID, probeTimeout, makeClient)
        let task = Task { await Self.answersAsServer(url, serverID: serverID, timeout: timeout, makeClient: makeClient) }
        verifying = (url, task)
        let ok = await task.value
        if verifying?.url == url { verifying = nil }
        if ok, current == url { verifiedAt = .now }
        return ok
    }

    /// Tries the classes in order (local, remote, relay); the addresses of a class are probed together (https first, see `httpsHeadStart`), up to
    /// `probeTimeout`, and the first to answer as this server is used from now on. nil (and the address in use
    /// kept, to be checked again before its next use) when none does. Callers at the same time share one pick.
    func repick() async -> URL? {
        if let picking { return await picking.value }
        let (endpoints, serverID, timeout, makeClient) = (endpoints, serverID, probeTimeout, makeClient)
        let task = Task { await Self.pick(endpoints, serverID: serverID, timeout: timeout, makeClient: makeClient) }
        picking = task
        let picked = await task.value
        picking = nil
        if picked == nil { verifiedAt = nil }
        await adopt(picked)
        return picked
    }

    /// When the address in use isn't a local one, probes the better classes without making the caller wait; an
    /// answer replaces the address for the next requests. Never swaps to a worse class.
    func upgradeInBackground() {
        guard !upgrading, picking == nil, let current else { return }
        let rank = Self.rank(of: current, in: endpoints)
        let better = endpoints.filter { Self.rank($0.kind) < rank }
        guard !better.isEmpty else { return }
        upgrading = true
        let (serverID, timeout, makeClient) = (serverID, probeTimeout, makeClient)
        Task {
            let picked = await Self.pick(better, serverID: serverID, timeout: timeout, makeClient: makeClient)
            await finishUpgrade(picked)
        }
    }

    private func finishUpgrade(_ picked: URL?) async {
        upgrading = false
        guard let picked, let now = current,
              Self.rank(of: picked, in: endpoints) < Self.rank(of: now, in: endpoints) else { return }
        await adopt(picked)
    }

    /// The class of `url` among the server's addresses; nil for one that isn't listed.
    nonisolated func kind(of url: URL) -> PlexEndpoint.Kind? { endpoints.first { $0.uri == url }?.kind }

    /// `picked` has just proven who it is.
    private func adopt(_ picked: URL?) async {
        guard let picked else { return }
        verifiedAt = .now
        guard picked != current else { return }
        current = picked
        await onChange(picked)
    }

    private static func rank(_ kind: PlexEndpoint.Kind) -> Int {
        switch kind { case .local: 0; case .remote: 1; case .relay: 2 }
    }

    /// An address that isn't listed counts as the worst.
    private static func rank(of url: URL, in endpoints: [PlexEndpoint]) -> Int {
        endpoints.first { $0.uri == url }.map { rank($0.kind) } ?? 3
    }

    /// How long https addresses race alone before plain http ones join (a class without https starts at once), so a
    /// fast http address on the home network doesn't win over https when both would answer.
    static let httpsHeadStart: Duration = .milliseconds(300)

    /// Whether `url` answers a tokenless `/identity` as this server within `timeout`. Another server at the same
    /// address (a home network's 192.168.1.20 is someone else's elsewhere) doesn't count.
    private static func answersAsServer(_ url: URL, serverID: String, timeout: Duration,
                                        makeClient: @Sendable (URL) -> PlexServerClient) async -> Bool {
        let client = makeClient(url)
        let identity = try? await LibraryIndex.withTimeout(timeout, service: "plex") { try await client.identity() }
        return identity?.machineIdentifier == serverID
    }

    /// `endpoints` are in preference order (class by class, https first); within a class https addresses start
    /// probing first and http ones follow after `httpsHeadStart`.
    private static func pick(_ endpoints: [PlexEndpoint], serverID: String, timeout: Duration,
                             makeClient: @escaping @Sendable (URL) -> PlexServerClient) async -> URL? {
        for kind in [PlexEndpoint.Kind.local, .remote, .relay] {
            let group = endpoints.filter { $0.kind == kind }
            if group.isEmpty { continue }
            let hasHTTPS = group.contains { $0.uri.scheme == "https" }
            let winner = await withTaskGroup(of: URL?.self) { tasks -> URL? in
                for endpoint in group {
                    let delay: Duration = hasHTTPS && endpoint.uri.scheme != "https" ? httpsHeadStart : .zero
                    tasks.addTask {
                        if delay > .zero { try? await Task.sleep(for: delay) }
                        if Task.isCancelled { return nil }
                        return await answersAsServer(endpoint.uri, serverID: serverID, timeout: timeout, makeClient: makeClient)
                            ? endpoint.uri : nil
                    }
                }
                while let result = await tasks.next() {
                    if let result { tasks.cancelAll(); return result }
                }
                return nil
            }
            if let winner { return winner }
        }
        return nil
    }
}

/// One transcode session per item while it plays (from asking for its stream, or its start, until it stops), and
/// whether that playback was already scrobbled.
private actor PlexSessions {
    private var ids: [String: String] = [:]
    private var transcoding: Set<String> = []
    private var played: Set<String> = []

    /// The last position (seconds) the server accepted a timeline for, per playback.
    private var lastTimes: [String: Int] = [:]
    /// The position of the last timeline, for a playback whose scrobble was skipped.
    private var skipped: [String: Int] = [:]

    @discardableResult
    func start(_ item: String) -> String {
        played.remove(item)
        lastTimes[item] = nil
        skipped[item] = nil
        if let id = ids[item] { return id }
        let id = UUID().uuidString
        ids[item] = id
        return id
    }

    /// The session of an HLS playback of `item` (asked for its transcoded stream).
    func id(for item: String) -> String {
        transcoding.insert(item)
        if let id = ids[item] { return id }
        let id = UUID().uuidString
        ids[item] = id
        return id
    }

    func existing(_ item: String) -> String? { ids[item] }

    /// The session id while `item` plays as an HLS transcode; nil for a direct playback.
    func transcode(_ item: String) -> String? { transcoding.contains(item) ? ids[item] : nil }

    /// Ends the playback; returns its transcode session when it was an HLS one.
    @discardableResult
    func end(_ item: String) -> String? {
        let hls = transcode(item)
        ids[item] = nil
        transcoding.remove(item)
        lastTimes[item] = nil
        skipped[item] = nil
        return hls
    }

    /// True the first time in a playback.
    func markPlayed(_ item: String) -> Bool { played.insert(item).inserted }

    func skippedScrobble(_ item: String, at seconds: Int) { skipped[item] = seconds }
    func skippedScrobblePosition(_ item: String) -> Int? { skipped[item] }

    func reported(_ item: String, seconds: Int) { lastTimes[item] = seconds }
    func lastReported(_ item: String) -> Int? { lastTimes[item] }
}
