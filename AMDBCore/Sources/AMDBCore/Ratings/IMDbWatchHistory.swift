import Foundation

/// A title the user rated or checked in on IMDb; an episode counts as its show.
public struct IMDbWatchedTitle: Sendable, Equatable, Codable {
    public let imdbID: String
    public let title: String
    /// IMDb's type: movie, tvSeries, tvMiniSeries, tvMovie…
    public let kind: String?
    public let year: Int?
    /// The user's rating (1–10) of the title itself; nil when it was only checked in, or only episodes were rated.
    public let rating: Int?
    /// When it was last rated or checked in.
    public let date: Date?

    public init(imdbID: String, title: String, kind: String?, year: Int?, rating: Int?, date: Date?) {
        self.imdbID = imdbID; self.title = title; self.kind = kind; self.year = year; self.rating = rating; self.date = date
    }

    public var isShow: Bool { kind.map { $0.lowercased().hasPrefix("tv") && $0 != "tvMovie" } ?? false }
}

public struct IMDbWatchHistory: Sendable, Equatable {
    /// Newest first.
    public let titles: [IMDbWatchedTitle]
    /// IMDb didn't share the ratings (they're private); check-ins may still be there.
    public let ratingsArePrivate: Bool

    public init(titles: [IMDbWatchedTitle], ratingsArePrivate: Bool) {
        self.titles = titles; self.ratingsArePrivate = ratingsArePrivate
    }
}

extension IMDbWatchlistClient {
    /// What the user has watched, from their public IMDb ratings and check-ins ("I've watched this"), merged by
    /// title, newest first. A list link (ls…) names no user: nothing.
    public func watchHistory(_ ref: IMDbListRef, limit: Int = 5000) async throws -> IMDbWatchHistory {
        let user: String
        switch ref {
        case let .watchlist(userID): user = Self.clean(userID)
        case let .profileWatchlist(profileID): user = Self.clean(try await userID(profileID: profileID))
        case .list: return IMDbWatchHistory(titles: [], ratingsArePrivate: false)
        }
        var entries: [IMDbWatchedTitle] = []
        var ratingsArePrivate = false
        do {
            entries += try await pages(limit: limit) { try await ratingsPage(user: user, after: $0) }
        } catch IMDbWatchlistError.privateOrMissing {
            ratingsArePrivate = true
        }
        entries += (try? await pages(limit: limit) { try await checkInsPage(user: user, after: $0) }) ?? []
        return IMDbWatchHistory(titles: Self.merged(entries), ratingsArePrivate: ratingsArePrivate)
    }

    /// One entry per title: its own rating, and the latest date of anything about it (an episode's too).
    static func merged(_ entries: [IMDbWatchedTitle]) -> [IMDbWatchedTitle] {
        var order: [String] = []
        var byID: [String: IMDbWatchedTitle] = [:]
        for entry in entries where !Self.notWatchable.contains(entry.kind ?? "") {
            guard let known = byID[entry.imdbID] else {
                order.append(entry.imdbID)
                byID[entry.imdbID] = entry
                continue
            }
            let date = [known.date, entry.date].compactMap { $0 }.max()
            byID[entry.imdbID] = IMDbWatchedTitle(imdbID: known.imdbID, title: known.title, kind: known.kind, year: known.year,
                                                  rating: known.rating ?? entry.rating, date: date)
        }
        return order.compactMap { byID[$0] }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }

    private static let notWatchable: Set<String> = ["videoGame", "musicVideo", "podcastSeries", "podcastEpisode", "tvEpisode"]

    private func pages(limit: Int, _ fetch: (String?) async throws -> (items: [IMDbWatchedTitle], next: String?))
        async throws -> [IMDbWatchedTitle] {
        var items: [IMDbWatchedTitle] = []
        var cursor: String?
        repeat {
            let page = try await fetch(cursor)
            items += page.items
            cursor = page.next
        } while cursor != nil && items.count < limit
        return items
    }

    private static let titleFields = "id titleText { text } titleType { id } releaseYear { year } "
        + "series { series { id titleText { text } titleType { id } releaseYear { year } } }"

    private func ratingsPage(user: String, after cursor: String?) async throws -> (items: [IMDbWatchedTitle], next: String?) {
        let query = "{ userRatings(first: 250, userId: \"\(user)\"\(Self.after(cursor))) { pageInfo { hasNextPage endCursor } "
            + "edges { node { title { \(Self.titleFields) } userRating { value date } } } } }"
        let response: RatingsResponse = try await post(query) { $0.data?.userRatings == nil && $0.retryable }
        guard let page = response.data?.userRatings else { throw IMDbWatchlistError.privateOrMissing }
        let items = (page.edges ?? []).compactMap { edge -> IMDbWatchedTitle? in
            guard let title = edge.node?.title else { return nil }
            return title.watched(rating: edge.node?.userRating?.value, date: Self.date(edge.node?.userRating?.date))
        }
        return (items, page.pageInfo?.hasNextPage == true ? page.pageInfo?.endCursor : nil)
    }

    private func checkInsPage(user: String, after cursor: String?) async throws -> (items: [IMDbWatchedTitle], next: String?) {
        let query = "{ list: predefinedList(classType: CHECK_INS, userId: \"\(user)\") { titleListItemSearch(first: 250"
            + "\(Self.after(cursor))) { pageInfo { hasNextPage endCursor } edges { node { createdDate } "
            + "listItem: title { \(Self.titleFields) } } } } }"
        let response: CheckInsResponse = try await post(query) { $0.data?.list == nil && $0.retryable }
        guard let page = response.data?.list?.titleListItemSearch else { throw IMDbWatchlistError.privateOrMissing }
        let items = (page.edges ?? []).compactMap { edge in
            edge.listItem?.watched(rating: nil, date: Self.date(edge.node?.createdDate))
        }
        return (items, page.pageInfo?.hasNextPage == true ? page.pageInfo?.endCursor : nil)
    }

    /// IMDb occasionally answers "try again" (SERVICE_UNAVAILABLE): once more before giving up.
    private func post<R: Decodable & Retryable>(_ query: String, retry: (R) -> Bool) async throws -> R {
        let request = try URLRequest.postJSON(endpoint, body: ["query": query], headers: Self.headers)
        let response = try await http.decode(R.self, request)
        guard retry(response) else { return response }
        try await Task.sleep(for: .seconds(1))
        return try await http.decode(R.self, request)
    }

    private static func after(_ cursor: String?) -> String {
        cursor.map { #", after: "\#($0.replacingOccurrences(of: "\"", with: ""))""# } ?? ""
    }

    private static func date(_ text: String?) -> Date? {
        guard let text else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text)
    }

    struct HistoryTitle: Decodable {
        struct Series: Decodable { let series: Response.Title? }
        let id: String
        let titleText: Response.Text?
        let titleType: Response.Kind?
        let releaseYear: Response.Year?
        let series: Series?

        /// An episode stands for its show, without the episode's rating.
        func watched(rating: Int?, date: Date?) -> IMDbWatchedTitle? {
            if let show = series?.series {
                guard let name = show.titleText?.text else { return nil }
                return IMDbWatchedTitle(imdbID: show.id, title: name, kind: show.titleType?.id, year: show.releaseYear?.year,
                                        rating: nil, date: date)
            }
            guard let name = titleText?.text else { return nil }
            return IMDbWatchedTitle(imdbID: id, title: name, kind: titleType?.id, year: releaseYear?.year, rating: rating, date: date)
        }
    }

    struct RatingsResponse: Decodable, Retryable {
        struct DataBody: Decodable { let userRatings: Page? }
        struct Page: Decodable { let pageInfo: Response.PageInfo?; let edges: [Edge]? }
        struct Edge: Decodable { let node: Node? }
        struct Node: Decodable { let title: HistoryTitle?; let userRating: UserRating? }
        struct UserRating: Decodable { let value: Int?; let date: String? }
        let data: DataBody?
        let errors: [Response.GraphError]?
    }

    struct CheckInsResponse: Decodable, Retryable {
        struct DataBody: Decodable { let list: List? }
        struct List: Decodable { let titleListItemSearch: Search? }
        struct Search: Decodable { let pageInfo: Response.PageInfo?; let edges: [Edge]? }
        struct Edge: Decodable { let node: Node?; let listItem: HistoryTitle? }
        struct Node: Decodable { let createdDate: String? }
        let data: DataBody?
        let errors: [Response.GraphError]?
    }
}

protocol Retryable {
    var errors: [IMDbWatchlistClient.Response.GraphError]? { get }
}

extension Retryable {
    var retryable: Bool { errors?.contains { $0.extensions?.isRetryable == true } == true }
}
