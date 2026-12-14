import AMDBCore
import Foundation
import Observation

public struct LibraryEntry: Identifiable, Sendable, Hashable, Codable {
    public let file: PutioFile
    public var match: LibraryMatch?
    public let folderName: String?
    /// Where the item comes from when it isn't put.io; absent in files written before other sources existed.
    public let source: EntrySource?

    public init(file: PutioFile, match: LibraryMatch?, folderName: String?, source: EntrySource? = nil) {
        self.file = file; self.match = match; self.folderName = folderName; self.source = source
    }

    /// True for put.io files (the only kind older builds knew): no other source, and a put.io id. A source-less entry
    /// with a negative id is another source's item known only from the play log of another device; it is put.io's to
    /// no one (see `sourceKey`).
    public var isPutio: Bool { source == nil && SourceID.isPutio(file.id) }

    public var id: Int64 { file.id }
    public var startFrom: Int { file.startFrom ?? 0 }
    public var displayTitle: String { match?.title ?? (file.name as NSString).deletingPathExtension }

    /// The movie or show this file is (for its title page); nil when it isn't matched.
    public var titleItem: CatalogItem? {
        match.map { CatalogItem(tmdbID: $0.tmdbID, mediaType: $0.mediaType, title: $0.title, posterPath: $0.posterPath,
                                backdropPath: $0.backdropPath, year: $0.year) }
    }
}

/// The put.io library as last seen, kept on the device so launch shows it instantly.
public struct LibrarySnapshot: Codable, Sendable, Equatable {
    public var entries: [LibraryEntry]
    public var updatedAt: Date
    /// Resume positions saved by older builds (read once into `positions`, no longer written).
    public var progress: [Int64: Int]?
    /// Every folder seen in that fetch (for organizing without re-listing put.io).
    public var folders: [PutioFile]?
    /// Video lengths in seconds, learned while playing (put.io only keeps the position). Absent in older caches.
    public var durations: [Int64: Int]?
    /// When each file was last watched, saved by older builds (read once into `positions`, no longer written).
    public var watched: [Int64: Date]?
    /// `LibraryScope.signature` of the walk that found these entries (absent in older caches, which read all of put.io).
    public var scope: String?
    /// Resume positions with when they were true and where they came from (this device, put.io, the other devices).
    public var positions: [Int64: WatchProgress]?
    /// Cards removed from Continue Watching (`LibraryIndex.removeFromContinueWatching`). Absent in older caches.
    public var hiddenCards: [Int64: Int]?
    /// Files put.io said no longer exist (`LibraryIndex.goneFiles`), so the other devices' list can't bring a deleted
    /// file back as a resume card at the next launch. Absent in older caches.
    public var goneFiles: Set<Int64>?
    /// Another source's items it says are played (`LibraryIndex.sourcePlayed`). Absent in older caches.
    public var sourcePlayed: Set<Int64>?
    /// The active profile's marks per title (`LibraryIndex.titleMarks`). Absent in older caches.
    public var titleMarks: [String: TitleMark]?
    /// When files were first found missing (`LibraryIndex.missingSince`). Absent in older caches.
    public var missingSince: [Int64: Date]?
    /// Another source's files that left the library in a read that wasn't in full (`LibraryIndex.leftUnread`).
    public var leftUnread: [Int64: SourceKey]?

    public init(entries: [LibraryEntry], updatedAt: Date, progress: [Int64: Int]? = nil, folders: [PutioFile]? = nil,
                durations: [Int64: Int]? = nil, watched: [Int64: Date]? = nil, scope: String? = nil,
                positions: [Int64: WatchProgress]? = nil, hiddenCards: [Int64: Int]? = nil, goneFiles: Set<Int64>? = nil,
                sourcePlayed: Set<Int64>? = nil, titleMarks: [String: TitleMark]? = nil, missingSince: [Int64: Date]? = nil,
                leftUnread: [Int64: SourceKey]? = nil) {
        self.entries = entries; self.updatedAt = updatedAt; self.progress = progress; self.folders = folders
        self.durations = durations; self.watched = watched; self.scope = scope; self.positions = positions
        self.hiddenCards = hiddenCards; self.goneFiles = goneFiles; self.sourcePlayed = sourcePlayed
        self.titleMarks = titleMarks; self.missingSince = missingSince; self.leftUnread = leftUnread
    }

    /// Positions, including those an older build saved (as already sent to put.io: put.io's newer value may replace them).
    var allPositions: [Int64: WatchProgress] {
        var all = positions ?? [:]
        for (id, seconds) in progress ?? [:] where all[id] == nil {
            let watchedAt = watched?[id]
            all[id] = WatchProgress(seconds: seconds, at: watchedAt ?? updatedAt, source: .device, watchedAt: watchedAt)
        }
        return all
    }
}

/// On-disk library snapshot (nil URL = memory only, for tests and demo).
public actor LibraryCache {
    private let fileURL: URL?
    private var memory: LibrarySnapshot?

    public init(fileURL: URL?) { self.fileURL = fileURL }

    public static func defaultURL() -> URL {
        StorageLocation.directory.appending(path: "library.json")
    }

    public func load() -> LibrarySnapshot? {
        if let memory { return memory }
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return nil }
        memory = try? JSONDecoder().decode(LibrarySnapshot.self, from: data)
        return memory
    }

    /// Replaces the saved positions and removed cards (another profile's state is the app's now), keeping the rest.
    public func replaceWatchState(positions: [Int64: WatchProgress], hiddenCards: [Int64: Int],
                                  titleMarks: [String: TitleMark] = [:]) {
        guard var snapshot = load() else { return }
        snapshot.positions = positions
        snapshot.titleMarks = titleMarks.isEmpty ? nil : titleMarks
        snapshot.progress = nil
        snapshot.watched = nil
        snapshot.hiddenCards = hiddenCards.isEmpty ? nil : hiddenCards
        save(snapshot)
    }

    public func save(_ snapshot: LibrarySnapshot) {
        memory = snapshot
        guard let fileURL, let data = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }

    public func clear() {
        memory = nil
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }
}

/// What a refresh found compared with the library before it.
public struct LibraryChange: Sendable, Equatable {
    public let added: Int
    public let removed: Int
    /// The first update after what the library reads changed (`LibraryScope`): files that left are out of scope,
    /// not deleted, so this isn't news to announce.
    public let rescoped: Bool

    public init(added: Int, removed: Int, rescoped: Bool = false) {
        self.added = added; self.removed = removed; self.rescoped = rescoped
    }
    public var isEmpty: Bool { added == 0 && removed == 0 }
}

@Observable @MainActor
public final class LibraryIndex {
    public private(set) var entries: [LibraryEntry] = []
    public private(set) var isRefreshing = false
    public private(set) var lastError: AppError?
    /// When the library was last fetched from put.io (from the cache on launch).
    public private(set) var lastUpdated: Date?
    /// put.io folders as of the last walk.
    public private(set) var folderTree = FolderTree(folders: [])
    /// Called after each successful refresh with what changed.
    @ObservationIgnored public var onUpdated: ((LibraryChange) -> Void)?
    /// What the library reads in put.io (from Settings). A change makes the library due for an update.
    @ObservationIgnored public var scope = LibraryScope.standard {
        didSet { if oldValue.signature != scope.signature, lastUpdated != nil { needsRescan = true } }
    }
    /// The entries on screen came from a different scope (an older build, or a folder picked since): read put.io again
    /// even when the library isn't otherwise due.
    public private(set) var needsRescan = false
    /// The scope the entries on screen were read with.
    private var entriesScope: String?

    let store: LocalStore
    private let cache: LibraryCache
    private let maxFolders: Int
    private let parallelism: Int
    /// Where the library comes from (put.io, Jellyfin servers), in Settings order.
    public private(set) var sources: [any MediaSource] = []
    /// What went wrong reading each source at the last update (a failed source keeps its last entries).
    public private(set) var sourceErrors: [SourceKey: AppError] = [:]
    /// put.io, for the put.io-only work (positions, deletes, organizing); also one of `sources` when connected.
    private var putio: (any PutioService)?
    private var catalog: (any CatalogService)?
    /// Sources other than put.io read at least once this session: their first read says nothing about when a position
    /// was watched (put.io's first read is the first update ever, `lastUpdated`).
    private var sourcesRead: Set<SourceKey> = []
    private(set) var matcher: LibraryMatcher?
    /// Fix Match choices (a copy of what `LocalState` keeps), applied before automatic matching.
    public internal(set) var overrides = MatchOverrides()
    /// Files found on put.io that are still being matched to TMDB (not shown yet).
    public private(set) var pendingMatches = 0
    /// Four lookups at a time keeps well under TMDB's rate limit (each file can take two searches).
    private let matchParallelism = 4
    @ObservationIgnored private var currentRefresh: Task<Void, Never>?
    /// The `generation` the running update was started for: once the sources change, what it reads is thrown away.
    @ObservationIgnored private var currentRefreshGeneration = 0
    /// Another put.io account (or put.io again, after signing out) while other sources kept the library: put.io's
    /// first read for it says nothing about when a position was watched, as on the very first update.
    @ObservationIgnored private var putioUnread = false
    /// Counts the put.io accounts configured so far. Work started against one (an update, a position check) checks
    /// it before writing anything: after a sign-out, or another account signing in, what it read is not this account's.
    @ObservationIgnored private(set) var generation = 0
    /// Resume positions, newest wins (`WatchProgress.merged`); kept in the cache and never dropped by an update.
    var positions: [Int64: WatchProgress] = [:] { didSet { watchStateVersion &+= 1 } }
    /// Bumped by every change to `positions` or `hiddenCards`: the profile's 30-second check captures only after one.
    @ObservationIgnored public private(set) var watchStateVersion = 0
    /// When the player last saved a position here (it does every few seconds while playing).
    @ObservationIgnored public internal(set) var lastProgressAt: Date?
    /// Video lengths (seconds) seen by the player, so cards can show how much is left.
    var durations: [Int64: Int] = [:]
    /// Order in which files were watched this session (higher = more recent); a counter, so ties can't happen.
    private(set) var touchedOrder: [Int64: Int] = [:]
    private var touchCount = 0
    /// Played files the library didn't have (from Files, a transfer that just finished, another device): shown at once,
    /// and kept through an update that was already walking put.io when they were played. Each update starts this over.
    private var playedOutside: [Int64: LibraryEntry] = [:]
    /// Files put.io says no longer exist (asked for their position, or whether they're there: `confirmGone`): never
    /// brought back from another device's list.
    var goneFiles: Set<Int64> = []
    /// When `confirmGone` last had an answer from put.io about each file (this session): asked again a day later.
    @ObservationIgnored var goneCheckedAt: [Int64: Date] = [:]
    /// Another source's items it says are played, with no position (a Jellyfin server's "played"): shown as watched
    /// (a ✓) while nothing on this device says otherwise. Not a play here: no Up Next card comes of it alone.
    var sourcePlayed: Set<Int64> = []
    /// What TMDB said comes after each show's watched episode (`ContinueWatching`); kept for this session.
    var upNextFound: [EpisodeKey: UpNextFound] = [:]
    /// Files whose Continue Watching card was removed, with what the card showed then (`ContinueWatching.swift`).
    var hiddenCards: [Int64: Int] = [:] { didSet { watchStateVersion &+= 1 } }
    /// The active profile's marks per title (`TitleMarks`): the movies and episodes it has seen, whichever file it was
    /// (`isWatched`). Kept in the cache, and in the profile.
    var titleMarks: [String: TitleMark] = [:] { didSet { watchStateVersion &+= 1 } }
    /// When each file was first found missing from the library (`noteMissing`, or deleted here), until it's back. The
    /// library's, whichever profile is the app's; kept in the cache (this account's: signing out forgets it).
    var missingSince: [Int64: Date] = [:]
    /// Another source's files that left the library in a read of it that wasn't in full (a walk stopped at a limit):
    /// maybe gone, maybe not reached. The next read in full tells (`noteMissing`). Kept in the cache.
    var leftUnread: [Int64: SourceKey] = [:]
    /// put.io, for reading and sending positions (`LibraryIndex+Positions`).
    var putioService: (any PutioService)? { putio }
    /// The main profile: put.io's start-from and other servers' played state are read and positions are sent back.
    /// Another profile: only its own positions (put.io, Plex and Jellyfin keep one watch state per account).
    public private(set) var followsSharedWatchState = true
    /// The watch state is the built-in Guest's: kept in memory for the session only, never saved with the library
    /// (`persist` writes none), so Resume works until the app closes or another profile is applied.
    public private(set) var keepsWatchStateInMemory = false
    /// The saved positions belong to a profile the app reset away from: `loadCached` doesn't read them back until
    /// `saveWatchState` replaced them. `watchStateResets` catches a read that began before the reset.
    var ignoresCachedWatchState = false
    var watchStateResets = 0

    public init(store: LocalStore, cache: LibraryCache = LibraryCache(fileURL: nil), maxFolders: Int = 2000, parallelism: Int = 6) {
        self.store = store
        self.cache = cache
        self.maxFolders = maxFolders
        self.parallelism = max(parallelism, 1)
    }

    /// A source is connected; without one the library is empty and nothing reads put.io.
    public var isConnected: Bool { !sources.isEmpty }

    /// The connected source an entry plays from (nil: its source isn't connected).
    public func source(for entry: LibraryEntry) -> (any MediaSource)? {
        guard let key = entry.sourceKey else { return nil }
        return sources.first { $0.key == key }
    }

    /// put.io as the only source (or none).
    public func configure(putio: (any PutioService)?, catalog: (any CatalogService)?) {
        configure(sources: putio.map { [PutioSource(putio: $0, maxFolders: maxFolders, parallelism: parallelism)] } ?? [],
                  putio: putio, catalog: catalog)
    }

    /// Every source, in Settings order, and put.io (also among `sources` when connected) for its own features. A
    /// source that's no longer there takes its entries and what was kept about them along.
    /// - Parameter putioAccountChanged: put.io was signed in to, out of, or into another account (the app knows from
    ///   the token): what was kept about the old account's files goes, and the new one's first read is a first read.
    public func configure(sources: [any MediaSource], putio: (any PutioService)?, catalog: (any CatalogService)?,
                          putioAccountChanged: Bool = false) {
        let signedOut = !self.sources.isEmpty && sources.isEmpty
        let before = Set(self.sources.map(\.key))
        var dropped = before.subtracting(sources.map(\.key))
        // Straight from one put.io account to another: the old one's files go as if it had signed out.
        if putioAccountChanged, before.contains(.putio) { dropped.insert(.putio) }
        self.sources = sources
        self.putio = putio
        self.catalog = catalog
        generation += 1
        matcher = catalog.map { LibraryMatcher(catalog: $0) }
        if sources.isEmpty {
            clearAll(signedOut: signedOut)
        } else {
            if putioAccountChanged || dropped.contains(.putio) { putioUnread = true }
            for key in dropped {
                let ids = dropState(of: key)
                Task { await self.dropStored(ids, of: key) }
            }
        }
    }

    /// Removes a source (a Jellyfin server signed out or removed): its entries, positions, lengths, hidden cards,
    /// matches and subtitle choices go; every other source's stay.
    public func removeSource(_ key: SourceKey) async {
        guard sources.contains(where: { $0.key == key }) || entries.contains(where: { $0.sourceKey == key }) else { return }
        sources.removeAll { $0.key == key }
        if key == .putio { putio = nil }
        // An update reading the removed source must not write its entries back.
        generation += 1
        if sources.isEmpty {
            clearAll(signedOut: true)
            return
        }
        let ids = dropState(of: key)
        await dropStored(ids, of: key)
    }

    /// Signed out of everything: an update still reading the old accounts must not write their files back over the
    /// empty library.
    private func clearAll(signedOut: Bool) {
        currentRefresh?.cancel()
        currentRefresh = nil
        entries = []
        playedOutside = [:]
        positions = [:]
        titleMarks = [:]
        missingSince = [:]
        leftUnread = [:]
        goneCheckedAt = [:]
        upNextFound = [:]
        touchedOrder = [:]
        goneFiles = []
        sourcePlayed = []
        lastUpdated = nil
        entriesScope = nil
        needsRescan = false
        putioUnread = false
        sourceErrors = [:]
        sourcesRead = []
        // Signing out forgets the cached library so another account never sees it.
        if signedOut { Task { [cache] in await cache.clear() } }
    }

    /// Forgets what's kept on screen and in memory for a source's entries; returns their ids. For put.io that's every
    /// non-negative id (as signing out of put.io did before other sources existed).
    private func dropState(of key: SourceKey) -> Set<Int64> {
        let ids = Set(entries.filter { $0.sourceKey == key }.map(\.id))
            .union(playedOutside.values.filter { $0.sourceKey == key }.map(\.id))
        func belongs(_ id: Int64) -> Bool { key == .putio ? SourceID.isPutio(id) : ids.contains(id) }
        if key == .putio {
            folderTree = FolderTree(folders: [])
            goneFiles = []
            goneCheckedAt = [:]
            entriesScope = nil
            needsRescan = false
        }
        entries.removeAll { $0.sourceKey == key }
        playedOutside = playedOutside.filter { !belongs($0.key) }
        positions = positions.filter { !belongs($0.key) }
        durations = durations.filter { !belongs($0.key) }
        hiddenCards = hiddenCards.filter { !belongs($0.key) }
        missingSince = missingSince.filter { !belongs($0.key) }
        leftUnread = leftUnread.filter { $0.value != key }
        sourcePlayed = sourcePlayed.filter { !belongs($0) }
        touchedOrder = touchedOrder.filter { !belongs($0.key) }
        sourceErrors[key] = nil
        sourcesRead.remove(key)
        return ids
    }

    /// The saved part: matches, misses, subtitle choices and finished marks of another source's entries (put.io's stay,
    /// as signing out of put.io always kept them), then the cached library.
    private func dropStored(_ ids: Set<Int64>, of key: SourceKey) async {
        if key != .putio, !ids.isEmpty {
            await store.update { state in
                for id in ids {
                    state.matches[id] = nil
                    state.unmatched.remove(id)
                    state.unmatchedAt[id] = nil
                    state.subtitleChoices[id] = nil
                    state.matchOverrides.files[id] = nil
                }
                state.finished.removeAll { ids.contains($0.fileID) }
            }
            overrides = await store.snapshot.matchOverrides
        }
        await persist()
    }

    /// Shows the library saved last time, instantly, before any network request.
    public func loadCached() async {
        overrides = await store.snapshot.matchOverrides
        let resets = watchStateResets
        guard entries.isEmpty, isConnected, let snapshot = await cache.load() else { return }
        let readsWatchState = !ignoresCachedWatchState && resets == watchStateResets
        let connected = Set(sources.map(\.key))
        entries = Self.sorted(snapshot.entries.filter { $0.sourceKey.map(connected.contains) ?? false }.map { entry in
            var entry = entry
            if let fixed = EpisodeNumbering.repaired(entry.match, fileName: entry.file.name) { entry.match = fixed }
            return entry
        })
        lastUpdated = snapshot.updatedAt
        entriesScope = snapshot.scope
        needsRescan = snapshot.scope != scope.signature
        folderTree = FolderTree(folders: snapshot.folders ?? [])
        // Anything noted since launch is newer than the cache.
        if readsWatchState {
            for (id, saved) in snapshot.allPositions { positions[id] = WatchProgress.merged(saved, positions[id] ?? saved) }
            for (id, mark) in snapshot.hiddenCards ?? [:] where hiddenCards[id] == nil { hiddenCards[id] = mark }
            let marks = titleMarks.merging(snapshot.titleMarks ?? [:], uniquingKeysWith: TitleMarks.newer)
            if marks != titleMarks { titleMarks = marks }
        }
        for (id, since) in snapshot.missingSince ?? [:] where (missingSince[id] ?? .distantFuture) > since { missingSince[id] = since }
        for (id, key) in snapshot.leftUnread ?? [:] where connected.contains(key) && leftUnread[id] == nil { leftUnread[id] = key }
        for (id, seconds) in snapshot.durations ?? [:] where durations[id] == nil { durations[id] = seconds }
        goneFiles.formUnion(snapshot.goneFiles ?? [])
        let shown = Set(entries.map(\.id))
        sourcePlayed.formUnion((snapshot.sourcePlayed ?? []).filter(shown.contains))
        // Watched before this build (or matched since the last save): their titles are marked seen.
        if readsWatchState { recordTitleMarks() }
    }

    /// Whether the library is older than `maxAge` (or was never fetched).
    public func isStale(maxAge: TimeInterval, now: Date = Date()) -> Bool {
        guard let lastUpdated, !needsRescan else { return true }
        return now.timeIntervalSince(lastUpdated) >= maxAge
    }

    /// How long a file with no TMDB match waits before it's looked up again.
    public static let unmatchedRetry: TimeInterval = 3 * 86_400

    /// Re-reads put.io and matches new files to TMDB. `retryUnmatched` (pull to refresh, Update Now) also looks up
    /// again every file that had no match. `afterChanges`: put.io just changed, so an update that was already running
    /// (and may have read the old state) doesn't count.
    public func refresh(retryUnmatched: Bool = false, afterChanges: Bool = false, now: Date = Date()) async {
        // An update is already running (e.g. the one at launch): wait for it. If this one was asked for by the user
        // (pull to refresh, Update Now) or follows changes, run again afterwards rather than doing nothing.
        // One started before the sources changed (a server added or removed, put.io signed in) would only be thrown
        // away: it stops, and a fresh one reads the sources as they are now.
        if let running = currentRefresh {
            if currentRefreshGeneration != generation {
                running.cancel()
                await running.value
            } else {
                await running.value
                guard retryUnmatched || afterChanges else { return }
            }
            // Someone else already started a newer one meanwhile: that one will do.
            if let another = currentRefresh, another != running { await another.value; return }
        }
        let task = Task { await self.performRefresh(retryUnmatched: retryUnmatched, now: now) }
        currentRefresh = task
        currentRefreshGeneration = generation
        await task.value
        if currentRefresh == task { currentRefresh = nil }
    }

    /// What reading one source gave.
    private enum SourceRead: Sendable {
        /// `complete`: everything the source has (`SourceLibrary.complete`).
        case items([SourceItem], folders: [PutioFile]?, complete: Bool)
        case failed(any Error)
    }

    private func performRefresh(retryUnmatched: Bool, now: Date) async {
        let sources = sources
        guard !sources.isEmpty else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        // Every wait below can end after a sign-out: nothing read from the old account is written then.
        let account = generation
        func stillSignedIn() -> Bool { account == generation }
        // The sources are the truth for files played before this walk; ones played during it are kept (see withPlayed).
        playedOutside = [:]
        let before = Set(entries.map(\.id))
        let sourcesBefore = Dictionary(entries.map { ($0.id, $0.sourceKey) }, uniquingKeysWith: { first, _ in first })
        let requestedAt = now
        let scope = scope
        let rescoped = needsRescan
        // Positions in the lists are as of when the reads began (a save during them is newer).
        let walkStarted = Date()
        let updatedBefore = lastUpdated != nil && !putioUnread
        var reads: [SourceRead?] = Array(repeating: nil, count: sources.count)
        // Sources whose positions were already noted (each once per update, however often it's shown).
        var noted: Set<Int> = []
        // Files matched (or found to have no match, or not looked up because TMDB failed) by an earlier showing in
        // this update: never looked up twice.
        var decided: [Int64: LibraryMatch?] = [:]
        let putioIndex = sources.firstIndex { $0.key == .putio }

        /// Shows what the sources read so far found (`final`: all of them have answered), matching what's new. A source
        /// still being read shows its entries as they were. Returns false once the sources changed (nothing more is
        /// written then).
        func show(final: Bool) async -> Bool {
            var found: [SourceItem] = []
            // Entries of sources that couldn't be read (or haven't answered yet): shown as they were (already matched),
            // until a read works.
            var stale: [LibraryEntry] = []
            var errors: [SourceKey: AppError] = [:]
            var answered = 0
            for (index, source) in sources.enumerated() {
                switch reads[index] {
                case let .items(items, folders, _)?:
                    answered += 1
                    found += items
                    if let folders, stillSignedIn() { folderTree = FolderTree(folders: folders) }
                case let .failed(error)?:
                    answered += 1
                    errors[source.key] = (error as? AppError) ?? .transport(error.localizedDescription)
                    stale += entries.filter { $0.sourceKey == source.key }
                case nil:
                    stale += entries.filter { $0.sourceKey == source.key }
                }
            }
            guard stillSignedIn() else { return false }
            if final {
                sourceErrors = errors
            } else {
                for (index, source) in sources.enumerated() where reads[index] != nil { sourceErrors[source.key] = errors[source.key] }
            }
            // Nothing could be read (so far): the library stays as it was.
            if errors.count == answered {
                if final { lastError = errors[.putio] ?? sources.first.flatMap { errors[$0.key] } }
                return true
            }
            for (index, source) in sources.enumerated() where !noted.contains(index) {
                guard case let .items(items, _, _)? = reads[index] else { continue }
                noted.insert(index)
                if source.key == .putio {
                    notePutioList(items.map(\.entry.file), readAt: walkStarted, firstRead: !updatedBefore)
                    putioUnread = false
                    entriesScope = scope.signature
                    if self.scope.signature == scope.signature { needsRescan = false }
                } else {
                    // Another server's own watch state: positions, played, and when (`noteSourceProgress`).
                    var values: [Int64: SourceProgress] = [:]
                    for item in items {
                        values[item.entry.id] = item.progress ?? SourceProgress(seconds: item.entry.startFrom, played: false)
                    }
                    noteSourceProgress(values, readAt: walkStarted, firstRead: !sourcesRead.contains(source.key))
                    sourcesRead.insert(source.key)
                }
            }
            let state = await store.snapshot
            guard stillSignedIn() else { return false }
            var result = found.map { item in
                LibraryEntry(file: item.entry.file, match: state.matches[item.entry.id], folderName: item.entry.folderName,
                             source: item.entry.source)
            }
            // What a source identified itself is trusted; a match kept from before is used only while it's still that.
            var known: [Int: KnownMatch] = [:]
            for (index, item) in found.enumerated() {
                guard let match = item.known else { continue }
                known[index] = match
                if let kept = result[index].match, !Self.agrees(kept, with: match) { result[index].match = nil }
            }
            // Earlier builds saved one file of each finished season pack as "season N" with no episode: complete
            // those from the file name (nothing else saved about them changes).
            var repaired: [Int64: LibraryMatch] = [:]
            for index in result.indices {
                if let fixed = EpisodeNumbering.repaired(result[index].match, fileName: result[index].file.name) {
                    result[index].match = fixed
                    repaired[result[index].id] = fixed
                }
            }
            if !repaired.isEmpty {
                let fixes = repaired
                await store.update { state in for (id, match) in fixes { state.matches[id] = match } }
                guard stillSignedIn() else { return false }
            }
            // Fix Match choices come first: those files are never looked up.
            overrides = state.matchOverrides
            for index in result.indices {
                if let chosen = override(for: result[index].file) {
                    result[index].match = chosen.match(fileName: result[index].file.name)
                }
            }
            lastError = errors[.putio]
            func show(_ list: [LibraryEntry]) { entries = withPlayed(list + stale) }
            // No TMDB: shown as found, and nothing more (as before other sources existed).
            guard let matcher else {
                show(result)
                return true
            }
            do {
                let catalog = catalog
                // A file shows once it's matched (or known not to match), never as a raw file name while it waits.
                // "No match" is trusted for three days (and never when it has no date: older builds also recorded
                // network errors as no match).
                func knownMiss(_ id: Int64) -> Bool {
                    guard !retryUnmatched, state.unmatched.contains(id), let at = state.unmatchedAt[id] else { return false }
                    return now.timeIntervalSince(at) < Self.unmatchedRetry
                }
                for index in result.indices where result[index].match == nil {
                    if case let match?? = decided[result[index].id] { result[index].match = match }
                }
                // A source's own identification (`known`) is never skipped for an old miss by name.
                var settled = result.indices.map {
                    result[$0].match != nil || decided[result[$0].id] != nil || (known[$0] == nil && knownMiss(result[$0].id))
                }
                let pending = result.indices.filter { !settled[$0] }
                pendingMatches = pending.count
                show(result.indices.filter { settled[$0] }.map { result[$0] })
                let completed = await withTaskGroup(of: (Int, MatchOutcome).self) { group -> Bool in
                    var next = 0
                    var done = 0
                    func add() {
                        let index = pending[next]
                        let entry = result[index]
                        if let match = known[index], let catalog {
                            group.addTask { (index, await Self.knownOutcome(match, catalog)) }
                        } else {
                            group.addTask { (index, await Self.matchOutcome(entry, matcher)) }
                        }
                        next += 1
                    }
                    while next < min(matchParallelism, pending.count) { add() }
                    while let (index, outcome) = await group.next() {
                        guard stillSignedIn() else { group.cancelAll(); return false }
                        let id = result[index].id
                        switch outcome {
                        case let .matched(match):
                            result[index].match = match
                            decided[id] = .some(match)
                            await store.update { state in
                                state.matches[id] = match
                                state.unmatched.remove(id)
                                state.unmatchedAt[id] = nil
                            }
                        case .noMatch:
                            decided[id] = .some(nil)
                            await store.update { state in
                                state.unmatched.insert(id)
                                state.unmatchedAt[id] = now
                            }
                        case .failed:
                            // TMDB couldn't be reached: not a verdict; the next update tries again.
                            decided[id] = .some(nil)
                        }
                        guard stillSignedIn() else { group.cancelAll(); return false }
                        settled[index] = true
                        done += 1
                        pendingMatches -= 1
                        if done % 6 == 0 { show(result.indices.filter { settled[$0] }.map { result[$0] }) }
                        if next < pending.count { add() }
                    }
                    return true
                }
                guard completed, stillSignedIn() else { pendingMatches = 0; return false }
                pendingMatches = 0
            }
            show(result)
            guard final else { return true }
            let now = Date()
            // put.io unread (another source answered): its freshness doesn't advance, so the next due check retries it.
            if errors[.putio] == nil { lastUpdated = now }
            prunePositions(now: now)
            let readInFull = sources.indices.filter { index in
                if case .items(_, _, complete: true)? = reads[index] { return true }
                return false
            }.map { sources[$0].key }
            noteMissing(before: sourcesBefore, readInFull: Set(readInFull), now: requestedAt)
            pruneLongGone(now: requestedAt)
            recordTitleMarks()
            await persist()
            let after = Set(entries.map(\.id))
            onUpdated?(LibraryChange(added: after.subtracting(before).count, removed: before.subtracting(after).count,
                                     rescoped: rescoped))
            return true
        }

        // Every source at once; a failure is that source's own. While others are still being read, what has come in is
        // shown (put.io's first), so a slow or unreachable server never holds up the rest.
        let complete = await withTaskGroup(of: (Int, SourceRead).self) { group -> Bool in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    do {
                        if let putio = source as? PutioSource {
                            let walked = try await putio.walk(scope: scope)
                            // Never read in full as far as gone files go: the walk reads only the library's folders
                            // (`noteMissing`); put.io is asked about each file instead (`confirmGone`).
                            return (index, .items(walked.items, folders: walked.folders, complete: false))
                        }
                        let read = try await source.libraryRead()
                        return (index, .items(read.items, folders: nil, complete: read.complete))
                    } catch {
                        return (index, .failed(error))
                    }
                }
            }
            var waiting = sources.count
            for await (index, read) in group {
                if case let .failed(error) = read, error is CancellationError { group.cancelAll(); return false }
                reads[index] = read
                waiting -= 1
                guard waiting > 0, putioIndex.map({ reads[$0] != nil }) ?? true else { continue }
                if await !show(final: false) { group.cancelAll(); return false }
            }
            return true
        }
        guard complete, await show(final: true), stillSignedIn(), putioIndex != nil, sourceErrors[.putio] == nil else { return }
        // put.io answered: files the profile holds something of that the walk didn't find are asked about.
        guard await confirmGone(now: requestedAt), stillSignedIn() else { return }
        pruneLongGone(now: requestedAt)
        await persist()
    }

    /// In-progress files of Continue Watching (`continueWatchingCards` without its Up Next cards), most recently
    /// watched first, one per title.
    public var continueWatching: [LibraryEntry] { continueWatchingCards.compactMap(\.resumeEntry) }

    /// Whether `a` was watched more recently than `b`: when it was watched on any device (this one, another through
    /// iCloud, or a change put.io reported), then the order of this session, then put.io's change date.
    func watchedLater(_ a: LibraryEntry, _ b: LibraryEntry) -> Bool {
        let wa = positions[a.id]?.watchedAt, wb = positions[b.id]?.watchedAt
        if wa != wb, wa != nil || wb != nil { return (wa ?? .distantPast) > (wb ?? .distantPast) }
        let ta = touchedOrder[a.id], tb = touchedOrder[b.id]
        if ta != nil || tb != nil { return (ta ?? -1) > (tb ?? -1) }
        return (a.file.updatedAt ?? "") > (b.file.updatedAt ?? "")
    }

    /// Whether the user has played this entry (on any device) since the library remembers; `watchedLater` orders those.
    func hasBeenPlayed(_ entry: LibraryEntry) -> Bool {
        positions[entry.id]?.watchedAt != nil || touchedOrder[entry.id] != nil
    }

    /// Newest files, each movie or show once, at its newest file (another version of a movie, a show's next episode).
    public var recentlyAdded: [LibraryEntry] {
        var seen: Set<String> = []
        return Array(entries.filter { entry in
            guard let match = entry.match else { return true }
            return seen.insert("\(match.mediaType.rawValue)-\(match.tmdbID)").inserted
        }.prefix(20))
    }

    /// Newest movies, or newest shows (each show once, at its newest episode), for the Movies / TV Shows tabs.
    public func recentlyAdded(_ kind: MediaKind, limit: Int = 20) -> [LibraryEntry] {
        var seen: Set<Int> = []
        return Array(entries.filter { entry in
            guard let match = entry.match, match.mediaType == kind else { return false }
            return seen.insert(match.tmdbID).inserted
        }.prefix(limit))
    }

    public func matching(tmdbID: Int, season: Int? = nil, episode: Int? = nil) -> [LibraryEntry] {
        entries.filter {
            $0.match?.tmdbID == tmdbID
                && (season == nil || $0.match?.season == season)
                && (episode == nil || $0.match?.episode == episode)
        }
    }

    /// The newest known position; put.io's list value when nothing else is known (the main profile's: another
    /// profile starts from the beginning).
    public func resumeSeconds(for entry: LibraryEntry) -> Int {
        positions[entry.id]?.seconds ?? (followsSharedWatchState ? entry.startFrom : 0)
    }

    /// Same, for a file known only by its id.
    public func resumeSeconds(fileID: Int64) -> Int {
        if let seconds = positions[fileID]?.seconds { return seconds }
        guard followsSharedWatchState else { return 0 }
        return entries.first { $0.id == fileID }?.startFrom ?? 0
    }

    /// The video's length when the player (here or on another device) has seen it.
    public func duration(fileID: Int64) -> Int? { durations[fileID] }

    /// The video's length, as the player found it (saved with the next position).
    public func noteDuration(fileID: Int64, seconds: Int) {
        guard seconds > 0, durations[fileID] != seconds else { return }
        durations[fileID] = seconds
    }

    /// How far into the video (0…1), shown as a bar on its card. Uses the length the player saw, else put.io's,
    /// else `estimatedLength` (TMDB's runtime). nil when it hasn't been started, or the length isn't known.
    public func watchedFraction(for entry: LibraryEntry, estimatedLength: Int? = nil) -> Double? {
        let position = resumeSeconds(for: entry)
        guard position >= 30, let length = durations[entry.id] ?? entry.file.duration ?? estimatedLength, length > 0 else { return nil }
        return min(1, Double(position) / Double(length))
    }

    /// Seconds left to watch, when the length is known (see `watchedFraction`).
    public func remainingSeconds(for entry: LibraryEntry, estimatedLength: Int? = nil) -> Int? {
        let position = resumeSeconds(for: entry)
        guard position >= 30, let length = durations[entry.id] ?? entry.file.duration ?? estimatedLength, length > position else { return nil }
        return length - position
    }

    /// A position saved on this device: the newest there is, waiting to reach put.io (`markSent`). `watched`: it
    /// reached the end (`Watched`; `seconds` is 0 then). Other sources' positions never wait: the player reports them
    /// to their source itself (`PlaybackSession`). Nor do another profile's: put.io's position is the main profile's.
    public func noteProgress(fileID: Int64, seconds: Int, now: Date = Date(), watched: Bool = false) {
        setPosition(fileID, WatchProgress.merged(positions[fileID], WatchProgress(seconds: seconds, at: now, source: .device,
                                                                                  watchedAt: now,
                                                                                  pending: followsSharedWatchState && SourceID.isPutio(fileID),
                                                                                  finishedAt: watched ? now : nil)), play: true)
        touchCount += 1
        touchedOrder[fileID] = touchCount
        lastProgressAt = now
        Task { await persist() }
    }

    /// The active profile's watch state (positions and removed Continue Watching cards). Its log is the app's to fill.
    public func exportWatchState() -> ProfileWatchState {
        ProfileWatchState(positions: positions, hiddenCards: hiddenCards, titles: titleMarks)
    }

    /// This device's history waits for a profile (`AppModel.hasUnclaimedHistory`): put.io's and the servers' watch
    /// state is neither read nor sent meanwhile (it may become another profile's). The positions stay as they are,
    /// those put.io wasn't sent yet still flagged, for whichever profile takes them.
    func holdSharedWatchState(_ held: Bool) {
        // Guest's never does.
        followsSharedWatchState = !held && !keepsWatchStateInMemory
    }

    /// The saved positions are another profile's (a reset away from it): not read back from here on.
    func ignoreCachedWatchState() {
        ignoresCachedWatchState = true
        watchStateResets += 1
    }

    /// Writes the watch state into the saved library now, also when the library itself wasn't read yet. (Guest's:
    /// none.)
    func saveWatchState() async {
        if lastUpdated != nil {
            await persist()
        } else if keepsWatchStateInMemory {
            await cache.replaceWatchState(positions: [:], hiddenCards: [:], titleMarks: [:])
        } else {
            await cache.replaceWatchState(positions: positions, hiddenCards: hiddenCards, titleMarks: titleMarks)
        }
        ignoresCachedWatchState = false
    }

    /// Replaces the watch state with a profile's (switching profile). Session-only state (cards touched this
    /// session, files played outside the library) starts over. `inMemoryOnly`: the built-in Guest's, never saved.
    public func adoptWatchState(_ state: ProfileWatchState, followsShared: Bool, inMemoryOnly: Bool = false) {
        positions = state.positions
        hiddenCards = state.hiddenCards
        titleMarks = state.titles
        touchedOrder = [:]
        touchCount = 0
        playedOutside = [:]
        followsSharedWatchState = followsShared && !inMemoryOnly
        keepsWatchStateInMemory = inMemoryOnly
        // A profile's file from before marks: its watched files mark their titles.
        recordTitleMarks()
        Task { await persist() }
    }

    /// A file being played that the library doesn't have yet (played from Files, a transfer that just finished):
    /// added now so Continue Watching shows it right away, not after the next update. Nothing changes for a file it has.
    public func notePlayed(_ entry: LibraryEntry) {
        goneFiles.remove(entry.id)
        guard !entries.contains(where: { $0.id == entry.id }) else { return }
        playedOutside[entry.id] = entry
        entries = Self.sorted(entries + [entry])
    }

    /// A file played elsewhere that put.io no longer has: off the screen now (the next update would drop it anyway).
    func dropPlayedOutside(_ id: Int64) {
        guard playedOutside.removeValue(forKey: id) != nil else { return }
        entries.removeAll { $0.id == id }
    }

    /// What an update found, plus files played while it ran that it didn't find (its walk may have passed their
    /// folder before they were played).
    private func withPlayed(_ found: [LibraryEntry]) -> [LibraryEntry] {
        let ids = Set(found.map(\.id))
        return Self.sorted(found + playedOutside.values.filter { !ids.contains($0.id) })
    }

    /// Deletes files from put.io and forgets them locally.
    /// Other sources' entries are left alone (deleting from them isn't something the app does).
    public func delete(_ doomed: [LibraryEntry]) async throws {
        let ids = doomed.filter(\.isPutio).map(\.id)
        guard let putio, !ids.isEmpty else { return }
        try await putio.deleteFiles(ids: ids)
        await forget(Set(ids))
    }

    /// Drops files deleted elsewhere (the file manager) right away, with what was saved about them.
    public func forget(_ ids: Set<Int64>, now: Date = Date()) async {
        guard entries.contains(where: { ids.contains($0.id) }) else { return }
        entries.removeAll { ids.contains($0.id) }
        for id in ids where missingSince[id] == nil { missingSince[id] = now }
        for id in ids { playedOutside[id] = nil }
        await store.update { state in
            state.finished.removeAll { ids.contains($0.fileID) }
            for id in ids { state.matches[id] = nil }
        }
        await persist()
    }

    /// Sets (or clears) the match of entries on screen, then saves the library. For Fix Match.
    func setMatches(_ changes: [Int64: LibraryMatch?]) async {
        guard !changes.isEmpty else { return }
        for index in entries.indices {
            if let change = changes[entries[index].id] { entries[index].match = change }
        }
        await persist()
    }

    public func record(file: PutioFile, match: LibraryMatch) async {
        await record([(file, match)])
    }

    /// Several files at once (every episode of a season pack).
    public func record(_ items: [(file: PutioFile, match: LibraryMatch)]) async {
        guard !items.isEmpty else { return }
        await store.update { state in
            for (file, match) in items {
                state.matches[file.id] = match
                state.unmatched.remove(file.id)
                state.unmatchedAt[file.id] = nil
            }
        }
        for (file, match) in items.reversed() {
            if let index = entries.firstIndex(where: { $0.id == file.id }) {
                entries[index].match = match
            } else {
                entries.insert(LibraryEntry(file: file, match: match, folderName: nil), at: 0)
            }
        }
        await persist()
    }

    struct FoundVideo: Sendable { let file: PutioFile; let folder: String? }

    /// Breadth-first walk of what `scope` covers, listing up to `parallelism` folders at a time: the top of put.io
    /// (its loose videos, and the in-scope folders there), everything below those, and the folders picked in Settings.
    /// Every top-level folder is still reported to `onFolder`, so the folder tree can find Movies and TV Series.
    nonisolated static func walk(_ putio: any PutioService, scope: LibraryScope = .standard, maxFolders: Int, parallelism: Int = 6,
                                 onFolder: (PutioFile) -> Void = { _ in }) async throws -> [FoundVideo] {
        struct Pending { let id: Int64; let name: String?; let optional: Bool }
        // A picked folder that no longer exists is skipped rather than failing the whole update.
        var queue = [Pending(id: 0, name: nil, optional: false)]
            + scope.extraRoots.map { Pending(id: $0.id, name: $0.name, optional: true) }
        var queued = Set(queue.map(\.id))
        var seenVideos: Set<Int64> = []
        var visited = 0
        var videos: [FoundVideo] = []
        while !queue.isEmpty, visited < maxFolders {
            try Task.checkCancellation()
            let batch = Array(queue.prefix(min(parallelism, maxFolders - visited)))
            queue.removeFirst(batch.count)
            visited += batch.count
            let listed = try await withThrowingTaskGroup(of: (Int, [PutioFile]).self) { group in
                for (index, folder) in batch.enumerated() {
                    group.addTask {
                        if folder.optional { return (index, (try? await putio.listFiles(parentID: folder.id).files) ?? []) }
                        return (index, try await putio.listFiles(parentID: folder.id).files)
                    }
                }
                var results: [(Int, [PutioFile])] = []
                for try await result in group { results.append(result) }
                return results.sorted { $0.0 < $1.0 }
            }
            for (index, files) in listed {
                let atTop = batch[index].id == 0
                for file in files {
                    if file.isFolder {
                        onFolder(file)
                        let reads = atTop ? scope.includesTopLevelFolder(file) : !isSkippedFolder(file.name)
                        if reads, queued.insert(file.id).inserted { queue.append(Pending(id: file.id, name: file.name, optional: false)) }
                    } else if file.isVideo, !isSample(file), seenVideos.insert(file.id).inserted {
                        videos.append(FoundVideo(file: file, folder: batch[index].name))
                    }
                }
            }
        }
        return videos
    }

    func persist() async {
        guard let lastUpdated else { return }
        // Guest's watch state stays in memory: the saved library has none while Guest is in use.
        let memoryOnly = keepsWatchStateInMemory
        let positions = memoryOnly ? [:] : positions
        let hiddenCards = memoryOnly ? [:] : hiddenCards
        let titleMarks = memoryOnly ? [:] : titleMarks
        await cache.save(LibrarySnapshot(entries: entries, updatedAt: lastUpdated, folders: Array(folderTree.folders.values),
                                         durations: durations, scope: entriesScope, positions: positions,
                                         hiddenCards: hiddenCards.isEmpty ? nil : hiddenCards,
                                         goneFiles: goneFiles.isEmpty ? nil : goneFiles,
                                         sourcePlayed: sourcePlayed.isEmpty ? nil : sourcePlayed,
                                         titleMarks: titleMarks.isEmpty ? nil : titleMarks,
                                         missingSince: missingSince.isEmpty ? nil : missingSince,
                                         leftUnread: leftUnread.isEmpty ? nil : leftUnread))
    }

    /// Folders that only hold subtitles, samples or artwork: not read (a season pack's "Subs" folder alone can hold
    /// a folder per episode).
    public nonisolated static func isSkippedFolder(_ name: String) -> Bool {
        ["subs", "subtitles", "sub", "sample", "samples", "screens", "screenshots", "proof", "artwork", "covers"]
            .contains(name.trimmingCharacters(in: .whitespaces).lowercased())
    }

    nonisolated static func isSample(_ file: PutioFile) -> Bool {
        file.name.lowercased().contains("sample") && (file.size ?? 0) < 300_000_000
    }

    enum MatchOutcome: Sendable {
        case matched(LibraryMatch)
        case noMatch
        case failed
    }

    /// A match the source supplied, completed with TMDB's title and artwork (same retries as `matchOutcome`).
    static func knownOutcome(_ known: KnownMatch, _ catalog: any CatalogService) async -> MatchOutcome {
        for attempt in 0..<3 {
            do {
                let item = try await catalog.item(known.kind, id: known.tmdbID)
                return .matched(LibraryMatch(tmdbID: known.tmdbID, mediaType: known.kind, season: known.season,
                                             episode: known.episode, confidence: 1, title: item.title, year: item.year,
                                             posterPath: item.posterPath, backdropPath: item.backdropPath))
            } catch {
                if attempt < 2 { try? await Task.sleep(for: .milliseconds(1500 * (attempt + 1))) }
            }
        }
        return .failed
    }

    /// Whether a saved match still says what the source knows (else it's looked up again).
    static func agrees(_ match: LibraryMatch, with known: KnownMatch) -> Bool {
        match.tmdbID == known.tmdbID && match.mediaType == known.kind && match.season == known.season
            && match.episode == known.episode
    }

    /// Matches with up to two retries (after 1.5 s and 3 s) when TMDB fails or rate-limits.
    static func matchOutcome(_ entry: LibraryEntry, _ matcher: LibraryMatcher) async -> MatchOutcome {
        for attempt in 0..<3 {
            do {
                return try await match(entry, matcher).map(MatchOutcome.matched) ?? .noMatch
            } catch {
                if attempt < 2 { try? await Task.sleep(for: .milliseconds(1500 * (attempt + 1))) }
            }
        }
        return .failed
    }

    static func match(_ entry: LibraryEntry, _ matcher: LibraryMatcher) async throws -> LibraryMatch? {
        if let match = try await matcher.match(fileName: entry.file.name) { return match }
        guard let folder = entry.folderName, let match = try await matcher.match(fileName: folder) else { return nil }
        // A folder like "Show S02" names the show; keep any episode number the file name carries.
        let parsed = ReleaseNameParser.parse(entry.file.name)
        return LibraryMatch(tmdbID: match.tmdbID, mediaType: match.mediaType,
                            season: parsed.season ?? match.season, episode: parsed.episode ?? match.episode,
                            confidence: match.confidence * 0.9, title: match.title, year: match.year,
                            posterPath: match.posterPath, backdropPath: match.backdropPath)
    }

    static func sorted(_ entries: [LibraryEntry]) -> [LibraryEntry] {
        entries.sorted { ($0.file.createdAt ?? "") > ($1.file.createdAt ?? "") }
    }
}
