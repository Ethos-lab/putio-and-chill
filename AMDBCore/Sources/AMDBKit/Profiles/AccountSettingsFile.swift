import Foundation

/// What's set once per put.io account, for every device: `settings.json` in put.io's profiles folder (plain text in the
/// user's own put.io). Today the OpenSubtitles key and account:
/// `{"version":1,"openSubtitles":{"apiKey":"…","username":"…","password":"…"}}`. Any part may be missing.
public struct AccountSettings: Equatable, Sendable {
    public struct OpenSubtitles: Equatable, Sendable {
        public var apiKey: String?
        public var username: String?
        public var password: String?
        /// Fields of `openSubtitles` this build doesn't know, as a JSON object (written back as read).
        var extra: Data?

        public init(apiKey: String? = nil, username: String? = nil, password: String? = nil) {
            self.apiKey = apiKey; self.username = username; self.password = password
        }

        /// Nothing in it (written as no `openSubtitles` at all).
        public var isEmpty: Bool { apiKey == nil && username == nil && password == nil && extra == nil }
    }

    /// As read (a newer build's number is kept); 1 for a new file.
    public var version = 1
    public var openSubtitles = OpenSubtitles()
    /// Top-level fields this build doesn't know, as a JSON object (written back as read).
    var extra: Data?

    public init() {}
}

/// `settings.json`, read and written like a profile file: sorted keys, plain slashes, fields this build doesn't know
/// kept as read.
public enum AccountSettingsFile {
    public static let fileName = "settings.json"
    /// Larger files aren't read (ours is a few hundred bytes).
    public static let maxBytes: Int64 = 1_000_000

    private enum Key {
        static let version = "version"
        static let openSubtitles = "openSubtitles"
        static let apiKey = "apiKey"
        static let username = "username"
        static let password = "password"
    }

    public static func encode(_ settings: AccountSettings) throws -> Data {
        var object = try fields(settings.extra)
        object[Key.version] = max(1, settings.version)
        let os = settings.openSubtitles
        var part = try fields(os.extra)
        for (key, value) in [(Key.apiKey, os.apiKey), (Key.username, os.username), (Key.password, os.password)] {
            part[key] = value.flatMap { $0.isEmpty ? nil : $0 }
        }
        object[Key.openSubtitles] = part.isEmpty ? nil : part
        return try JSONSerialization.data(withJSONObject: object, options: options)
    }

    public static func decode(_ data: Data) throws -> AccountSettings {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "settings.json is a JSON object."))
        }
        var settings = AccountSettings()
        if let version = object[Key.version] as? Int { settings.version = version }
        settings.extra = try unknown(object, known: [Key.version, Key.openSubtitles])
        if let part = object[Key.openSubtitles] as? [String: Any] {
            let text = { (key: String) -> String? in (part[key] as? String).flatMap { $0.isEmpty ? nil : $0 } }
            settings.openSubtitles.apiKey = text(Key.apiKey)
            settings.openSubtitles.username = text(Key.username)
            settings.openSubtitles.password = text(Key.password)
            settings.openSubtitles.extra = try unknown(part, known: [Key.apiKey, Key.username, Key.password])
        }
        return settings
    }

    /// `settings.json`, or a copy put.io named `settings (1).json` (two devices saving at once).
    static func isCopy(_ name: String) -> Bool {
        let name = name.lowercased()
        return name == fileName || (name.hasPrefix("settings (") && name.hasSuffix(").json"))
    }

    private static func unknown(_ object: [String: Any], known: Set<String>) throws -> Data? {
        let unknown = object.filter { !known.contains($0.key) }
        return unknown.isEmpty ? nil : try JSONSerialization.data(withJSONObject: unknown, options: options)
    }

    private static func fields(_ extra: Data?) throws -> [String: Any] {
        guard let extra else { return [:] }
        return try JSONSerialization.jsonObject(with: extra) as? [String: Any] ?? [:]
    }

    /// Sorted keys and plain slashes: the file stays readable, and the same settings are always the same bytes.
    private static let options: JSONSerialization.WritingOptions = [.sortedKeys, .withoutEscapingSlashes]
}
