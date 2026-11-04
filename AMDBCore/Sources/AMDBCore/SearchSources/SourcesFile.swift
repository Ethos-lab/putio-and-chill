import Foundation

/// The user's search sources: recipes read from `search-sources.json` in their put.io. The app has no sources of its
/// own; every site, its address and how to read its answers come from this file.
public struct SourcesFile: Sendable, Equatable {
    public static let fileName = "search-sources.json"
    public static let maxSources = 30

    public var sources: [SourceRecipe]
    /// Recipes that were left out, and why.
    public var problems: [SourceProblem]

    public init(sources: [SourceRecipe], problems: [SourceProblem] = []) {
        self.sources = sources
        self.problems = problems
    }

    /// Reads the file. A broken file throws; a broken recipe is left out and listed in `problems`.
    public static func decode(_ data: Data) throws(SourcesFileError) -> SourcesFile {
        let root: Any
        do {
            root = try JSONSerialization.jsonObject(with: data)
        } catch {
            throw .notJSON(line: Self.line(of: error as NSError, in: data))
        }
        guard let object = root as? [String: Any] else { throw .notAnObject }
        let version = (object["version"] as? NSNumber)?.intValue
        guard version == 1 else { throw .wrongVersion(version) }
        if let extra = object.keys.first(where: { !["version", "sources", "trackers"].contains($0) }) {
            throw .unknownKey(extra)
        }
        guard let list = object["sources"] as? [Any] else { throw .noSources }
        var trackers: [String] = []
        if let value = object["trackers"] {
            guard let list = value as? [String] else { throw .badTrackers }
            trackers = list.filter { tracker in ["udp://", "http://", "https://", "wss://"].contains { tracker.lowercased().hasPrefix($0) } }
            guard trackers.count == list.count else { throw .badTrackers }
        }

        var file = SourcesFile(sources: [])
        for (index, element) in list.enumerated() {
            let fallbackID = (element as? [String: Any])?["id"] as? String
            do {
                var recipe = try SourceRecipe(reading: Reader(element, at: "source \(index + 1)"))
                recipe.trackers = trackers
                if file.sources.contains(where: { $0.id == recipe.id }) {
                    file.problems.append(SourceProblem(sourceID: recipe.id, message: "Another source already uses the id “\(recipe.id)”."))
                } else if file.sources.count >= maxSources {
                    file.problems.append(SourceProblem(sourceID: recipe.id, message: "Only \(maxSources) sources can be used."))
                } else {
                    file.sources.append(recipe)
                }
            } catch {
                file.problems.append(SourceProblem(sourceID: fallbackID, message: error.message))
            }
        }
        return file
    }

    private static func line(of error: NSError, in data: Data) -> Int? {
        guard let index = error.userInfo["NSJSONSerializationErrorIndex"] as? Int else { return nil }
        return data.prefix(index).reduce(1) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
    }
}

public enum SourcesFileError: Error, Equatable, Sendable {
    case notJSON(line: Int?)
    case notAnObject
    case wrongVersion(Int?)
    case unknownKey(String)
    case noSources
    case badTrackers

    public var message: String {
        switch self {
        case let .notJSON(line): "\(SourcesFile.fileName) isn't valid JSON" + (line.map { " (line \($0))." } ?? ".")
        case .notAnObject: "\(SourcesFile.fileName) should start with { \"version\": 1, \"sources\": [ … ] }."
        case let .wrongVersion(version): "\(SourcesFile.fileName) has version \(version.map(String.init) ?? "missing"); this app reads version 1."
        case let .unknownKey(key): "\(SourcesFile.fileName) has an unknown key “\(key)”."
        case .noSources: "\(SourcesFile.fileName) has no \"sources\" list."
        case .badTrackers: "\"trackers\" in \(SourcesFile.fileName) should be a list of udp://, http://, https:// or wss:// addresses."
        }
    }
}

public struct SourceProblem: Sendable, Equatable {
    public var sourceID: String?
    public var message: String
    public init(sourceID: String?, message: String) { self.sourceID = sourceID; self.message = message }
}

/// One search source: where to ask and how to read the answer.
public struct SourceRecipe: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable { case json, html, torznab }
    public enum QueryKind: String, Sendable, CaseIterable { case movie, episode, season, text }

    public var id: String
    /// Shown in Settings.
    public var name: String
    /// The short tag shown on each version.
    public var tag: String
    public var type: Kind
    /// Which searches it answers.
    public var kinds: Set<QueryKind>
    /// Skip searches for titles without an IMDb id.
    public var needsIMDb: Bool
    /// The first one whose `hasIMDb` fits the search is used.
    public var requests: [RequestRecipe]
    public var pages: PagesRecipe?
    /// JSON: the path to the list of results (nil: the answer is the list).
    public var results: String?
    /// HTML: where each result row starts.
    public var rows: RowsRecipe?
    public var fields: [String: FieldRecipe]
    public var exclude: [ExcludeRule]
    public var match: MatchRule
    public var parsed: ParsedRecipe?
    public var fileList: FileListRecipe?
    public var detail: DetailRecipe?
    public var torznab: TorznabRecipe?
    /// Trackers added to magnet links built from an info-hash (the file's "trackers" list).
    public var trackers: [String] = []

    /// The field names a recipe can fill.
    public static let fieldNames: Set<String> = ["name", "magnetName", "infoHash", "magnet", "link", "size", "seeders",
                                                 "leechers", "season", "episode", "category", "id", "detail", "title", "year"]
}

public struct RequestRecipe: Sendable, Equatable {
    public var method: String
    public var url: String
    public var query: [String: String]
    public var body: JSONValue?
    public var headers: [String: String]
    public var timeout: Double?
    /// false: a redirect is an error instead of being followed.
    public var redirects: Bool
    /// Only for searches with (true) or without (false) an IMDb id.
    public var hasIMDb: Bool?
}

public struct PagesRecipe: Sendable, Equatable {
    /// The template variable `{page}` counts from here.
    public var from: Int
    public var max: Int
    /// Stop when a page has fewer results than this.
    public var stopBelow: Int?
}

public struct RowsRecipe: Sendable, Equatable {
    public var split: String
}

/// How to get one value from a result: JSON paths (tried in order) or a template; or, in a web page, a regex.
public struct FieldRecipe: Sendable, Equatable {
    public var paths: [String] = []
    public var template: String?
    public var regex: String?
    public var group = 1
    /// `firstWithText`: the group that has to have text (default: `group`).
    public var textGroup: Int?
    /// A size: the group with the unit ("GB").
    public var unitGroup: Int?
    /// Tags removed, entities decoded, whitespace collapsed.
    public var text = false
    /// The first match whose text isn't empty, not just the first match.
    public var firstWithText = false
    /// Search only after this other field's match.
    public var after: String?
    /// The value is a size in words ("3.1 GB"), not bytes.
    public var sizeText = false
}

public enum ExcludeRule: Sendable, Equatable {
    case equals(field: String, value: String)
    case between(field: String, low: Int64, high: Int64)
    case oneOf(field: String, values: Set<String>)
}

public enum MatchRule: Sendable, Equatable {
    /// The release name is parsed and has to be what was searched for.
    case name
    /// The `season` and `episode` fields (else the parsed name) have to be the ones searched for.
    case episodeFields
    /// The `title` field (and `year`, ±1) have to be the movie's. `unlessIMDb`: not checked when searched by IMDb id.
    case titleField(title: String, year: String?, unlessIMDb: Bool)
    case none
}

public struct ParsedRecipe: Sendable, Equatable {
    /// A path or field for the title, instead of the one in the name.
    public var title: String?
    public var codec: CodecRecipe?
}

public struct CodecRecipe: Sendable, Equatable {
    public var field: String
    /// Lowercased value → codec.
    public var map: [String: String]
    public var fallback: String?
}

/// Where a release's file list can be read later, and how.
public struct FileListRecipe: Sendable, Equatable {
    public var url: String
    public var files: String?
    public var name: String
    public var size: String
}

/// A follow-up page for results without an info-hash.
public struct DetailRecipe: Sendable, Equatable {
    public var url: String
    public var mustStartWith: String?
    public var limit: Int
    public var parallel: Int
    public var timeout: Double
    /// Tried in order; group 1 is a hash or a magnet link.
    public var infoHash: [String]
    public var files: FileRowsRecipe?
}

public struct FileRowsRecipe: Sendable, Equatable {
    public var regex: String
    public var name: Int
    public var size: Int
}

public struct TorznabRecipe: Sendable, Equatable {
    public var url: String
    public var apiKey: String?
    public var movieCategories: [Int]
    public var tvCategories: [Int]
}

/// A JSON value kept as written (a POST body with templates in its strings).
public indirect enum JSONValue: Sendable, Equatable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null
    case array([JSONValue])
    case object([String: JSONValue])

    init(_ any: Any) {
        switch any {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID(): self = .bool(number.boolValue)
        case let number as NSNumber: self = .number(number.doubleValue)
        case let text as String: self = .string(text)
        case let list as [Any]: self = .array(list.map(JSONValue.init))
        case let object as [String: Any]: self = .object(object.mapValues(JSONValue.init))
        default: self = .null
        }
    }

    /// Foundation objects for `JSONSerialization`, with `transform` applied to every string.
    func foundation(_ transform: (String) -> String) -> Any {
        switch self {
        case let .string(text): transform(text)
        case let .number(number): number.rounded() == number && abs(number) < 1e15 ? NSNumber(value: Int64(number)) : NSNumber(value: number)
        case let .bool(flag): NSNumber(value: flag)
        case .null: NSNull()
        case let .array(list): list.map { $0.foundation(transform) }
        case let .object(object): object.mapValues { $0.foundation(transform) }
        }
    }
}

// MARK: Reading

struct RecipeError: Error { let message: String }

/// A JSON object being read: remembers which keys were used, so a misspelled one is reported instead of ignored.
final class Reader {
    let object: [String: Any]
    let place: String
    private var used: Set<String> = []

    init(_ any: Any, at place: String) throws(RecipeError) {
        guard let object = any as? [String: Any] else { throw RecipeError(message: "\(place) should be an object { … }.") }
        self.object = object
        self.place = place
    }

    func has(_ key: String) -> Bool { object[key] != nil && !(object[key] is NSNull) }

    func value(_ key: String) -> Any? {
        used.insert(key)
        guard let value = object[key], !(value is NSNull) else { return nil }
        return value
    }

    func string(_ key: String) throws(RecipeError) -> String? {
        guard let value = value(key) else { return nil }
        guard let text = value as? String else { throw RecipeError(message: "“\(key)” in \(place) should be text.") }
        return text
    }

    func required(_ key: String) throws(RecipeError) -> String {
        guard let text = try string(key), !text.isEmpty else { throw RecipeError(message: "\(place) needs “\(key)”.") }
        return text
    }

    func int(_ key: String) throws(RecipeError) -> Int? {
        guard let value = value(key) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            throw RecipeError(message: "“\(key)” in \(place) should be a number.")
        }
        return number.intValue
    }

    func double(_ key: String) throws(RecipeError) -> Double? {
        guard let value = value(key) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else {
            throw RecipeError(message: "“\(key)” in \(place) should be a number.")
        }
        return number.doubleValue
    }

    func bool(_ key: String) throws(RecipeError) -> Bool? {
        guard let value = value(key) else { return nil }
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
            throw RecipeError(message: "“\(key)” in \(place) should be true or false.")
        }
        return number.boolValue
    }

    func strings(_ key: String) throws(RecipeError) -> [String]? {
        guard let value = value(key) else { return nil }
        if let text = value as? String { return [text] }
        guard let list = value as? [Any], let texts = list as? [String] else {
            throw RecipeError(message: "“\(key)” in \(place) should be a list of text.")
        }
        return texts
    }

    func ints(_ key: String) throws(RecipeError) -> [Int]? {
        guard let value = value(key) else { return nil }
        guard let list = value as? [NSNumber] else { throw RecipeError(message: "“\(key)” in \(place) should be a list of numbers.") }
        return list.map(\.intValue)
    }

    func dictionary(_ key: String) throws(RecipeError) -> [String: String]? {
        guard let value = value(key) else { return nil }
        guard let object = value as? [String: Any] else { throw RecipeError(message: "“\(key)” in \(place) should be an object { … }.") }
        var result: [String: String] = [:]
        for (name, element) in object {
            if let text = element as? String {
                result[name] = text
            } else if let number = element as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
                result[name] = number.stringValue
            } else {
                throw RecipeError(message: "“\(name)” in \(key) of \(place) should be text.")
            }
        }
        return result
    }

    func child(_ key: String) throws(RecipeError) -> Reader? {
        guard let value = value(key) else { return nil }
        return try Reader(value, at: "\(key) of \(place)")
    }

    /// Fails on any key that wasn't read.
    func finish() throws(RecipeError) {
        if let unknown = object.keys.sorted().first(where: { !used.contains($0) }) {
            throw RecipeError(message: "Unknown key “\(unknown)” in \(place).")
        }
    }
}

func requireHTTPS(_ url: String, in place: String) throws(RecipeError) {
    guard url.lowercased().hasPrefix("https://") else {
        throw RecipeError(message: "Addresses have to start with https:// (\(place)).")
    }
}

extension SourceRecipe {
    init(reading r: Reader) throws(RecipeError) {
        id = try r.required("id")
        let place = "source “\(id)”"
        let reader = try Reader(r.object, at: place)
        _ = reader.value("id")
        name = try reader.required("name")
        tag = try reader.string("tag") ?? name
        let typeName = try reader.required("type")
        guard let kind = Kind(rawValue: typeName) else {
            throw RecipeError(message: "“type” of \(place) should be json, html or torznab.")
        }
        type = kind
        if let names = try reader.strings("kinds") {
            var found: Set<QueryKind> = []
            for name in names {
                guard let kind = QueryKind(rawValue: name) else {
                    throw RecipeError(message: "“kinds” of \(place) can only have movie, episode, season and text.")
                }
                found.insert(kind)
            }
            kinds = found
        } else {
            kinds = Set(QueryKind.allCases)
        }
        needsIMDb = try reader.bool("needsIMDb") ?? false

        requests = []
        if let value = reader.value("request") {
            let list = (value as? [Any]) ?? [value]
            for (index, element) in list.enumerated() {
                let label = list.count > 1 ? "request \(index + 1) of \(place)" : "request of \(place)"
                requests.append(try RequestRecipe(reading: Reader(element, at: label)))
            }
        }
        pages = try reader.child("pages").map { p throws(RecipeError) in
            let pages = PagesRecipe(from: try p.int("from") ?? 1, max: try p.int("max") ?? 1, stopBelow: try p.int("stopBelow"))
            try p.finish()
            return pages
        }
        results = try reader.string("results")
        rows = try reader.child("rows").map { p throws(RecipeError) in
            let rows = RowsRecipe(split: try p.required("split"))
            try p.finish()
            return rows
        }

        fields = [:]
        if let value = reader.value("fields") {
            let object = try Reader(value, at: "fields of \(place)")
            for key in object.object.keys.sorted() {
                guard Self.fieldNames.contains(key) else {
                    throw RecipeError(message: "Unknown field “\(key)” in \(place).")
                }
                fields[key] = try FieldRecipe(reading: object.value(key) as Any, at: "field “\(key)” of \(place)")
            }
        }

        exclude = []
        if let value = reader.value("exclude") {
            guard let list = value as? [Any] else { throw RecipeError(message: "“exclude” of \(place) should be a list.") }
            for element in list {
                let rule = try Reader(element, at: "exclude of \(place)")
                let field = try rule.required("field")
                if let low = try rule.ints("between") {
                    guard low.count == 2 else { throw RecipeError(message: "“between” in exclude of \(place) needs two numbers.") }
                    exclude.append(.between(field: field, low: Int64(low[0]), high: Int64(low[1])))
                } else if let values = try rule.strings("in") {
                    exclude.append(.oneOf(field: field, values: Set(values)))
                } else if let value = try rule.string("equals") {
                    exclude.append(.equals(field: field, value: value))
                } else {
                    throw RecipeError(message: "Each exclude in \(place) needs “equals”, “between” or “in”.")
                }
                try rule.finish()
            }
        }

        if let value = reader.value("match") {
            if let mode = value as? String {
                match = try Self.match(mode, title: nil, year: nil, unlessIMDb: false, place: place)
            } else {
                let m = try Reader(value, at: "match of \(place)")
                match = try Self.match(try m.required("mode"), title: try m.string("title"), year: try m.string("year"),
                                       unlessIMDb: try m.bool("unlessIMDb") ?? false, place: place)
                try m.finish()
            }
        } else {
            match = .name
        }

        parsed = try reader.child("parsed").map { p throws(RecipeError) in
            let codec = try p.child("codec").map { c throws(RecipeError) in
                let codec = CodecRecipe(field: try c.required("field"),
                                        map: Dictionary(uniqueKeysWithValues: (try c.dictionary("map") ?? [:]).map { ($0.key.lowercased(), $0.value) }),
                                        fallback: try c.string("default"))
                try c.finish()
                return codec
            }
            let parsed = ParsedRecipe(title: try p.string("title"), codec: codec)
            try p.finish()
            return parsed
        }
        fileList = try reader.child("fileList").map { f throws(RecipeError) in
            let list = FileListRecipe(url: try f.required("url"), files: try f.string("files"),
                                      name: try f.required("name"), size: try f.required("size"))
            try requireHTTPS(list.url, in: f.place)
            try f.finish()
            return list
        }
        detail = try reader.child("detail").map { d throws(RecipeError) in
            let files = try d.child("files").map { f throws(RecipeError) in
                let files = FileRowsRecipe(regex: try f.required("regex"), name: try f.int("name") ?? 1, size: try f.int("size") ?? 2)
                try f.finish()
                return files
            }
            let detail = DetailRecipe(url: try d.required("url"), mustStartWith: try d.string("mustStartWith"),
                                      limit: try d.int("limit") ?? 8, parallel: max(try d.int("parallel") ?? 4, 1),
                                      timeout: try d.double("timeout") ?? 5, infoHash: try d.strings("infoHash") ?? [],
                                      files: files)
            try requireHTTPS(detail.url, in: d.place)
            try d.finish()
            return detail
        }
        torznab = try reader.child("torznab").map { t throws(RecipeError) in
            let categories = try t.child("categories")
            let movie = try categories?.ints("movie") ?? [2000]
            let tv = try categories?.ints("tv") ?? [5000]
            try categories?.finish()
            let recipe = TorznabRecipe(url: try t.required("url"), apiKey: try t.string("apiKey"), movieCategories: movie, tvCategories: tv)
            try requireHTTPS(recipe.url, in: t.place)
            try t.finish()
            return recipe
        }
        try reader.finish()

        switch type {
        case .json:
            guard !requests.isEmpty else { throw RecipeError(message: "\(place) needs a “request”.") }
        case .html:
            guard !requests.isEmpty else { throw RecipeError(message: "\(place) needs a “request”.") }
            guard rows != nil else { throw RecipeError(message: "\(place) needs “rows”, where each result starts.") }
        case .torznab:
            guard torznab != nil else { throw RecipeError(message: "\(place) needs “torznab” with the server's url.") }
        }
        if type != .torznab, fields["name"] == nil {
            throw RecipeError(message: "\(place) needs a “name” field.")
        }
        for regex in fields.values.compactMap(\.regex) + (detail?.infoHash ?? []) + [detail?.files?.regex].compactMap({ $0 }) {
            guard (try? NSRegularExpression(pattern: regex)) != nil else {
                throw RecipeError(message: "A regex in \(place) can't be read: \(regex)")
            }
        }
    }

    private static func match(_ mode: String, title: String?, year: String?, unlessIMDb: Bool, place: String) throws(RecipeError) -> MatchRule {
        switch mode {
        case "name": return .name
        case "episodeFields": return .episodeFields
        case "none": return .none
        case "titleField":
            guard let title else { throw RecipeError(message: "match “titleField” in \(place) needs “title”.") }
            return .titleField(title: title, year: year, unlessIMDb: unlessIMDb)
        default:
            throw RecipeError(message: "match in \(place) should be name, episodeFields, titleField or none.")
        }
    }
}

extension RequestRecipe {
    init(reading r: Reader) throws(RecipeError) {
        method = (try r.string("method") ?? "GET").uppercased()
        guard ["GET", "POST"].contains(method) else { throw RecipeError(message: "“method” in \(r.place) should be GET or POST.") }
        url = try r.required("url")
        try requireHTTPS(url, in: r.place)
        query = try r.dictionary("query") ?? [:]
        body = r.value("body").map(JSONValue.init)
        headers = try r.dictionary("headers") ?? [:]
        timeout = try r.double("timeout")
        redirects = try r.bool("redirects") ?? true
        if let when = try r.child("when") {
            hasIMDb = try when.bool("hasIMDb")
            try when.finish()
        } else {
            hasIMDb = nil
        }
        try r.finish()
    }
}

extension FieldRecipe {
    init(reading value: Any, at place: String) throws(RecipeError) {
        if let path = value as? String {
            paths = [path]
            return
        }
        if let list = value as? [String] {
            paths = list
            return
        }
        let r = try Reader(value, at: place)
        paths = try r.strings("path") ?? []
        template = try r.string("template")
        regex = try r.string("regex")
        group = try r.int("group") ?? 1
        textGroup = try r.int("textGroup")
        unitGroup = try r.int("unitGroup")
        text = try r.bool("text") ?? false
        firstWithText = try r.bool("firstWithText") ?? false
        after = try r.string("after")
        sizeText = try r.bool("sizeText") ?? false
        try r.finish()
        guard !paths.isEmpty || template != nil || regex != nil else {
            throw RecipeError(message: "\(place) needs a “path”, “template” or “regex”.")
        }
    }
}
