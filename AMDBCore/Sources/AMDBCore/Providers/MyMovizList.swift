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

    static func parse(_ html: String, kind: MediaKind = .movie) -> [LatestTitle] {
        let row = try! NSRegularExpression(pattern: #"<li\b[^>]*\bdata-feed-row\b"#)
        let ns = html as NSString
        let matches = row.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var titles: [LatestTitle] = []
        for (index, match) in matches.enumerated() {
            // A row ends at its </li> (rows hold no nested items), before the next row, and within 8000 characters.
            let next = index + 1 < matches.count ? matches[index + 1].range.location : ns.length
            let span = NSRange(location: match.range.location, length: min(8000, next - match.range.location))
            let close = ns.range(of: "</li>", range: span)
            let body = ns.substring(with: close.location == NSNotFound
                ? span : NSRange(location: span.location, length: close.location - span.location))
            guard let name = first(#"class="en-t"[^>]*>([^<]+)<"#, in: body) else { continue }
            let title = decodeEntities(name).trimmingCharacters(in: .whitespaces)
            guard !title.isEmpty else { continue }
            let year = first(#"class="en-y[^"]*"[^>]*>\s*\(?((?:19|20)\d{2})"#, in: body).flatMap(Int.init)
            let imdbID = body.range(of: #"tt\d{6,}"#, options: .regularExpression).map { String(body[$0]) }
            titles.append(LatestTitle(imdbID: imdbID, title: title, year: year, kind: kind, source: "MYMOVIZ"))
        }
        return titles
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
