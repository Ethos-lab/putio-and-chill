import Foundation

/// A title and how many people voted for it on TMDB: a measure of how well known it is.
public struct RankedTitle: Sendable, Hashable {
    public let item: CatalogItem
    public let votes: Int
    public init(item: CatalogItem, votes: Int) { self.item = item; self.votes = votes }
}

/// A TMDB keyword ("gore", "time loop").
public struct CatalogKeyword: Sendable, Hashable, Decodable {
    public let id: Int
    public let name: String
    public init(id: Int, name: String) { self.id = id; self.name = name }
}

/// What Ask Arcana needs from TMDB.
extension CatalogClient {
    private struct Ranked: Decodable {
        let title: RankedTitle
        private enum Key: String, CodingKey { case voteCount }
        init(from decoder: any Decoder) throws {
            title = RankedTitle(item: try CatalogItem(from: decoder),
                                votes: try decoder.container(keyedBy: Key.self).decodeIfPresent(Int.self, forKey: .voteCount) ?? 0)
        }
    }

    private func ranked(_ path: String, _ query: [(String, String)], kind: MediaKind) async throws -> [RankedTitle] {
        struct Page: Decodable { let results: [Ranked] }
        return try await http.decode(Page.self, request(path, query), decoder: .snakeCase).results
            .map { RankedTitle(item: $0.title.item.with(kind), votes: $0.title.votes) }
    }

    /// Titles matching the words, with their votes.
    public func rankedTitles(_ kind: MediaKind, matching title: String) async throws -> [RankedTitle] {
        try await ranked("search/\(kind.rawValue)", [("query", title), ("include_adult", "false")], kind: kind)
    }

    /// TMDB's recommendations for a title, a page at a time.
    public func rankedRecommendations(_ kind: MediaKind, id: Int, page: Int) async throws -> [RankedTitle] {
        try await ranked("\(kind.rawValue)/\(id)/recommendations", [("page", String(page))], kind: kind)
    }

    /// Keywords whose name matches the words, in TMDB's order.
    public func keywords(matching query: String) async throws -> [CatalogKeyword] {
        struct Page: Decodable { let results: [CatalogKeyword] }
        return try await http.decode(Page.self, request("search/keyword", [("query", query)]), decoder: .snakeCase).results
    }

    /// The keywords of one title.
    public func keywords(of kind: MediaKind, id: Int) async throws -> [CatalogKeyword] {
        struct Answer: Decodable { let keywords: [CatalogKeyword]?; let results: [CatalogKeyword]? }
        let answer = try await http.decode(Answer.self, request("\(kind.rawValue)/\(id)/keywords"), decoder: .snakeCase)
        return answer.keywords ?? answer.results ?? []
    }
}
