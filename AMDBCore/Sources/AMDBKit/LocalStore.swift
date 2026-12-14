import AMDBCore
import Foundation

public struct PendingTransfer: Codable, Sendable, Hashable, Identifiable {
    public let transferID: Int64
    public let tmdbID: Int
    public let kind: MediaKind
    public let title: String
    public let posterPath: String?
    public let backdropPath: String?
    public let season: Int?
    public let episode: Int?
    public let createdAt: Date
    /// The magnet or torrent link sent, so a download that turns out fake can be remembered (older saves lack it).
    public let link: String?

    public var id: Int64 { transferID }

    public init(transferID: Int64, tmdbID: Int, kind: MediaKind, title: String, posterPath: String?,
                backdropPath: String?, season: Int?, episode: Int?, createdAt: Date, link: String? = nil) {
        self.transferID = transferID; self.tmdbID = tmdbID; self.kind = kind; self.title = title
        self.posterPath = posterPath; self.backdropPath = backdropPath; self.season = season
        self.episode = episode; self.createdAt = createdAt; self.link = link
    }
}

public struct PlayedTitle: Codable, Sendable, Hashable {
    public let tmdbID: Int
    public let kind: MediaKind
    public let title: String
    public init(tmdbID: Int, kind: MediaKind, title: String) { self.tmdbID = tmdbID; self.kind = kind; self.title = title }
}

/// A title saved to My List (enough to draw a poster without another TMDB call).
public struct SavedTitle: Codable, Sendable, Hashable, Identifiable {
    public let tmdbID: Int
    public let kind: MediaKind
    public let title: String
    public let posterPath: String?
    public let backdropPath: String?
    public let year: Int?

    public init(_ item: CatalogItem) {
        tmdbID = item.tmdbID; kind = item.mediaType; title = item.title
        posterPath = item.posterPath; backdropPath = item.backdropPath; year = item.year
    }

    public var id: String { "\(kind.rawValue)-\(tmdbID)" }
    public var catalogItem: CatalogItem {
        CatalogItem(tmdbID: tmdbID, mediaType: kind, title: title, posterPath: posterPath, backdropPath: backdropPath, year: year)
    }
}

/// A movie played to the end in AMDB (auto-clean only ever considers these).
public struct FinishedFile: Codable, Sendable, Hashable {
    public let fileID: Int64
    public let at: Date
    public init(fileID: Int64, at: Date) { self.fileID = fileID; self.at = at }
}

public enum DownloadState: Codable, Sendable, Hashable {
    case queued
    case downloading(progress: Double)
    /// Path relative to the app's home directory (the container path changes between launches).
    case done(relativePath: String)
    /// Why it stopped, in the words people see (never a raw system error).
    case failed(DownloadProblem)
    /// put.io is making an MP4 of it first (the Mac).
    case converting
    /// The connection went while it downloaded.
    case waitingForConnection
    /// It was finished, but its files were deleted outside the app (iPhone Storage, the system freeing space).
    case removed
    /// Its turn came (`DownloadQueue`): put.io is being asked how to download it, before any data comes.
    case preparing
    /// Paused by the user; keeps what it downloaded (and how far it got).
    case paused(progress: Double)

    private enum CodingKeys: String, CodingKey {
        case queued, downloading, done, failed, converting, waitingForConnection, removed, preparing, paused
    }
    private enum ValueKeys: String, CodingKey { case progress, relativePath, problem }

    /// Same shape as Swift's own enum coding (what earlier builds saved). Their failures carried a raw message, read
    /// now as "couldn't download".
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        guard let key = c.allKeys.first else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "no download state"))
        }
        switch key {
        case .queued: self = .queued
        case .downloading:
            self = .downloading(progress: try c.nestedContainer(keyedBy: ValueKeys.self, forKey: key).decode(Double.self, forKey: .progress))
        case .done:
            self = .done(relativePath: try c.nestedContainer(keyedBy: ValueKeys.self, forKey: key).decode(String.self, forKey: .relativePath))
        case .failed:
            let values = try c.nestedContainer(keyedBy: ValueKeys.self, forKey: key)
            self = .failed((try? values.decodeIfPresent(DownloadProblem.self, forKey: .problem)) ?? .other)
        case .converting: self = .converting
        case .waitingForConnection: self = .waitingForConnection
        case .removed: self = .removed
        case .preparing: self = .preparing
        case .paused:
            self = .paused(progress: (try? c.nestedContainer(keyedBy: ValueKeys.self, forKey: key).decode(Double.self, forKey: .progress)) ?? 0)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .queued: _ = c.nestedContainer(keyedBy: ValueKeys.self, forKey: .queued)
        case let .downloading(progress):
            var values = c.nestedContainer(keyedBy: ValueKeys.self, forKey: .downloading)
            try values.encode(progress, forKey: .progress)
        case let .done(path):
            var values = c.nestedContainer(keyedBy: ValueKeys.self, forKey: .done)
            try values.encode(path, forKey: .relativePath)
        case let .failed(problem):
            var values = c.nestedContainer(keyedBy: ValueKeys.self, forKey: .failed)
            try values.encode(problem, forKey: .problem)
        case .converting: _ = c.nestedContainer(keyedBy: ValueKeys.self, forKey: .converting)
        case .waitingForConnection: _ = c.nestedContainer(keyedBy: ValueKeys.self, forKey: .waitingForConnection)
        case .removed: _ = c.nestedContainer(keyedBy: ValueKeys.self, forKey: .removed)
        case .preparing: _ = c.nestedContainer(keyedBy: ValueKeys.self, forKey: .preparing)
        case let .paused(progress):
            var values = c.nestedContainer(keyedBy: ValueKeys.self, forKey: .paused)
            try values.encode(progress, forKey: .progress)
        }
    }

    /// Where it is, as the screens say it (`DownloadPhase.label`).
    public var phase: DownloadPhase {
        switch self {
        case .queued: .waiting
        case let .downloading(progress): .downloading(progress: progress)
        case .done: .done
        case let .failed(problem): .failed(problem)
        case .converting: .converting
        case .waitingForConnection: .waitingForConnection
        case .removed: .removed
        case .preparing: .preparing
        case .paused: .paused
        }
    }

    /// On its way: waiting, preparing, converting, downloading or paused.
    public var isActive: Bool {
        switch self {
        case .queued, .preparing, .downloading, .converting, .waitingForConnection, .paused: true
        case .done, .failed, .removed: false
        }
    }

    /// The title is on the device or on its way: no other copy of it starts.
    public var holdsTitle: Bool {
        if case .done = self { return true }
        return isActive
    }
}

/// An offline copy of a put.io video on this device.
public struct DownloadRecord: Codable, Sendable, Hashable, Identifiable {
    public let fileID: Int64
    public let title: String
    public let posterPath: String?
    public let tmdbID: Int?
    public let kind: MediaKind?
    public let season: Int?
    public let episode: Int?
    public var state: DownloadState
    /// Where an unfinished stream download is being written (relative like `done`'s), so what it wrote can be deleted
    /// when it fails or is cancelled, even after the app was closed.
    public var partialPath: String?
    /// The subtitles this download should come with (`OfflineSubtitlePlan`), for Guest too (its device-language
    /// setting); nil: none are saved for it (a download from an earlier build).
    public var subtitles: OfflineSubtitleState?

    public init(fileID: Int64, title: String, posterPath: String?, tmdbID: Int?, kind: MediaKind?,
                season: Int?, episode: Int?, state: DownloadState, partialPath: String? = nil,
                subtitles: OfflineSubtitleState? = nil) {
        self.fileID = fileID; self.title = title; self.posterPath = posterPath; self.tmdbID = tmdbID
        self.kind = kind; self.season = season; self.episode = episode; self.state = state; self.partialPath = partialPath
        self.subtitles = subtitles
    }

    /// The title this is a copy of: one download per title.
    public var key: DownloadKey { DownloadKey.of(self) }

    public var id: Int64 { fileID }
}

public struct LocalState: Codable, Sendable, Equatable {
    public var matches: [Int64: LibraryMatch] = [:]
    public var unmatched: Set<Int64> = []
    /// When each file was found to have no match (older builds didn't record it: those are retried).
    public var unmatchedAt: [Int64: Date] = [:]
    public var pending: [PendingTransfer] = []
    public var recentSearches: [String] = []
    public var lastPlayed: PlayedTitle?
    public var folderIDs: [String: Int64] = [:]
    public var myList: [SavedTitle] = []
    public var finished: [FinishedFile] = []
    public var downloads: [DownloadRecord] = []
    /// The order downloads run in (`DownloadQueue`); nil in files saved before build 61.
    public var downloadQueue: DownloadQueue?
    /// OpenSubtitles pick per put.io file ID.
    public var subtitleChoices: [Int64: SubtitleChoice] = [:]
    /// The IMDb watchlist as last loaded (shown at once, and offline).
    public var imdbWatchlist: [SavedTitle] = []
    /// IMDb id → TMDB title, so each watchlist title is looked up once.
    public var imdbMatches: [String: SavedTitle] = [:]
    /// When new titles in `imdbMatches` were last looked up again for their artwork.
    public var imdbArtworkCheckedAt: Date?
    /// Shows whose new episodes send a notification.
    public var followedShows: [SavedTitle] = []
    /// Titles picked with Fix Match (by file, folder or name), applied before automatic matching.
    public var matchOverrides = MatchOverrides()
    /// Releases that downloaded as a fake (a program, or no video), by lowercased info-hash or link: never offered again.
    public var badReleases: Set<String> = []
    /// Jellyfin servers the user connected (their tokens are in the keychain).
    public var jellyfinServers: [JellyfinServer] = []
    /// The signed-in Plex account (its token is in the keychain).
    public var plexAccount: PlexAccount?
    /// The Plex servers the account reaches (their tokens are in the keychain).
    public var plexServers: [PlexServerRecord] = []
    /// WebDAV servers the user added (passwords are in the keychain).
    public var webdavServers: [WebDAVServer] = []
    /// Files-app folders the user added (their bookmarks).
    public var folders: [FolderRecord] = []
    /// Per show (TMDB id): how many seconds before the end the credits started, last few watches (this device only).
    public var creditsSamples: [Int: [Double]] = [:]
    /// The ratings of the profile the app holds (`AppModel.ratings`), of which put.io account; its file has them too.
    public var heldRatings: HeldRatings?
    /// The ratings made without put.io (media servers only): this device's own. They go to an account only as part
    /// of the first main profile made from this device's data (then none are left here).
    public var signedOutRatings: [String: TitleRating] = [:]
    /// Per profile id ("" signed in before any profile, "signed-out" signed out), the titles (`TitleMarks.key`) this
    /// device already asked to rate, and when: never asked again here. This device's only, never in a profile file.
    public var ratingAsks: [String: [String: Date]] = [:]
    public init() {}

    enum CodingKeys: String, CodingKey {
        case matches, unmatched, unmatchedAt, pending, recentSearches, lastPlayed, folderIDs, myList, finished, downloads, subtitleChoices
        case downloadQueue
        case imdbWatchlist, imdbMatches, imdbArtworkCheckedAt, followedShows, matchOverrides, badReleases, jellyfinServers
        case plexAccount, plexServers, webdavServers, folders, creditsSamples, heldRatings, signedOutRatings, ratingAsks
    }

    /// Every field is optional on disk, so files written by older versions keep loading.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        matches = try c.decodeIfPresent([Int64: LibraryMatch].self, forKey: .matches) ?? [:]
        unmatched = try c.decodeIfPresent(Set<Int64>.self, forKey: .unmatched) ?? []
        unmatchedAt = try c.decodeIfPresent([Int64: Date].self, forKey: .unmatchedAt) ?? [:]
        pending = try c.decodeIfPresent([PendingTransfer].self, forKey: .pending) ?? []
        recentSearches = try c.decodeIfPresent([String].self, forKey: .recentSearches) ?? []
        lastPlayed = try c.decodeIfPresent(PlayedTitle.self, forKey: .lastPlayed)
        folderIDs = try c.decodeIfPresent([String: Int64].self, forKey: .folderIDs) ?? [:]
        myList = try c.decodeIfPresent([SavedTitle].self, forKey: .myList) ?? []
        finished = try c.decodeIfPresent([FinishedFile].self, forKey: .finished) ?? []
        downloads = try c.decodeIfPresent([DownloadRecord].self, forKey: .downloads) ?? []
        downloadQueue = (try? c.decodeIfPresent(DownloadQueue.self, forKey: .downloadQueue)) ?? nil
        subtitleChoices = try c.decodeIfPresent([Int64: SubtitleChoice].self, forKey: .subtitleChoices) ?? [:]
        imdbWatchlist = try c.decodeIfPresent([SavedTitle].self, forKey: .imdbWatchlist) ?? []
        imdbMatches = try c.decodeIfPresent([String: SavedTitle].self, forKey: .imdbMatches) ?? [:]
        imdbArtworkCheckedAt = try c.decodeIfPresent(Date.self, forKey: .imdbArtworkCheckedAt)
        followedShows = try c.decodeIfPresent([SavedTitle].self, forKey: .followedShows) ?? []
        matchOverrides = try c.decodeIfPresent(MatchOverrides.self, forKey: .matchOverrides) ?? MatchOverrides()
        badReleases = try c.decodeIfPresent(Set<String>.self, forKey: .badReleases) ?? []
        jellyfinServers = try c.decodeIfPresent([JellyfinServer].self, forKey: .jellyfinServers) ?? []
        creditsSamples = (try? c.decodeIfPresent([Int: [Double]].self, forKey: .creditsSamples)) ?? [:]
        heldRatings = try? c.decodeIfPresent(HeldRatings.self, forKey: .heldRatings)
        signedOutRatings = (try? c.decodeIfPresent([String: TitleRating].self, forKey: .signedOutRatings)) ?? [:]
        ratingAsks = (try? c.decodeIfPresent([String: [String: Date]].self, forKey: .ratingAsks)) ?? [:]
        // Newer fields: one that doesn't read is dropped rather than losing the whole file.
        plexAccount = (try? c.decodeIfPresent(PlexAccount.self, forKey: .plexAccount)) ?? nil
        // Per record: one that doesn't read is dropped, the others stay.
        plexServers = ((try? c.decodeIfPresent([LenientRecord<PlexServerRecord>].self, forKey: .plexServers)) ?? nil ?? [])
            .compactMap(\.value)
        webdavServers = ((try? c.decodeIfPresent([LenientRecord<WebDAVServer>].self, forKey: .webdavServers)) ?? nil ?? [])
            .compactMap(\.value)
        folders = ((try? c.decodeIfPresent([LenientRecord<FolderRecord>].self, forKey: .folders)) ?? nil ?? [])
            .compactMap(\.value)
    }
}

private struct LenientRecord<Value: Decodable>: Decodable {
    let value: Value?
    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
}

public actor LocalStore {
    private let fileURL: URL?
    private var state: LocalState
    /// Apple TV keeps files in Caches, which tvOS may clear when storage runs low; My List (which exists nowhere
    /// else) is also kept here and restored if the file is gone.
    private nonisolated(unsafe) let backup: UserDefaults?
    static let myListBackupKey = "amdb.myList.backup"

    /// - Parameter backupSuite: a UserDefaults suite that also keeps My List (used on Apple TV).
    public init(fileURL: URL?, backupSuite: String? = nil) {
        self.fileURL = fileURL
        let backup = backupSuite.flatMap(UserDefaults.init(suiteName:))
        self.backup = backup
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(LocalState.self, from: data) {
            state = decoded
        } else {
            state = LocalState()
            if let data = backup?.data(forKey: Self.myListBackupKey),
               let saved = try? JSONDecoder().decode([SavedTitle].self, from: data) {
                state.myList = saved
            }
        }
        initialJellyfinServers = state.jellyfinServers
        initialPlexAccount = state.plexAccount
        initialPlexServers = state.plexServers
        initialWebDAVServers = state.webdavServers
        initialFolders = state.folders
        initialCreditsSamples = state.creditsSamples
        initialHeldRatings = state.heldRatings
        initialSignedOutRatings = state.signedOutRatings
        initialRatingAsks = state.ratingAsks
    }

    public static func defaultURL() -> URL {
        StorageLocation.directory.appending(path: "state.json")
    }

    public var snapshot: LocalState { state }

    /// The connected Jellyfin servers as read at launch, so the app knows its sources before anything async runs.
    public nonisolated let initialJellyfinServers: [JellyfinServer]
    /// The Plex account and its servers as read at launch.
    public nonisolated let initialPlexAccount: PlexAccount?
    public nonisolated let initialPlexServers: [PlexServerRecord]
    /// The WebDAV servers as read at launch.
    public nonisolated let initialWebDAVServers: [WebDAVServer]
    /// The Files-app folders as read at launch.
    public nonisolated let initialFolders: [FolderRecord]
    /// The learned credits lengths as read at launch.
    public nonisolated let initialCreditsSamples: [Int: [Double]]
    /// The held profile's ratings and the titles already asked about, as read at launch.
    public nonisolated let initialHeldRatings: HeldRatings?
    public nonisolated let initialSignedOutRatings: [String: TitleRating]
    public nonisolated let initialRatingAsks: [String: [String: Date]]

    public func update(_ body: @Sendable (inout LocalState) -> Void) {
        body(&state)
        persist()
    }

    /// Watched to the end (by playback or "Mark as Watched"): on the finished list, so auto-clean may delete them.
    /// Ones already there keep their date.
    public func noteFinished(_ ids: Set<Int64>, at: Date) {
        let new = ids.filter { id in !state.finished.contains { $0.fileID == id } }
        guard !new.isEmpty else { return }
        state.finished += new.sorted().map { FinishedFile(fileID: $0, at: at) }
        persist()
    }

    /// Being watched again, or marked unwatched: off the finished list, so auto-clean doesn't delete them from under
    /// the user.
    public func dropFinished(_ ids: Set<Int64>) {
        guard state.finished.contains(where: { ids.contains($0.fileID) }) else { return }
        state.finished.removeAll { ids.contains($0.fileID) }
        persist()
    }

    public func addRecentSearch(_ raw: String) {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        state.recentSearches.removeAll { $0.caseInsensitiveCompare(query) == .orderedSame }
        state.recentSearches.insert(query, at: 0)
        state.recentSearches = Array(state.recentSearches.prefix(10))
        persist()
    }

    private func persist() {
        guard let fileURL else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(state) { try? data.write(to: fileURL, options: .atomic) }
        if let backup, let list = try? JSONEncoder().encode(state.myList) { backup.set(list, forKey: Self.myListBackupKey) }
    }
}
