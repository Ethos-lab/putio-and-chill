import Foundation

/// A movie or show from a site's list of newest titles (MyMoviz), before it is matched to TMDB.
public struct LatestTitle: Sendable, Hashable, Codable {
    public let imdbID: String?
    public let title: String
    public let year: Int?
    public let kind: MediaKind
    public let source: String

    public init(imdbID: String?, title: String, year: Int?, kind: MediaKind, source: String) {
        self.imdbID = imdbID; self.title = title; self.year = year; self.kind = kind; self.source = source
    }

    /// Same title across lists: IMDb id when there is one, else title and year.
    public var mergeKey: String { imdbID ?? "\(title.lowercased())|\(year ?? 0)" }

    /// One list: duplicates dropped (first list wins), newest year first, undated titles after, otherwise in list
    /// order. Lists are interleaved so each list's top picks come before any list's tail.
    public static func combine(_ lists: [[LatestTitle]]) -> [LatestTitle] {
        var seen: Set<String> = []
        var merged: [LatestTitle] = []
        let longest = lists.map(\.count).max() ?? 0
        for index in 0..<longest {
            for list in lists where index < list.count {
                if seen.insert(list[index].mergeKey).inserted { merged.append(list[index]) }
            }
        }
        return merged.enumerated().sorted { a, b in
            switch (a.element.year, b.element.year) {
            case let (x?, y?) where x != y: return x > y
            case (nil, _?): return false
            case (_?, nil): return true
            default: return a.offset < b.offset
            }
        }.map(\.element)
    }
}

/// A list of newly released or updated movies or shows from another site (no account needed).
public protocol LatestTitlesSource: Sendable {
    var kind: MediaKind { get }
    func latestTitles() async throws -> [LatestTitle]
}

/// mymoviz.co "latest movies" / "latest TV shows": server-rendered HTML, newest first, 10 titles a page (`?p=2` for
/// the next). Each row carries the English title, "(year)" and the IMDb id in the poster's file name.
public struct MyMovizClient: LatestTitlesSource {
    public let kind: MediaKind
    private let http: HTTPRequester
    private let url: URL
    /// The app shows the newest 24.
    static let wanted = 24
    static let perPage = 10

    public init(kind: MediaKind, transport: any HTTPTransport) {
        self.kind = kind
        self.http = HTTPRequester(service: "mymoviz", transport: transport)
        self.url = URL(string: kind == .tv ? "https://mymoviz.co/tvshows/tv-latest" : "https://mymoviz.co/main/latest-movies")!
    }

    /// Pages until there are 24 titles. A first page with no titles is an error, so a changed layout keeps the row
    /// the app showed before instead of emptying it; a later page that fails keeps what the earlier pages gave.
    public func latestTitles() async throws -> [LatestTitle] {
        var titles: [LatestTitle] = []
        var page = 1
        while titles.count < Self.wanted {
            let found: [LatestTitle]
            do {
                found = Self.parse(String(decoding: try await http.data(request(page: page)), as: UTF8.self), kind: kind)
            } catch where page > 1 { break }
            if found.isEmpty, page == 1 { throw AppError.decoding(service: "mymoviz", detail: "no titles on the page") }
            titles += found
            if found.count < Self.perPage { break }
            page += 1
        }
        return Array(titles.prefix(Self.wanted))
    }

    private func request(page: Int) -> URLRequest {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)!
        if page > 1 { components.queryItems = [URLQueryItem(name: "p", value: String(page))] }
        return .get(components.url!, headers: ["Accept": "text/html", "Accept-Language": "en"])
    }

    /// How a page was read: its current rows, the older cards, or (for a layout the app doesn't know) the item links.
    enum Layout: String, Sendable { case rows, cards, links }

    static func parse(_ html: String, kind: MediaKind = .movie) -> [LatestTitle] { read(html, kind: kind).titles }

    /// The page's titles by the first reading that finds any. The rows and cards are MyMoviz's layouts since 2025; the
    /// item links (`/movies/<id>/<slug>`) have outlived both, so a new layout still gives titles until it's taught here.
    static func read(_ html: String, kind: MediaKind) -> (titles: [LatestTitle], layout: Layout) {
        let readings: [(Layout, (String, MediaKind) -> [LatestTitle])] = [(.rows, rows), (.cards, cards), (.links, links)]
        for (layout, reading) in readings {
            let titles = reading(html, kind)
            if !titles.isEmpty { return (titles, layout) }
        }
        return ([], .links)
    }

    /// Since December 2026: `<li … data-feed-row>` rows with `en-t` (title) and `en-y` ("(2026)").
    private static func rows(_ html: String, kind: MediaKind) -> [LatestTitle] {
        blocks(of: #"<li\b[^>]*\bdata-feed-row\b"#, in: html, endingAt: "</li>", maxLength: 8000).compactMap { body in
            guard let name = first(#"class="en-t"[^>]*>([^<]+)<"#, in: body) else { return nil }
            let year = first(#"class="en-y[^"]*"[^>]*>\s*\(?((?:19|20)\d{2})"#, in: body).flatMap(Int.init)
            return title(name, year: year, body: body, kind: kind)
        }
    }

    /// Until December 2026: `<a class="mv-card" title="Title 2024">` cards.
    private static func cards(_ html: String, kind: MediaKind) -> [LatestTitle] {
        blocks(of: #"<a class="mv-card""#, in: html, endingAt: nil, maxLength: 1500).compactMap { body in
            guard let label = first(#"^<a class="mv-card"[^>]*\btitle="([^"]+)""#, in: body) else { return nil }
            let (name, year) = splitYear(decodeEntities(label))
            return title(name, year: year, body: body, kind: kind)
        }
    }

    /// Any layout: links to this list's kind of item page, in page order, one title per item id, the first ten only
    /// (the list comes first on the page; later sections are other lists). Title and year come from the link's slug.
    private static func links(_ html: String, kind: MediaKind) -> [LatestTitle] {
        let section = kind == .tv ? "tvshows" : "movies"
        let link = try! NSRegularExpression(pattern: #"href="(?:https?://[^/"]*)?/\#(section)/(\d+)/([a-z0-9-]+)""#)
        let ns = html as NSString
        var items: [(start: Int, slug: String)] = []
        var seen: Set<String> = []
        for match in link.matches(in: html, range: NSRange(location: 0, length: ns.length)) {
            guard seen.insert(ns.substring(with: match.range(at: 1))).inserted else { continue }
            items.append((match.range.location, ns.substring(with: match.range(at: 2))))
            if items.count == perPage { break }
        }
        return items.enumerated().compactMap { index, item in
            let end = index + 1 < items.count ? items[index + 1].start : ns.length
            let body = ns.substring(with: NSRange(location: item.start, length: min(4000, end - item.start)))
            let (words, year) = splitYear(item.slug.replacingOccurrences(of: "-", with: " "))
            let name = words.split(separator: " ").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
            return title(name, year: year, body: body, kind: kind)
        }
    }

    private static func title(_ name: String, year: Int?, body: String, kind: MediaKind) -> LatestTitle? {
        let name = decodeEntities(name).trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return nil }
        let imdbID = body.range(of: #"tt\d{6,}"#, options: .regularExpression).map { String(body[$0]) }
        return LatestTitle(imdbID: imdbID, title: name, year: year, kind: kind, source: "MYMOVIZ")
    }

    /// Each match of `start` to just before the next one, cut at `end` if given and at `maxLength` characters.
    private static func blocks(of start: String, in html: String, endingAt end: String?, maxLength: Int) -> [String] {
        let regex = try! NSRegularExpression(pattern: start)
        let ns = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        return matches.enumerated().map { index, match in
            let next = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
            var span = NSRange(location: match.range.location, length: min(maxLength, next - match.range.location))
            if let end {
                let close = ns.range(of: end, range: span)
                if close.location != NSNotFound { span.length = close.location - span.location }
            }
            return ns.substring(with: span)
        }
    }

    /// "Unit 23 Reloaded 2024" → ("Unit 23 Reloaded", 2024).
    static func splitYear(_ label: String) -> (String, Int?) {
        let label = label.trimmingCharacters(in: .whitespaces)
        guard let range = label.range(of: #"\s(19|20)\d{2}$"#, options: .regularExpression) else { return (label, nil) }
        return (String(label[..<range.lowerBound]), Int(label[range].trimmingCharacters(in: .whitespaces)))
    }

    /// The first capture group of `pattern` in `text`.
    private static func first(_ pattern: String, in text: String) -> String? {
        let regex = try! NSRegularExpression(pattern: pattern)
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.range(at: 1).location != NSNotFound else { return nil }
        return ns.substring(with: match.range(at: 1))
    }

    static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&#039;", with: "'")
            .replacingOccurrences(of: "&#39;", with: "'").replacingOccurrences(of: "&quot;", with: "\"")
    }
}
