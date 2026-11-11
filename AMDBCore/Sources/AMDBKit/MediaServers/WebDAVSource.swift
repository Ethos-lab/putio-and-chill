import AMDBCore
import Foundation
import os

/// A WebDAV server the user added: where it is and who signs in (the password lives in the keychain, device only,
/// account `webdav.<id>`).
public struct WebDAVServer: Codable, Hashable, Sendable, Identifiable {
    /// Made when it's added (a UUID); its items' ids are made from it.
    public let id: String
    public var name: String
    public var address: URL
    /// nil: no sign-in.
    public var username: String?
    /// false: the user saved this username with an empty password (some servers want only a name), so nothing is in
    /// the keychain and that isn't "signed out". Only meaningful with a username.
    public var hasPassword: Bool

    public init(id: String = UUID().uuidString, name: String, address: URL, username: String? = nil, hasPassword: Bool = true) {
        self.id = id; self.name = name; self.address = address
        self.username = username.flatMap { $0.isEmpty ? nil : $0 }
        self.hasPassword = hasPassword
    }

    private enum CodingKeys: String, CodingKey { case id, name, address, username, hasPassword }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try values.decode(String.self, forKey: .id), name: try values.decode(String.self, forKey: .name),
                  address: try values.decode(URL.self, forKey: .address),
                  username: try values.decodeIfPresent(String.self, forKey: .username),
                  hasPassword: try values.decodeIfPresent(Bool.self, forKey: .hasPassword) ?? true)
    }

    /// A new server from what the user typed: the address normalized, the name defaulting to the host, an empty
    /// username meaning none.
    public static func make(address typed: String, name: String, username: String?) throws -> WebDAVServer {
        let address = try normalize(typed)
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = username?.trimmingCharacters(in: .whitespacesAndNewlines)
        return WebDAVServer(name: trimmed.isEmpty ? address.host() ?? "WebDAV" : trimmed, address: address,
                            username: user?.isEmpty == false ? user : nil)
    }

    /// The server's URL from what the user typed (`ServerAddress.normalize`: plain `http://` only on the home
    /// network). A username or password typed into the address is dropped (they're kept apart, the password in the
    /// keychain).
    public static func normalize(_ input: String) throws -> URL {
        let url: URL
        do {
            url = try ServerAddress.normalize(input)
        } catch .invalid {
            throw WebDAVAddressError.invalid
        } catch .insecureRemote {
            throw WebDAVAddressError.insecureRemote
        }
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw WebDAVAddressError.invalid }
        parts.user = nil
        parts.password = nil
        guard let clean = parts.url else { throw WebDAVAddressError.invalid }
        return clean
    }
}

/// Why a typed WebDAV address can't be used.
public enum WebDAVAddressError: Error, LocalizedError, Equatable {
    case invalid
    case insecureRemote

    public var errorDescription: String? {
        switch self {
        case .invalid: "Enter the server's address, like 192.168.1.20:5005 or https://dav.example.com."
        case .insecureRemote: "Use https:// for servers outside your home network."
        }
    }
}

/// A signed-in server's credential for Apple's player: kept in the app's credential storage for the session, for the
/// server's protection space (host, port, scheme, the realm its challenge names, HTTP Basic: the only sign-in the app
/// supports), so AVFoundation answers the server's challenge itself. An empty realm (`Basic realm=""`, as rclone
/// sends) and no realm match alike.
public struct WebDAVSessionCredential: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
    public let host: String
    public let port: Int
    /// "http" or "https".
    public let scheme: String
    public let realm: String?
    public let username: String
    public let password: String

    public var description: String {
        "WebDAVSessionCredential(\(scheme)://\(host):\(port), realm: \(realm ?? "nil"), Basic, username: \(username), password: •••)"
    }
    public var debugDescription: String { description }

    public init(host: String, port: Int, scheme: String, realm: String?, username: String, password: String) {
        self.host = host; self.port = port; self.scheme = scheme; self.realm = realm
        self.username = username; self.password = password
    }

    var protectionSpace: URLProtectionSpace {
        URLProtectionSpace(host: host, port: port, protocol: scheme, realm: realm, authenticationMethod: NSURLAuthenticationMethodHTTPBasic)
    }

    /// Saves it in the shared credential storage, for this app session only (`.forSession`: never on disk).
    public static func storeShared(_ credential: WebDAVSessionCredential) {
        URLCredentialStorage.shared.set(URLCredential(user: credential.username, password: credential.password, persistence: .forSession),
                                        for: credential.protectionSpace)
    }

    /// Takes every credential for `address`'s host, port and scheme out of the shared storage (the server was removed
    /// or signed in as someone else). It clears all of them for that host, port and scheme, whatever realm: the ones
    /// still needed are stored again on the next play.
    public static func removeShared(for address: URL) {
        guard let host = address.host() else { return }
        let scheme = address.scheme?.lowercased() ?? "https"
        let port = address.port ?? (scheme == "https" ? 443 : 80)
        let storage = URLCredentialStorage.shared
        for (space, credentials) in storage.allCredentials
        where space.host.lowercased() == host.lowercased() && space.port == port && space.protocol?.lowercased() == scheme {
            for credential in credentials.values { storage.remove(credential, for: space) }
        }
    }
}

/// One WebDAV server as a library source. Files carry no metadata: they're matched by file and folder name. The
/// server keeps no watch state (positions are this device's and the iCloud watch log's) and has no transcode.
public struct WebDAVSource: MediaSource {
    public struct Limits: Sendable {
        /// Folders below the top that are read (the top is 0).
        public var maxDepth: Int
        /// Videos kept; the walk stops there.
        public var maxFiles: Int
        /// Folders listed at once.
        public var parallelism: Int
        /// Folders listed in all (the top among them); the walk stops there.
        public var maxFolders: Int
        /// How long the whole walk may take; it stops there.
        public var timeBudget: Duration

        public init(maxDepth: Int = FolderRules.maxDepth, maxFiles: Int = FolderRules.maxFiles, parallelism: Int = 4,
                    maxFolders: Int = FolderRules.maxFolders, timeBudget: Duration = .seconds(120)) {
            self.maxDepth = maxDepth; self.maxFiles = maxFiles; self.parallelism = max(parallelism, 1)
            self.maxFolders = max(maxFolders, 1); self.timeBudget = timeBudget
        }

        public static let standard = Limits()
    }

    public let server: WebDAVServer
    let client: WebDAVClient
    let limits: Limits
    /// How long the library read waits for the top folder: a server that's off or unreachable fails within it.
    let reachTimeout: Duration
    let storeCredential: @Sendable (WebDAVSessionCredential) -> Void
    private let challenges = ChallengeCache()

    public static let defaultReachTimeout: Duration = .seconds(15)
    static let log = Logger(subsystem: "app.amdb", category: "sources")
    /// How long playback waits to learn the server's realm before using the empty one.
    static let challengeTimeout: Duration = .seconds(4)

    public init(server: WebDAVServer, client: WebDAVClient, limits: Limits = .standard, reachTimeout: Duration = defaultReachTimeout,
                storeCredential: @escaping @Sendable (WebDAVSessionCredential) -> Void = WebDAVSessionCredential.storeShared) {
        self.server = server
        self.client = client
        self.limits = limits
        self.reachTimeout = reachTimeout
        self.storeCredential = storeCredential
    }

    public var key: SourceKey { .webdav(id: server.id) }
    public var displayName: String { server.name }

    /// The library id of a file on a server: made from the server's id, which is made when it's added on this device,
    /// so the same file has another id on another device (or after the server is added again).
    public static func itemID(sourceID: String, path: String) -> Int64 { SourceID.stable("dav:\(sourceID):\(path)") }

    // MARK: Library

    /// Every video on the server (see `walk`); a walk that stops at a limit keeps what it found, and says so in the
    /// log.
    public func library() async throws -> [SourceItem] { try await libraryRead().items }

    /// `library`, in full unless the walk stopped at a limit or passed over a folder.
    public func libraryRead() async throws -> SourceLibrary {
        let read = try await walk()
        if let limit = read.stoppedAt {
            Self.log.notice("WebDAV \(server.id, privacy: .public): read stopped at its \(limit.rawValue, privacy: .public) limit; \(read.items.count) videos kept")
        }
        return SourceLibrary(items: read.items, complete: read.complete)
    }

    /// Every video on the server, breadth first from the top: down to `maxDepth` folders deep, up to `maxFiles`
    /// videos, leaving out hidden files and folders, a Synology's `@eaDir` and `#recycle`, and put.io's skipped
    /// folders (Sample, Subs…) and samples. A folder is read once (by its exact path: "Movies/" and "movies/" on a
    /// server that tells case apart are two folders, both read). The top folder must be readable within
    /// `reachTimeout`; once it is, a folder below it that fails for any reason (refused, timed out, a sign-in it
    /// won't take, a listing that can't be read, a dropped connection) is passed over. The walk also stops, keeping
    /// what it found (`WebDAVWalk.stoppedAt`), after `maxFolders` listings or `timeBudget`. Each video carries the
    /// subtitle files next to it (`SidecarSubtitles`), taken from the same listing.
    func walk() async throws -> WebDAVWalk {
        let client = client
        let clock = ContinuousClock()
        let deadline = clock.now + limits.timeBudget
        let top = try await LibraryIndex.withTimeout(reachTimeout, service: "webdav") { try await client.list(path: "/") }
        var items: [SourceItem] = []
        var ids = Set<Int64>()
        var visited: Set<String> = ["/"]
        var queue: [(path: String, depth: Int)] = []
        var listings: [(depth: Int, entries: [WebDAVEntry])] = [(0, top)]
        var listed = 1
        var stoppedAt: WebDAVWalk.Limit?
        var passedOver = 0
        while true {
            for (depth, entries) in listings {
                let subtitles = entries.filter { !$0.isFolder && SidecarSubtitles.isSubtitle($0.name) }
                for entry in entries {
                    if entry.isFolder {
                        if depth < limits.maxDepth, !FolderRules.skipsFolder(entry.name),
                           visited.insert(entry.path).inserted { queue.append((entry.path, depth + 1)) }
                    } else if items.count < limits.maxFiles, let item = sourceItem(entry, subtitles: subtitles),
                              ids.insert(item.entry.id).inserted {
                        items.append(item)
                    }
                }
            }
            if items.count >= limits.maxFiles { stoppedAt = .files; break }
            guard !queue.isEmpty else { break }
            if listed >= limits.maxFolders { stoppedAt = .folders; break }
            let remaining = deadline - clock.now
            if remaining <= .zero { stoppedAt = .time; break }
            let batch = Array(queue.prefix(min(limits.parallelism, limits.maxFolders - listed)))
            queue.removeFirst(batch.count)
            listed += batch.count
            guard let next = try await Self.list(batch, client: client, within: remaining) else { stoppedAt = .time; break }
            listings = next.compactMap { listing in listing.entries.map { (depth: listing.depth, entries: $0) } }
            passedOver += next.count - listings.count
        }
        return WebDAVWalk(items: items, stoppedAt: stoppedAt, passedOver: passedOver)
    }

    /// Lists the folders at once; results in the batch's order. A folder that fails comes back as nil entries (only a
    /// cancellation goes through). nil when `within` passes first.
    private static func list(_ batch: [(path: String, depth: Int)], client: WebDAVClient,
                             within budget: Duration) async throws -> [(depth: Int, entries: [WebDAVEntry]?)]? {
        try await withThrowingTaskGroup(of: [(depth: Int, entries: [WebDAVEntry]?)]?.self) { group in
            group.addTask { try await list(batch, client: client) }
            group.addTask {
                try await Task.sleep(for: budget)
                return nil
            }
            defer { group.cancelAll() }
            return try await group.next() ?? nil
        }
    }

    private static func list(_ batch: [(path: String, depth: Int)], client: WebDAVClient) async throws -> [(depth: Int, entries: [WebDAVEntry]?)] {
        try await withThrowingTaskGroup(of: (Int, [WebDAVEntry]?).self) { group in
            for (index, folder) in batch.enumerated() {
                group.addTask {
                    do {
                        return (index, try await client.list(path: folder.path))
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        return (index, nil)
                    }
                }
            }
            var results = [[WebDAVEntry]?](repeating: nil, count: batch.count)
            for try await (index, entries) in group { results[index] = entries }
            return zip(batch, results).map { ($0.depth, $1) }
        }
    }

    /// A video file as a library item (nil for anything else), with its subtitle files among `subtitles` (the
    /// subtitle files in its folder).
    func sourceItem(_ entry: WebDAVEntry, subtitles: [WebDAVEntry] = []) -> SourceItem? {
        guard !FolderRules.skipsFile(entry.name), FolderRules.isVideo(entry.name) else { return nil }
        let file = PutioFile(id: Self.itemID(sourceID: server.id, path: entry.path), name: entry.name, contentType: entry.contentType,
                             size: entry.size, createdAt: entry.modified.map(JellyfinSource.dateString))
        guard !LibraryIndex.isSample(file) else { return nil }
        let sidecars = subtitles.filter { SidecarSubtitles.tags(of: $0.name, for: entry.name) != nil }.map(\.path)
        let ref = WebDAVRef(sourceID: server.id, path: entry.path, size: entry.size, subtitles: sidecars)
        return SourceItem(entry: LibraryEntry(file: file, match: nil, folderName: FolderRules.showFolderName(path: entry.path), source: .webdav(ref)))
    }

    // MARK: Playback

    private func ref(_ entry: LibraryEntry) throws -> WebDAVRef {
        guard case let .webdav(ref)? = entry.source, ref.sourceID == server.id else {
            throw AppError.decoding(service: "webdav", detail: "entry \(entry.id) is not from this server")
        }
        return ref
    }

    /// A file server has no transcode: what Apple's player can't play goes to the built-in player (`SourceRoute`).
    public var canTranscode: Bool { false }

    /// A signed-in server: Apple's player on iOS and tvOS gets a 401 (found on the iPhone simulator), see `MediaSource`.
    public var applePlayerNeedsCredentials: Bool { client.credentials != nil }

    /// The file itself, whatever's asked for (there's no transcode). For a signed-in server the credential is put
    /// in the app's credential storage first (Apple's player answers the challenge from there), and `builtInHeaders`
    /// carries the `Authorization` header (the built-in player sends it itself).
    public func playback(for entry: LibraryEntry, prefer _: PlaybackPreference) async throws -> SourcePlayback {
        let ref = try ref(entry)
        let url = client.fileURL(path: ref.path)
        let size = ref.size ?? entry.file.size
        guard let credentials = client.credentials else { return SourcePlayback(url: url, kind: .original, fileSize: size) }
        // Basic only (a Digest challenge isn't answered: the app doesn't sign in with Digest).
        let basic = await challenges(for: ref.path).filter { $0.scheme == "Basic" }
        for challenge in basic.isEmpty ? [WebDAVChallenge(scheme: "Basic", realm: nil)] : basic {
            storeCredential(sessionCredential(challenge, url: url, credentials: credentials))
        }
        return SourcePlayback(url: url, kind: .original, fileSize: size, builtInHeaders: client.authorizationHeaders)
    }

    /// The challenges the server sends (asked once per source); when it can't be asked, Basic with no realm (which
    /// also matches an empty one), asked again next time.
    private func challenges(for path: String) async -> [WebDAVChallenge] {
        if let known = await challenges.value { return known }
        let client = client
        let asked = try? await LibraryIndex.withTimeout(Self.challengeTimeout, service: "webdav") { try await client.challenges(path: path) }
        guard let asked, !asked.isEmpty else { return [WebDAVChallenge(scheme: "Basic", realm: nil)] }
        await challenges.set(asked)
        return asked
    }

    private func sessionCredential(_ challenge: WebDAVChallenge, url: URL, credentials: WebDAVCredentials) -> WebDAVSessionCredential {
        let scheme = url.scheme?.lowercased() ?? "https"
        return WebDAVSessionCredential(
            host: url.host() ?? "", port: url.port ?? (scheme == "https" ? 443 : 80), scheme: scheme, realm: challenge.realm,
            username: credentials.username, password: credentials.password)
    }

    /// The server keeps no watch state: nothing to merge (this device's and the iCloud watch log's positions stand).
    public func position(for entry: LibraryEntry) async throws -> SourceProgress {
        _ = try ref(entry)
        return SourceProgress(seconds: 0, played: false)
    }

    /// Nothing to tell a file server.
    public func report(_ event: PlaybackReport, for entry: LibraryEntry) async {}

    /// The subtitle files found next to the video when the server was read (`SidecarSubtitles`); the id is the
    /// file's path.
    public func subtitles(for entry: LibraryEntry) async throws -> [SourceSubtitle] {
        let ref = try ref(entry)
        let video = (ref.path as NSString).lastPathComponent
        return ref.subtitles.compactMap { path in
            let name = (path as NSString).lastPathComponent
            guard let tags = SidecarSubtitles.tags(of: name, for: video) else { return nil }
            return SourceSubtitle(id: path, language: tags.language, title: name, url: client.fileURL(path: path), isForced: tags.isForced, isSDH: tags.isSDH)
        }
    }

    /// A subtitle file read signed in (its id is its path on the server).
    public func subtitleData(_ subtitle: SourceSubtitle) async throws -> Data? {
        try await client.data(path: subtitle.id)
    }
}

/// The server's challenges once learned (per source instance).
private actor ChallengeCache {
    private(set) var value: [WebDAVChallenge]?
    func set(_ challenges: [WebDAVChallenge]) { value = challenges }
}

/// What a WebDAV walk found, and the limit it stopped at (nil: it went through everything it could read).
struct WebDAVWalk: Sendable {
    enum Limit: String, Sendable { case files, folders, time }
    let items: [SourceItem]
    let stoppedAt: Limit?
    /// Folders below the top that couldn't be listed (passed over).
    var passedOver = 0

    /// Every video the server has: no limit reached, no folder passed over.
    var complete: Bool { stoppedAt == nil && passedOver == 0 }
}
