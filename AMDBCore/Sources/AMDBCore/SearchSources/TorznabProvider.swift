import Foundation

/// A Prowlarr or Jackett server (the Torznab API): movies by IMDb id, episodes by IMDb id, season and episode, other
/// searches by text. Results without a magnet link or info-hash are left out: their download link is on the user's
/// server, which put.io can't reach.
public struct TorznabProvider: SourceProvider {
    public let recipe: SourceRecipe
    private let http: HTTPRequester

    public var id: String { recipe.id }

    public init(recipe: SourceRecipe, transport: any HTTPTransport) {
        self.recipe = recipe
        self.http = HTTPRequester(service: recipe.name, transport: transport)
    }

    public func releases(for query: MediaQuery) async throws -> [Release] {
        guard let server = recipe.torznab, recipe.kinds.contains(RecipeProvider.kind(of: query)),
              !(recipe.needsIMDb && query.imdbID == nil), let url = Self.url(server, query: query) else { return [] }
        let data = try await http.data(.get(url, headers: ["Accept": "application/rss+xml, application/xml"]))
        guard data.count <= RecipeProvider.maxAnswerBytes else { throw AppError.tooLarge(service: recipe.name) }
        let answer = TorznabAnswer(data)
        if let error = answer.error { throw AppError.transport("\(recipe.name): \(error)") }
        return answer.items.compactMap { item -> Release? in
            guard let name = item.title, !name.isEmpty else { return nil }
            let magnet = item.attributes["magneturl"] ?? [item.link, item.enclosure].compactMap { $0 }.first { $0.lowercased().hasPrefix("magnet:") }
            guard let hash = item.attributes["infohash"].flatMap(Magnet.normalize) ?? magnet.flatMap(Magnet.infoHash(from:)) else { return nil }
            let parsed = ReleaseNameParser.parse(name)
            guard ReleaseRelevance.matches(parsed, query) else { return nil }
            let size = item.size ?? item.attributes["size"].flatMap { Int64($0) }
            return Release(name: name, link: magnet ?? Magnet.make(infoHash: hash, name: name, trackers: recipe.trackers), infoHash: hash, sizeBytes: size,
                           seeders: item.attributes["seeders"].flatMap { Int($0) }, sources: [SourceTag(.direct, recipe.tag)],
                           parsed: parsed)
        }
    }

    static func url(_ server: TorznabRecipe, query: MediaQuery) -> URL? {
        guard var components = URLComponents(string: server.url) else { return nil }
        var items: [URLQueryItem] = []
        if let key = server.apiKey { items.append(URLQueryItem(name: "apikey", value: key)) }
        let digits = query.imdbID.map { $0.hasPrefix("tt") ? String($0.dropFirst(2)) : $0 }
        func categories(_ list: [Int]) {
            if !list.isEmpty { items.append(URLQueryItem(name: "cat", value: list.map(String.init).joined(separator: ","))) }
        }
        func tv(title: String, season: Int, episode: Int?) {
            items.append(URLQueryItem(name: "t", value: "tvsearch"))
            if let digits {
                items.append(URLQueryItem(name: "imdbid", value: digits))
            } else {
                items.append(URLQueryItem(name: "q", value: MediaQuery.searchTitle(title)))
            }
            items.append(URLQueryItem(name: "season", value: String(season)))
            if let episode { items.append(URLQueryItem(name: "ep", value: String(episode))) }
            categories(server.tvCategories)
        }
        switch query {
        case let .movie(_, title, year):
            items.append(URLQueryItem(name: "t", value: "movie"))
            if let digits {
                items.append(URLQueryItem(name: "imdbid", value: digits))
            } else {
                items.append(URLQueryItem(name: "q", value: MediaQuery.searchTitle(title)))
                if let year { items.append(URLQueryItem(name: "year", value: String(year))) }
            }
            categories(server.movieCategories)
        case let .episode(_, title, season, episode):
            tv(title: title, season: season, episode: episode)
        case let .season(_, title, season):
            tv(title: title, season: season, episode: nil)
        case .text(let text):
            items.append(URLQueryItem(name: "t", value: "search"))
            items.append(URLQueryItem(name: "q", value: text))
        }
        components.queryItems = (components.queryItems ?? []) + items
        return components.url
    }
}

/// A Torznab RSS answer: its items, or the server's error.
struct TorznabAnswer {
    struct Item {
        var title: String?
        var link: String?
        var enclosure: String?
        var size: Int64?
        var attributes: [String: String] = [:]
    }

    var items: [Item] = []
    var error: String?

    init(_ data: Data) {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.delegate = reader
        parser.shouldProcessNamespaces = false
        if !parser.parse(), reader.items.isEmpty, reader.error == nil {
            error = "the answer isn't a Torznab feed"
        }
        items = reader.items
        error = reader.error ?? error
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var items: [Item] = []
        var error: String?
        private var current: Item?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes: [String: String] = [:]) {
            text = ""
            switch name {
            case "error":
                error = attributes["description"] ?? "error \(attributes["code"] ?? "")"
            case "item":
                current = Item()
            case "enclosure":
                current?.enclosure = attributes["url"]
            case "torznab:attr", "newznab:attr":
                if let key = attributes["name"]?.lowercased(), let value = attributes["value"] { current?.attributes[key] = value }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "item": if let current { items.append(current) }; current = nil
            case "title": current?.title = value
            case "link": current?.link = value
            case "size": current?.size = Int64(value)
            default: break
            }
            text = ""
        }
    }
}
