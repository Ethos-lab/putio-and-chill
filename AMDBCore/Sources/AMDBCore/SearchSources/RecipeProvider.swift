import Foundation

/// Searches one source the way its recipe says: JSON APIs and web pages. Knows no site of its own.
public struct RecipeProvider: SourceProvider {
    /// Answers bigger than this aren't read.
    public static let maxAnswerBytes = 5_000_000

    public let recipe: SourceRecipe
    private let http: HTTPRequester
    private let noRedirectHTTP: HTTPRequester

    public var id: String { recipe.id }

    /// `noRedirects`: a transport that doesn't follow redirects, for requests with `redirects: false`.
    public init(recipe: SourceRecipe, transport: any HTTPTransport, noRedirects: (any HTTPTransport)? = nil) {
        self.recipe = recipe
        self.http = HTTPRequester(service: recipe.id, transport: transport)
        self.noRedirectHTTP = HTTPRequester(service: recipe.id, transport: noRedirects ?? transport)
    }

    public func releases(for query: MediaQuery) async throws -> [Release] {
        guard recipe.kinds.contains(Self.kind(of: query)), !(recipe.needsIMDb && query.imdbID == nil),
              let request = recipe.requests.first(where: { $0.hasIMDb == nil || $0.hasIMDb == (query.imdbID != nil) })
        else { return [] }
        let requester = request.redirects ? http : noRedirectHTTP
        switch recipe.type {
        case .json: return try await json(query, request: request, requester: requester)
        case .html: return try await html(query, request: request, requester: requester)
        case .torznab: return []
        }
    }

    static func kind(of query: MediaQuery) -> SourceRecipe.QueryKind {
        switch query {
        case .movie: .movie
        case .episode: .episode
        case .season: .season
        case .text: .text
        }
    }

    // MARK: Requests

    /// The request with the search filled in, or nil when it uses a value this search doesn't have.
    static func urlRequest(_ recipe: RequestRecipe, values: [String: String]) -> URLRequest? {
        guard let address = RecipeTemplate(recipe.url).render(values, encode: RecipeTemplate.pathEncode),
              var components = URLComponents(string: address) else { return nil }
        if !recipe.query.isEmpty {
            var items = components.queryItems ?? []
            for key in recipe.query.keys.sorted() {
                guard let value = RecipeTemplate(recipe.query[key]!).render(values) else { return nil }
                items.append(URLQueryItem(name: key, value: value))
            }
            components.queryItems = items
        }
        guard let url = components.url else { return nil }
        var headers: [String: String] = [:]
        for (key, template) in recipe.headers {
            guard let value = RecipeTemplate(template).render(values) else { return nil }
            headers[key] = value
        }
        var request = URLRequest.get(url, headers: headers)
        request.httpMethod = recipe.method
        if let timeout = recipe.timeout { request.timeoutInterval = timeout }
        if let body = recipe.body {
            var missing = false
            let object = body.foundation { text in
                guard let filled = RecipeTemplate(text).render(values) else { missing = true; return text }
                return filled
            }
            guard !missing, let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .fragmentsAllowed])
            else { return nil }
            request.httpBody = data
            if headers["Content-Type"] == nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        }
        return request
    }

    private func fetch(_ request: URLRequest, _ requester: HTTPRequester) async throws -> Data {
        let data = try await requester.data(request)
        guard data.count <= Self.maxAnswerBytes else { throw AppError.tooLarge(service: recipe.id) }
        return data
    }

    // MARK: JSON

    private func json(_ query: MediaQuery, request: RequestRecipe, requester: HTTPRequester) async throws -> [Release] {
        var items: [JSONItem] = []
        let pages: [Int?] = recipe.pages.map { Array($0.from..<($0.from + max($0.max, 1))).map(Optional.some) } ?? [nil]
        for page in pages {
            guard let urlRequest = Self.urlRequest(request, values: RecipeTemplate.values(for: query, page: page)) else { return [] }
            let data = try await fetch(urlRequest, requester)
            let root: Any
            do {
                root = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            } catch {
                throw AppError.decoding(service: recipe.id, detail: String(describing: error))
            }
            let found = JSONPicker.items(root, path: recipe.results)
            items += found
            if let stop = recipe.pages?.stopBelow, found.count < stop { break }
        }
        return items.compactMap { item in
            let fields = Fields(
                string: { name in self.jsonString(item, name) },
                int: { name in self.jsonInt(item, name) },
                raw: { path in JSONPicker.string(item, path) })
            return release(fields, query: query, files: nil)
        }
    }

    private func jsonString(_ item: JSONItem, _ name: String) -> String? {
        guard let field = recipe.fields[name] else { return nil }
        if let template = field.template { return RecipeTemplate(template).render { JSONPicker.string(item, $0) } }
        return field.paths.lazy.compactMap { JSONPicker.string(item, $0) }.first
    }

    private func jsonInt(_ item: JSONItem, _ name: String) -> Int64? {
        guard let field = recipe.fields[name] else { return nil }
        if field.sizeText || field.template != nil { return jsonString(item, name).flatMap(Self.number(field)) }
        return field.paths.lazy.compactMap { JSONPicker.int64(item, $0) }.first
    }

    static func number(_ field: FieldRecipe) -> (String) -> Int64? {
        { text in field.sizeText ? TextTools.size(text) : Int64(text.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespaces)) }
    }

    // MARK: Web pages

    private func html(_ query: MediaQuery, request: RequestRecipe, requester: HTTPRequester) async throws -> [Release] {
        guard let rowsRecipe = recipe.rows,
              let urlRequest = Self.urlRequest(request, values: RecipeTemplate.values(for: query)) else { return [] }
        let page = String(decoding: try await fetch(urlRequest, requester), as: UTF8.self)
        let rows = page.components(separatedBy: rowsRecipe.split).dropFirst().map { HTMLRow(html: $0, recipe: recipe) }
        let candidates = rows.filter { $0.string("name").map { !$0.isEmpty } == true && accepts($0.fields, query: query) }

        var details: [String: Detail] = [:]
        if let detail = recipe.detail {
            let needed = candidates.filter { $0.string("infoHash").flatMap(Self.hash) == nil && $0.string("magnet") == nil }
                .sorted { ($0.int("seeders") ?? -1) > ($1.int("seeders") ?? -1) }
                .prefix(detail.limit).compactMap { $0.string("detail") }
            details = await fetchDetails(Array(needed), recipe: detail, headers: request.headers, requester: requester)
        }
        return candidates.compactMap { row in
            let found = row.string("detail").flatMap { details[$0] }
            var fields = row.fields
            if let hash = found?.hash, fields.string("infoHash").flatMap(Self.hash) == nil {
                let own = fields.string
                fields.string = { $0 == "infoHash" ? hash : own($0) }
            }
            return release(fields, query: query, files: found.map(\.files).flatMap { $0.isEmpty ? nil : $0 }, checked: true)
        }
    }

    struct Detail: Sendable { let hash: String; let files: [TorrentFile] }

    /// Detail path → its hash and files, `parallel` at a time. A page that fails or has no hash is left out.
    private func fetchDetails(_ paths: [String], recipe detail: DetailRecipe, headers: [String: String],
                              requester: HTTPRequester) async -> [String: Detail] {
        await withTaskGroup(of: (String, Detail?).self) { group in
            var queue = paths.makeIterator()
            let read: @Sendable (String) async -> Detail? = { path in
                await Self.readDetail(path, recipe: detail, headers: headers, requester: requester)
            }
            for _ in 0..<detail.parallel {
                guard let path = queue.next() else { break }
                group.addTask { (path, await read(path)) }
            }
            var found: [String: Detail] = [:]
            for await (path, result) in group {
                if let result { found[path] = result }
                if !Task.isCancelled, let next = queue.next() { group.addTask { (next, await read(next)) } }
            }
            return found
        }
    }

    private static func readDetail(_ path: String, recipe: DetailRecipe, headers: [String: String],
                                   requester: HTTPRequester) async -> Detail? {
        if let prefix = recipe.mustStartWith, !path.hasPrefix(prefix) { return nil }
        guard let address = RecipeTemplate(recipe.url).render(["detail": path]), let url = URL(string: address),
              url.scheme?.lowercased() == "https" else { return nil }
        var request = URLRequest.get(url, headers: headers)
        request.timeoutInterval = recipe.timeout
        guard let data = try? await requester.data(request), data.count <= maxAnswerBytes else { return nil }
        let html = String(decoding: data, as: UTF8.self)
        guard let hash = recipe.infoHash.lazy.compactMap({ TextTools.captures($0, in: html).first.flatMap { hashOrMagnet($0.count > 1 ? $0[1] : $0[0]) } }).first
        else { return nil }
        let files = recipe.files.map { rows in
            TextTools.captures(rows.regex, in: html).compactMap { row -> TorrentFile? in
                guard row.count > max(rows.name, rows.size) else { return nil }
                let name = TextTools.plainText(row[rows.name])
                guard !name.isEmpty, let size = TextTools.size(TextTools.plainText(row[rows.size])) else { return nil }
                return TorrentFile(name: name, sizeBytes: size)
            }
        } ?? []
        return Detail(hash: hash, files: files)
    }

    // MARK: Building releases

    /// How a result's fields are read, whatever the answer's format.
    struct Fields {
        var string: (String) -> String?
        var int: (String) -> Int64?
        /// A path or field that isn't one of the named fields (JSON paths; in web pages, the same as `string`).
        var raw: (String) -> String?

        func value(_ nameOrPath: String) -> String? { string(nameOrPath) ?? raw(nameOrPath) }
    }

    static func hash(_ text: String) -> String? { Magnet.normalize(text.trimmingCharacters(in: .whitespaces)) }

    static func hashOrMagnet(_ text: String) -> String? {
        let value = TextTools.decodeEntities(text)
        return value.lowercased().hasPrefix("magnet:") ? Magnet.infoHash(from: value) : hash(value)
    }

    /// The exclude rules and the match rule.
    private func accepts(_ fields: Fields, query: MediaQuery) -> Bool {
        for rule in recipe.exclude {
            switch rule {
            case let .equals(field, value):
                if fields.value(field)?.caseInsensitiveCompare(value) == .orderedSame { return false }
            case let .between(field, low, high):
                if let number = fields.int(field) ?? fields.value(field).flatMap({ Int64($0) }), (low...high).contains(number) { return false }
            case let .oneOf(field, values):
                if let value = fields.value(field), values.contains(value) { return false }
            }
        }
        return matches(fields, parsed: parsed(fields), query: query)
    }

    private func parsed(_ fields: Fields) -> ParsedRelease {
        var parsed = ReleaseNameParser.parse(fields.string("name") ?? "")
        if let recipe = recipe.parsed {
            if let path = recipe.title, let title = fields.value(path) { parsed.title = title }
            if let codec = recipe.codec {
                let value = fields.value(codec.field)?.lowercased()
                if let mapped = value.flatMap({ codec.map[$0] }) ?? codec.fallback { parsed.codec = mapped }
            }
        }
        return parsed
    }

    private func matches(_ fields: Fields, parsed: ParsedRelease, query: MediaQuery) -> Bool {
        switch recipe.match {
        case .none:
            return true
        case .name:
            return ReleaseRelevance.matches(parsed, query)
        case .episodeFields:
            let season = fields.int("season").map(Int.init) ?? parsed.season
            let episode = fields.int("episode").map(Int.init) ?? parsed.episode
            switch query {
            case let .episode(_, _, s, e): return season == s && episode == e
            case let .season(_, _, s): return season == s && (episode == 0 || episode == nil || parsed.isSeasonPack)
            case .movie: return false
            case .text: return true
            }
        case let .titleField(titlePath, yearPath, unlessIMDb):
            if unlessIMDb, query.imdbID != nil { return true }
            guard case let .movie(_, title, year) = query, let found = fields.value(titlePath) else { return false }
            if let year, let foundYear = yearPath.flatMap(fields.value).flatMap({ Int($0) }), abs(year - foundYear) > 1 { return false }
            return ReleaseRelevance.words(found).joined() == ReleaseRelevance.words(title).joined()
        }
    }

    /// The release, or nil when it has nothing put.io can fetch or the rules leave it out.
    private func release(_ fields: Fields, query: MediaQuery, files: [TorrentFile]?, checked: Bool = false) -> Release? {
        if !checked, !accepts(fields, query: query) { return nil }
        let name = fields.string("name") ?? ""
        let magnet = fields.string("magnet").flatMap { $0.isEmpty ? nil : $0 }
        let hash = fields.string("infoHash").flatMap(Self.hash) ?? magnet.flatMap(Magnet.infoHash(from:))
        let link: String
        if let magnet {
            link = magnet
        } else if let hash {
            link = Magnet.make(infoHash: hash, name: fields.string("magnetName") ?? name, trackers: recipe.trackers)
        } else if let direct = fields.string("link"), !direct.isEmpty {
            link = direct
        } else {
            return nil
        }
        let fileList = recipe.fileList.flatMap { list -> FileListSource? in
            let address = RecipeTemplate(list.url).render({ fields.value($0) },
                                                           encode: { $0.addingPercentEncoding(withAllowedCharacters: unreservedCharacters) ?? $0 })
            return address.flatMap(URL.init(string:)).map { FileListSource(url: $0, files: list.files, name: list.name, size: list.size) }
        }
        return Release(name: name, link: link, infoHash: hash, sizeBytes: fields.int("size"),
                       seeders: fields.int("seeders").map(Int.init), sources: [SourceTag(.direct, recipe.tag)],
                       parsed: parsed(fields), files: files, fileList: fileList)
    }
}

/// One result row of a web page, its fields read with the recipe's regexes (each read once).
final class HTMLRow {
    let html: String
    let recipe: SourceRecipe
    private var matches: [String: [String]?] = [:]

    init(html: String, recipe: SourceRecipe) {
        self.html = html
        self.recipe = recipe
    }

    var fields: RecipeProvider.Fields {
        RecipeProvider.Fields(string: { self.string($0) }, int: { self.int($0) }, raw: { self.string($0) })
    }

    func string(_ name: String) -> String? {
        guard let field = recipe.fields[name] else { return nil }
        if let template = field.template { return RecipeTemplate(template).render { self.string($0) } }
        guard let match = match(name), match.count > field.group else { return nil }
        if let unit = field.unitGroup, match.count > unit {
            return TextTools.bytes(match[field.group], unit: match[unit]).map(String.init)
        }
        return field.text ? TextTools.plainText(match[field.group]) : match[field.group]
    }

    func int(_ name: String) -> Int64? {
        guard let field = recipe.fields[name], let text = string(name) else { return nil }
        return RecipeProvider.number(field)(text)
    }

    /// The field's regex match (all groups), searched after the `after` field's match when there is one.
    private func match(_ name: String) -> [String]? {
        if let known = matches[name] { return known }
        var found: [String]?
        if let field = recipe.fields[name], let regex = field.regex {
            var text = html
            if let after = field.after, after != name {
                if let previous = match(after), let range = html.range(of: previous[0]) { text = String(html[range.upperBound...]) }
            }
            let all = TextTools.captures(regex, in: text)
            if field.firstWithText {
                let group = field.textGroup ?? field.group
                found = all.first { $0.count > group && !TextTools.plainText($0[group]).isEmpty }
            } else {
                found = all.first
            }
        }
        matches[name] = .some(found)
        return found
    }
}
