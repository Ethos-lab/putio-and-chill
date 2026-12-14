import AMDBCore
import Foundation

/// Which source an entry belongs to: put.io, one Jellyfin server, one Plex Media Server, one WebDAV server, or one
/// folder (a Files-app folder or the app's own Documents folder).
public enum SourceKey: Hashable, Sendable, Codable {
    case putio
    case jellyfin(serverID: String)
    case plex(serverID: String)
    /// `WebDAVServer.id`.
    case webdav(id: String)
    /// `FolderRecord.id`, or `FolderSource.documentsID`.
    case folder(id: String)
}

/// What one read of a source found (`MediaSource.libraryRead`).
public struct SourceLibrary: Sendable {
    public var items: [SourceItem]
    /// Everything the source has: a video not among `items` is gone from it.
    public var complete: Bool

    public init(items: [SourceItem], complete: Bool) { self.items = items; self.complete = complete }
}

/// One playable video a source has, with whatever it already knows about what it is.
public struct SourceItem: Sendable, Hashable {
    /// The file (with its stable id), its source and folder name; never matched yet.
    public var entry: LibraryEntry
    /// What the source itself identified (Jellyfin's TMDB ids); nil: matched by name like put.io's files.
    public var known: KnownMatch?
    /// Where the user is in it, as the source keeps it (a Jellyfin server's watch state); nil for put.io, whose
    /// position rides in the file's start-from.
    public var progress: SourceProgress?

    public init(entry: LibraryEntry, known: KnownMatch? = nil, progress: SourceProgress? = nil) {
        self.entry = entry; self.known = known; self.progress = progress
    }
}

/// A source's own watch state for one video: its resume position, whether it's played (watched), and when it was
/// last played on any of the source's clients.
public struct SourceProgress: Sendable, Hashable {
    /// 0: none (never started, watched, or reset).
    public let seconds: Int
    public let played: Bool
    /// The source's clock; nil when it was never played there (or the source doesn't say).
    public let lastPlayedAt: Date?

    public init(seconds: Int, played: Bool, lastPlayedAt: Date? = nil) {
        self.seconds = max(seconds, 0); self.played = played; self.lastPlayedAt = lastPlayedAt
    }
}

/// A TMDB match a source supplies: trusted as it is (confidence 1).
public struct KnownMatch: Sendable, Hashable {
    public let tmdbID: Int
    public let kind: MediaKind
    public let season: Int?
    public let episode: Int?

    public init(tmdbID: Int, kind: MediaKind, season: Int? = nil, episode: Int? = nil) {
        self.tmdbID = tmdbID; self.kind = kind; self.season = season; self.episode = episode
    }
}

/// Where to play an entry from.
public struct SourcePlayback: Sendable {
    public enum Kind: Sendable { case original, hls }
    /// What Apple's player and the built-in one open; never carries credentials itself.
    public let url: URL
    public let kind: Kind
    /// The file's size (for the OpenSubtitles hash of the original file).
    public let fileSize: Int64?
    /// A fresh URL when the one in hand expires.
    public let refresh: (@Sendable () async -> URL?)?
    /// HTTP headers the built-in player sends with every request for `url`: a signed-in WebDAV server's
    /// `Authorization`. Its sessions don't read the app's credential storage (where Apple's player finds the
    /// credential), and a password in the URL's user-info isn't usable: URLSession doesn't decode a percent-escaped
    /// one, so any password with `@ : / %`, a space or a non-ASCII letter would fail.
    ///
    /// Accepted limit: an audio-only file reaches AetherEngine's AVFoundation audio host, which forwards these headers
    /// everywhere, including on a redirect to another origin (the engine's same-origin rule covers its other paths).
    /// Only a malicious or compromised WebDAV server could use that, and it already has the password.
    public let builtInHeaders: [String: String]

    public init(url: URL, kind: Kind, fileSize: Int64? = nil, refresh: (@Sendable () async -> URL?)? = nil,
                builtInHeaders: [String: String] = [:]) {
        self.url = url; self.kind = kind; self.fileSize = fileSize; self.refresh = refresh; self.builtInHeaders = builtInHeaders
    }
}

public enum PlaybackPreference: Sendable { case original, hls }

/// What the player tells the source while a video plays.
public enum PlaybackReport: Sendable, Hashable {
    case started(seconds: Int)
    case progress(seconds: Int, paused: Bool)
    case stopped(seconds: Int)
    case played
}

/// A subtitle track the source has for an entry.
public struct SourceSubtitle: Sendable, Hashable {
    public let id: String
    public let language: String?
    public let title: String
    public let url: URL
    public let isForced: Bool
    /// For the deaf and hard of hearing.
    public let isSDH: Bool

    public init(id: String, language: String?, title: String, url: URL, isForced: Bool = false, isSDH: Bool = false) {
        self.id = id; self.language = language; self.title = title; self.url = url; self.isForced = isForced; self.isSDH = isSDH
    }
}

/// A place the library's videos come from (put.io, a Jellyfin, Plex or WebDAV server). `LibraryIndex` refreshes every source and
/// merges what they have; playback reports go back to the entry's own source.
public protocol MediaSource: Sendable {
    var key: SourceKey { get }
    var displayName: String { get }
    /// Every playable video, with whatever matching the source knows.
    func library() async throws -> [SourceItem]
    /// `library`, and whether that's all the source has: a walk that stopped at a limit, or passed over a folder it
    /// couldn't read, isn't (`LibraryIndex` then can't tell a video gone from one not read).
    func libraryRead() async throws -> SourceLibrary
    func playback(for entry: LibraryEntry, prefer: PlaybackPreference) async throws -> SourcePlayback
    /// The source's current watch state for the entry (read when it's about to play, to resume where any client left it).
    func position(for entry: LibraryEntry) async throws -> SourceProgress
    /// Never fails: playback must not stop because the source didn't take a report.
    func report(_ event: PlaybackReport, for entry: LibraryEntry) async
    /// Marks the entry played or unplayed on the source, by hand ("Mark as Watched" / "Mark as Unwatched"): Plex's
    /// scrobble or unscrobble, Jellyfin's played items. Best effort, never fails; nothing for a source that keeps no
    /// watch state (put.io's start-from is cleared by `LibraryIndex.sendWatched`; WebDAV and folders keep none).
    func setPlayed(_ played: Bool, for entry: LibraryEntry) async
    func subtitles(for entry: LibraryEntry) async throws -> [SourceSubtitle]
    /// Where the server says the credits start, in seconds (Plex's credits marker, Jellyfin's Outro segment). nil when
    /// it has none, the source has none, or it can't be asked.
    func creditsStart(for entry: LibraryEntry) async -> Double?
    /// Whether `creditsStart(for:)` can ever answer (Plex, Jellyfin): only then does the player ask, and hold the
    /// Next Episode offer (5 s at most) for the answer.
    var canHaveCreditsMarker: Bool { get }
    /// Where the server says the intro is, in seconds (Plex's intro marker, Jellyfin's Intro segment). nil when it has
    /// none, the source has none, or it can't be asked.
    func introRange(for entry: LibraryEntry) async -> ClosedRange<Double>?
    /// A subtitle's bytes when the source reads them itself (a WebDAV server signs in, a folder's file is read from
    /// disk); nil: fetch `subtitle.url` as it is (a Jellyfin or Plex server's tokened URL).
    func subtitleData(_ subtitle: SourceSubtitle) async throws -> Data?
    /// Access to the source's files that must be held while one of them plays (a Files-app folder's security
    /// scope). The player takes it before it opens the playback URL and keeps it until the player closes; letting go
    /// of the returned value (or `end()`) gives it back. nil for sources that need none (every server). Async: finding
    /// the folder may wait on the system (a bookmark to a server in Files).
    func beginAccess() async -> SourceAccess?
    /// Whether the source can transcode a video Apple's player can't play (`PlaybackPreference.hls`): Jellyfin and
    /// Plex can; plain files (WebDAV, folders) can't, so the built-in player is their only other way.
    var canTranscode: Bool { get }
    /// Whether the source's files need a sign-in that Apple's player can't be given: on iOS and tvOS it opens URLs in
    /// the system's media process, which doesn't read the app's credential storage (it gets a 401). Such files go to
    /// the built-in player (which sends the `Authorization` header itself) when there is one.
    var applePlayerNeedsCredentials: Bool { get }
}

extension MediaSource {
    /// A source read whole or not at all (a server's API answers with everything, or fails).
    public func libraryRead() async throws -> SourceLibrary { SourceLibrary(items: try await library(), complete: true) }
    public func setPlayed(_ played: Bool, for entry: LibraryEntry) async {}
    public func creditsStart(for entry: LibraryEntry) async -> Double? { nil }
    public var canHaveCreditsMarker: Bool { false }
    public func introRange(for entry: LibraryEntry) async -> ClosedRange<Double>? { nil }
    public func subtitleData(_ subtitle: SourceSubtitle) async throws -> Data? { nil }
    public func beginAccess() async -> SourceAccess? { nil }
    public var canTranscode: Bool { true }
    public var applePlayerNeedsCredentials: Bool { false }
}

/// Held access to a source's files (see `MediaSource.beginAccess`): ends once, on `end()` or when released.
public final class SourceAccess: @unchecked Sendable {
    private let lock = NSLock()
    private var stop: (@Sendable () -> Void)?

    public init(stop: @escaping @Sendable () -> Void) { self.stop = stop }

    /// Gives the access back (once; later calls do nothing).
    public func end() {
        let stop = lock.withLock { () -> (@Sendable () -> Void)? in
            defer { self.stop = nil }
            return self.stop
        }
        stop?()
    }

    deinit { end() }
}

extension LibraryEntry {
    /// The source this entry comes from; nil for a source-less entry with a non-put.io id (another source's title
    /// seen only in another device's play log): it belongs to no connected source, so nothing is sent to put.io for it.
    public var sourceKey: SourceKey? {
        switch source {
        case nil: isPutio ? .putio : nil
        case let .jellyfin(ref)?: .jellyfin(serverID: ref.serverID)
        case let .plex(ref)?: .plex(serverID: ref.serverID)
        case let .webdav(ref)?: .webdav(id: ref.sourceID)
        case let .folder(ref)?: .folder(id: ref.sourceID)
        }
    }
}

extension SourceID {
    /// Whether an id is a put.io file's (put.io's are never negative; every other source's are).
    public static func isPutio(_ id: Int64) -> Bool { id >= 0 }
}
