import AMDBCore
import Foundation
import Observation

/// A latest-list title matched to TMDB, saved so the rows show instantly next time.
public struct FeedTitle: Codable, Sendable, Hashable {
    public let tmdbID: Int
    public let kind: MediaKind
    public let title: String
    public let overview: String
    public let posterPath: String?
    public let backdropPath: String?
    public let year: Int?
    public let voteAverage: Double?
    /// TMDB genres; nil in files saved before they were kept.
    public let genreIDs: [Int]?

    init(_ item: CatalogItem) {
        tmdbID = item.tmdbID; kind = item.mediaType; title = item.title; overview = item.overview
        posterPath = item.posterPath; backdropPath = item.backdropPath; year = item.year; voteAverage = item.voteAverage
        genreIDs = item.genreIDs
    }

    public var item: CatalogItem {
        CatalogItem(tmdbID: tmdbID, mediaType: kind, title: title, overview: overview, posterPath: posterPath,
                    backdropPath: backdropPath, year: year, voteAverage: voteAverage, genreIDs: genreIDs ?? [])
    }
}

public struct LatestFeedSnapshot: Codable, Sendable {
    public var updatedAt: Date
    public var movies: [FeedTitle]
    public var shows: [FeedTitle]
    /// Titles already matched to TMDB, so opening the app doesn't look them all up again.
    public var resolved: [String: FeedTitle]?
    /// When each list was last read; nil in files saved before they were kept (then `updatedAt`).
    public var moviesReadAt: Date?
    public var showsReadAt: Date?
    /// Rows that came from TMDB because the list couldn't be read.
    public var moviesFromTMDB: Bool?
    public var showsFromTMDB: Bool?
}

/// "Latest Movies / Latest Shows" rows for the Movies and TV Shows tabs: MyMoviz's newest movies and shows, matched
/// to TMDB and kept for six hours (and on disk, so the rows show at once next launch).
///
/// The rows never go empty because a site changed: a list that can't be read, or gives nothing TMDB can match, keeps
/// the row it showed; after three days without a good read (or with no row yet) the row shows TMDB's newest digital
/// releases instead, until the list can be read again.
@Observable @MainActor
public final class LatestFeed {
    public private(set) var movies: [CatalogItem] = []
    public private(set) var shows: [CatalogItem] = []
    public private(set) var isLoading = false
    public private(set) var updatedAt: Date?

    public static let maxAge: TimeInterval = 6 * 3600
    /// How long a row from the list is kept while the list can't be read.
    public static let staleAfter: TimeInterval = 3 * 86400
    @ObservationIgnored private let fileURL: URL?
    @ObservationIgnored private var readDisk = false
    @ObservationIgnored private var resolved: [String: CatalogItem] = [:]
    @ObservationIgnored private var readAt: [MediaKind: Date] = [:]
    @ObservationIgnored private var fromTMDB: Set<MediaKind> = []

    public init(fileURL: URL?) { self.fileURL = fileURL }

    public static func defaultURL() -> URL {
        StorageLocation.directory.appending(path: "latest-feed.json")
    }

    public func load(sources: [any LatestTitlesSource], catalog: (any CatalogService)?, force: Bool = false,
                     now: Date = Date(), limit: Int = 48) async {
        readCacheOnce()
        if !force, let updatedAt, now.timeIntervalSince(updatedAt) < Self.maxAge { return }
        guard !sources.isEmpty, let catalog, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        var lists: [MediaKind: [[LatestTitle]]] = [:]
        var failed = false
        for source in sources {
            guard let list = try? await source.latestTitles(), !list.isEmpty else { failed = true; continue }
            lists[source.kind == .tv ? .tv : .movie, default: []].append(list)
        }
        var found: [LatestTitle] = []
        for kind in Set(sources.map { $0.kind == .tv ? MediaKind.tv : .movie }).sorted(by: { $0 == .movie && $1 == .tv }) {
            let titles = Array(LatestTitle.combine(lists[kind] ?? []).prefix(limit))
            found += titles
            let items = await resolveRemembering(titles, catalog: catalog)
            if !items.isEmpty {
                setRow(kind, items)
                readAt[kind] = now
                fromTMDB.remove(kind)
                continue
            }
            // The list couldn't be read, or gave nothing TMDB matched: the row stays, unless it's from TMDB already
            // (refresh it), there is none, or it's older than three days.
            failed = true
            let stale = readAt[kind].map { now.timeIntervalSince($0) > Self.staleAfter } ?? true
            guard row(kind).isEmpty || stale || fromTMDB.contains(kind) else { continue }
            let newest = (try? await catalog.discover(kind, query: Self.fallbackQuery(kind, today: now))) ?? []
            if !newest.isEmpty {
                setRow(kind, Array(newest.prefix(limit)))
                fromTMDB.insert(kind)
            }
        }
        // Remembered matches stay bounded to titles the lists still contain; not while a list failed, since the
        // rows it still shows are matched by keys only that list holds.
        let keys = Set(found.map(\.mergeKey))
        if !failed, resolved.count > 600 { resolved = resolved.filter { keys.contains($0.key) } }
        updatedAt = now
        save()
    }

    /// TMDB's newest when the list can't be read. Movies: a digital release in the US in the last 60 days, newest
    /// first, with a few votes. Shows: an episode in the last three days, most popular first, without talk, news,
    /// reality and soaps. (Wider than "New to Stream" / "New Episodes This Week", so the rows differ.)
    static func fallbackQuery(_ kind: MediaKind, today: Date) -> DiscoverQuery {
        let day = { (offset: Int) in CuratedList.day(today, plus: offset) }
        if kind == .tv {
            return DiscoverQuery(["air_date.gte": day(-3), "air_date.lte": day(0), "sort_by": "popularity.desc",
                                  "vote_count.gte": "5", "without_genres": CuratedList.notSeries])
        }
        return DiscoverQuery(["with_release_type": "4", "region": "US", "release_date.gte": day(-60),
                              "release_date.lte": day(0), "sort_by": "release_date.desc", "vote_count.gte": "3"])
    }

    private func row(_ kind: MediaKind) -> [CatalogItem] { kind == .tv ? shows : movies }

    private func setRow(_ kind: MediaKind, _ items: [CatalogItem]) {
        if kind == .tv { shows = items } else { movies = items }
    }

    public func clear() {
        movies = []
        shows = []
        updatedAt = nil
        resolved = [:]
        readAt = [:]
        fromTMDB = []
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
    }

    /// Like `resolveKeys`, but titles matched before aren't looked up again.
    private func resolveRemembering(_ titles: [LatestTitle], catalog: any CatalogService) async -> [CatalogItem] {
        let unknown = titles.filter { resolved[$0.mergeKey] == nil }
        for (key, item) in await Self.resolveKeys(unknown, catalog: catalog) { resolved[key] = item }
        var seen: Set<String> = []
        return titles.compactMap { resolved[$0.mergeKey] }.filter { seen.insert($0.id).inserted }
    }

    /// Matches keyed by each title's merge key; six lookups at a time.
    static func resolveKeys(_ titles: [LatestTitle], catalog: any CatalogService) async -> [String: CatalogItem] {
        await withTaskGroup(of: (String, CatalogItem?).self) { group in
            var results: [String: CatalogItem] = [:]
            var next = 0
            func add(_ index: Int) {
                let title = titles[index]
                group.addTask { (title.mergeKey, await resolve(title, catalog: catalog)) }
            }
            while next < min(6, titles.count) { add(next); next += 1 }
            while let (key, item) = await group.next() {
                if let item { results[key] = item }
                if next < titles.count { add(next); next += 1 }
            }
            return results
        }
    }

    /// TMDB item for a title: by IMDb id, else by title and year.
    private static func resolve(_ title: LatestTitle, catalog: any CatalogService) async -> CatalogItem? {
        if let imdbID = title.imdbID, let item = try? await catalog.findByIMDb(imdbID), item.mediaType == title.kind {
            return item
        }
        let results = title.kind == .tv
            ? try? await catalog.searchTV(title: title.title, year: title.year)
            : try? await catalog.searchMovie(title: title.title, year: title.year)
        return results?.first
    }

    private func readCacheOnce() {
        guard !readDisk else { return }
        readDisk = true
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let snapshot = try? JSONDecoder().decode(LatestFeedSnapshot.self, from: data) else { return }
        movies = snapshot.movies.map(\.item)
        shows = snapshot.shows.map(\.item)
        updatedAt = snapshot.updatedAt
        resolved = (snapshot.resolved ?? [:]).mapValues(\.item)
        readAt[.movie] = snapshot.moviesReadAt ?? (snapshot.moviesFromTMDB == true ? nil : snapshot.updatedAt)
        readAt[.tv] = snapshot.showsReadAt ?? (snapshot.showsFromTMDB == true ? nil : snapshot.updatedAt)
        if snapshot.moviesFromTMDB == true { fromTMDB.insert(.movie) }
        if snapshot.showsFromTMDB == true { fromTMDB.insert(.tv) }
    }

    private func save() {
        guard let fileURL, let updatedAt else { return }
        let snapshot = LatestFeedSnapshot(updatedAt: updatedAt, movies: movies.map(FeedTitle.init), shows: shows.map(FeedTitle.init),
                                          resolved: resolved.mapValues(FeedTitle.init),
                                          moviesReadAt: readAt[.movie], showsReadAt: readAt[.tv],
                                          moviesFromTMDB: fromTMDB.contains(.movie), showsFromTMDB: fromTMDB.contains(.tv))
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}
