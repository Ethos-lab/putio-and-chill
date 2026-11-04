import Foundation

/// Text with `{variable}` or `{variable|transform|…}` in it. Transforms: `keywords` (punctuation out), `upper`,
/// `default:<text>`. A variable that's missing or empty, without a default, makes the whole text missing.
public struct RecipeTemplate: Sendable, Equatable {
    public let text: String

    public init(_ text: String) { self.text = text }

    /// `encode` is applied to each filled-in value (not to the template's own text).
    public func render(_ lookup: (String) -> String?, encode: ((String) -> String)? = nil) -> String? {
        var out = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "{") {
            out += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}") else { out += rest[open...]; return out }
            let parts = rest[rest.index(after: open)..<close].split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            var value = lookup(parts[0].trimmingCharacters(in: .whitespaces)).flatMap { $0.isEmpty ? nil : $0 }
            for transform in parts.dropFirst() {
                if transform.hasPrefix("default:") {
                    if value == nil { value = String(transform.dropFirst("default:".count)) }
                } else if transform == "keywords" {
                    value = value.map(TextTools.keywords)
                } else if transform == "upper" {
                    value = value?.uppercased()
                } else if transform == "lower" {
                    value = value?.lowercased()
                }
            }
            guard let value else { return nil }
            out += encode?(value) ?? value
            rest = rest[rest.index(after: close)...]
        }
        return out + rest
    }

    public func render(_ values: [String: String], encode: ((String) -> String)? = nil) -> String? {
        render({ values[$0] }, encode: encode)
    }

    /// The search's values: `query`, `title`, `imdb`, `imdbDigits`, `year`, `season`, `episode`, `page`.
    public static func values(for query: MediaQuery, page: Int? = nil) -> [String: String] {
        var values = ["query": query.searchText]
        if let title = query.title { values["title"] = MediaQuery.searchTitle(title) }
        if let imdb = query.imdbID {
            values["imdb"] = imdb
            values["imdbDigits"] = imdb.hasPrefix("tt") ? String(imdb.dropFirst(2)) : imdb
        }
        switch query {
        case let .movie(_, _, year): if let year { values["year"] = String(year) }
        case let .episode(_, _, season, episode): values["season"] = String(season); values["episode"] = String(episode)
        case let .season(_, _, season): values["season"] = String(season)
        case .text: break
        }
        if let page { values["page"] = String(page) }
        return values
    }

    /// For values going into a URL's path: spaces and other unsafe characters escaped, "/" and ":" kept.
    public static func pathEncode(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? value
    }
}
