import AMDBCore
import Foundation

/// A movie or show the user has watched: rated or checked in on IMDb, or played in this app.
public struct WatchedTitle: Codable, Sendable, Hashable, Identifiable {
    public let title: FeedTitle
    /// The user's IMDb rating, 1–10.
    public let rating: Int?
    /// When it was last rated, checked in or played.
    public let lastSeen: Date?
    /// Seen through: on IMDb, or played to the end here (a show: an episode). False for one only started here.
    public let finished: Bool

    public init(title: FeedTitle, rating: Int?, lastSeen: Date?, finished: Bool) {
        self.title = title; self.rating = rating; self.lastSeen = lastSeen; self.finished = finished
    }

    public var id: String { "\(title.kind.rawValue)-\(title.tmdbID)" }
    public var item: CatalogItem { title.item }

    /// The same title from two places as one: a rating, the latest date, seen through if either says so, and the
    /// title that knows its genres.
    func combined(with other: WatchedTitle) -> WatchedTitle {
        let title = (title.genreIDs ?? []).isEmpty && !(other.title.genreIDs ?? []).isEmpty ? other.title : title
        return WatchedTitle(title: title, rating: rating ?? other.rating, lastSeen: [lastSeen, other.lastSeen].compactMap { $0 }.max(),
                            finished: finished || other.finished)
    }

    /// One per title, in first-seen order.
    static func merged(_ titles: [WatchedTitle]) -> [WatchedTitle] {
        var order: [String] = []
        var byID: [String: WatchedTitle] = [:]
        for title in titles {
            if let known = byID[title.id] {
                byID[title.id] = known.combined(with: title)
            } else {
                order.append(title.id)
                byID[title.id] = title
            }
        }
        return order.compactMap { byID[$0] }
    }
}

/// What the user has watched, for Surprise Me (never picks it) and Blast from the Past (picks only from it): their
/// public IMDb ratings and check-ins from the connected profile, matched to TMDB, plus what they played here. Shown at
/// once from the last load; IMDb is read again after `freshFor`, and each IMDb title is looked up on TMDB once.
@Observable @MainActor
public final class WatchHistory {
    /// From IMDb, newest first.
    public private(set) var imdb: [WatchedTitle] = []
    public private(set) var isLoading = false
    /// Why IMDb tells less than it could (private ratings, a list link), for Settings.
    public private(set) var problem: String?
    public private(set) var lastLoaded: Date?

    public static let freshFor: TimeInterval = 6 * 3600
    /// The most recent IMDb titles looked up on TMDB (the first load of a long history takes about a minute).
    public static let maxTitles = 2000
    /// TMDB lookups that found nothing are tried again after this.
    static let missRetry: TimeInterval = 7 * 24 * 3600

    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private var ref: IMDbListRef?
    /// An IMDb link is set (tests).
    var isLinked: Bool { ref != nil }
    @ObservationIgnored private var service: (any IMDbHistoryService)?
    @ObservationIgnored private var catalog: (any CatalogService)?
    @ObservationIgnored private var readDisk = false
    /// IMDb id, or a title's id ("movie-949") for one played here → its TMDB title, with genres.
    @ObservationIgnored private var known: [String: FeedTitle] = [:]
    @ObservationIgnored private var misses: [String: Date] = [:]
    /// Something changed since the file was written (a load that changes nothing doesn't write it again).
    @ObservationIgnored private var unsaved = false

    public init(fileURL: URL?) { self.fileURL = fileURL }

    /// The user's IMDb rating of a movie or show (1–10), from their IMDb history as last loaded; nil when it isn't
    /// there or wasn't rated. Shown read-only where the profile has no rating of its own.
    public func rating(for item: CatalogItem) -> Int? {
        imdb.first { $0.title.tmdbID == item.tmdbID && $0.title.kind == item.mediaType }?.rating
            .flatMap { TitleRatings.values.contains($0) ? $0 : nil }
    }

    public static func defaultURL() -> URL {
        StorageLocation.directory.appending(path: "watch-history.json")
    }

    public func configure(link: String?, service: any IMDbHistoryService, catalog: (any CatalogService)?) {
        let newRef = link.flatMap(IMDbListRef.parse)
        if newRef != ref, ref != nil {
            // Another IMDb user (or none): what was read belongs to the old one.
            imdb = []
            problem = nil
            lastLoaded = nil
            unsaved = true
        }
        ref = newRef
        self.service = service
        self.catalog = catalog
    }

    /// Everything watched: IMDb's, and `played` here (with the genres looked up for those). `seen`: titles known only
    /// by their id (`LibraryIndex.seenTitlesNotInLibrary`), counted once looked up (`load`).
    public func titles(played: [WatchedTitle], seen: [WatchedTitle] = []) -> [WatchedTitle] {
        readCacheOnce()
        func enriched(_ title: WatchedTitle) -> WatchedTitle? {
            known[title.id].map { WatchedTitle(title: $0, rating: title.rating, lastSeen: title.lastSeen, finished: title.finished) }
        }
        return WatchedTitle.merged(imdb + played.map { enriched($0) ?? $0 } + seen.compactMap(enriched))
    }

    /// Reads IMDb again when it's stale (or always, with `force`), and looks up the genres of titles `played` here.
    /// A failed read keeps what was saved.
    public func load(played: [WatchedTitle] = [], force: Bool = false, now: Date = Date()) async {
        readCacheOnce()
        guard let catalog, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        await lookUp(played.filter { known[$0.id] == nil && ($0.title.genreIDs ?? []).isEmpty }, catalog: catalog, now: now)
        defer { if unsaved { save() } }
        guard let ref, let service else { return }
        if case .list = ref {
            let note = "A list link doesn't say what you've watched. Connect your IMDb profile link instead, so Surprise Me "
                + "skips what you've rated."
            if problem != note || !imdb.isEmpty { unsaved = true }
            imdb = []
            problem = note
            return
        }
        if !force, let lastLoaded, now.timeIntervalSince(lastLoaded) < Self.freshFor { return }
        guard let history = try? await service.watchHistory(ref, limit: 5000), self.ref == ref else { return }
        problem = history.ratingsArePrivate
            ? "Your IMDb ratings are private, so only your check-ins count. Make them public on imdb.com so Surprise Me skips what you've rated."
            : nil
        let recent = Array(history.titles.prefix(Self.maxTitles))
        let missing = recent.filter { known[$0.imdbID] == nil && misses[$0.imdbID].map { now.timeIntervalSince($0) > Self.missRetry } ?? true }
        let shows = Set(missing.filter(\.isShow).map(\.imdbID))
        let found = await Self.lookUp(missing.map(\.imdbID)) { id in
            guard let item = try? await catalog.findByIMDb(id) else { return nil }
            return item.mediaType == (shows.contains(id) ? .tv : .movie) ? item : nil
        }
        for title in missing {
            if let item = found[title.imdbID] { known[title.imdbID] = FeedTitle(item) } else { misses[title.imdbID] = now }
        }
        imdb = WatchedTitle.merged(recent.compactMap { title in
            known[title.imdbID].map { WatchedTitle(title: $0, rating: title.rating, lastSeen: title.date, finished: true) }
        })
        lastLoaded = now
        unsaved = true
    }

    /// Genres of titles played here (their saved match has none), at most 100 a load.
    private func lookUp(_ played: [WatchedTitle], catalog: any CatalogService, now: Date) async {
        let wanted = played.filter { misses[$0.id].map { now.timeIntervalSince($0) > Self.missRetry } ?? true }.prefix(100)
        let kinds = Dictionary(wanted.map { ($0.id, $0.title.kind) }, uniquingKeysWith: { a, _ in a })
        let ids = Dictionary(wanted.map { ($0.id, $0.title.tmdbID) }, uniquingKeysWith: { a, _ in a })
        let found = await Self.lookUp(Array(kinds.keys)) { id in
            guard let kind = kinds[id], let tmdbID = ids[id] else { return nil }
            return try? await catalog.item(kind, id: tmdbID)
        }
        for title in wanted {
            if let item = found[title.id] { known[title.id] = FeedTitle(item) } else { misses[title.id] = now }
        }
        if !wanted.isEmpty { unsaved = true }
    }

    /// Six lookups at a time.
    private static func lookUp(_ keys: [String], _ find: @escaping @Sendable (String) async -> CatalogItem?) async -> [String: CatalogItem] {
        await withTaskGroup(of: (String, CatalogItem?).self) { group in
            var results: [String: CatalogItem] = [:]
            var next = 0
            func add() {
                let key = keys[next]
                group.addTask { (key, await find(key)) }
                next += 1
            }
            while next < min(6, keys.count) { add() }
            while let (key, item) = await group.next() {
                if let item { results[key] = item }
                if next < keys.count { add() }
            }
            return results
        }
    }

    // MARK: Saved

    private struct Snapshot: Codable {
        var user: String?
        var imdb: [WatchedTitle]
        var loadedAt: Date?
        var problem: String?
        var known: [String: FeedTitle]
        var misses: [String: Date]
    }

    /// Which IMDb user the saved history belongs to.
    private var user: String? {
        switch ref {
        case let .watchlist(userID)?: userID
        case let .profileWatchlist(profileID)?: profileID
        case let .list(id)?: id
        case nil: nil
        }
    }

    private func readCacheOnce() {
        guard !readDisk else { return }
        readDisk = true
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return }
        known = snapshot.known
        misses = snapshot.misses
        guard snapshot.user == user, user != nil else { return }
        imdb = snapshot.imdb
        lastLoaded = snapshot.loadedAt
        problem = snapshot.problem
    }

    private func save() {
        guard let fileURL else { return }
        let snapshot = Snapshot(user: user, imdb: imdb, loadedAt: lastLoaded, problem: problem, known: known, misses: misses)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
        unsaved = false
    }
}
