import Foundation

/// TheIntroDB's answers kept on this device, per episode, so each one is asked once a month at most: a found range is
/// kept 30 days, "none known" 3 days (the community may add it soon). Failures (rate limited, offline) aren't kept.
public actor IntroCache {
    public enum Entry: Codable, Sendable, Equatable {
        case found(start: Double, end: Double)
        case none

        public var range: ClosedRange<Double>? {
            if case let .found(start, end) = self, end >= start { return start...end }
            return nil
        }
    }

    struct Cached: Codable {
        let entry: Entry
        let fetchedAt: Date
    }

    public static let foundTTL: TimeInterval = 30 * 24 * 3600
    public static let noneTTL: TimeInterval = 3 * 24 * 3600

    private let fileURL: URL?
    private let foundTTL: TimeInterval
    private let noneTTL: TimeInterval
    private var entries: [String: Cached]

    public init(fileURL: URL?, foundTTL: TimeInterval = IntroCache.foundTTL, noneTTL: TimeInterval = IntroCache.noneTTL) {
        self.fileURL = fileURL
        self.foundTTL = foundTTL
        self.noneTTL = noneTTL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: Cached].self, from: data) {
            entries = decoded
        } else {
            entries = [:]
        }
    }

    public static func defaultURL() -> URL {
        StorageLocation.directory.appending(path: "intro-times-v1.json")
    }

    /// "1399-s2-e3": the show's TMDB id, then season and episode in TMDB's numbering.
    public static func key(showTMDBID: Int, season: Int, episode: Int) -> String {
        "\(showTMDBID)-s\(season)-e\(episode)"
    }

    public func fresh(_ key: String, now: Date = Date()) -> Entry? {
        guard let cached = entries[key] else { return nil }
        let ttl = cached.entry == .none ? noneTTL : foundTTL
        return now.timeIntervalSince(cached.fetchedAt) < ttl ? cached.entry : nil
    }

    public func store(_ entry: Entry, for key: String, now: Date = Date()) {
        entries[key] = Cached(entry: entry, fetchedAt: now)
        // Expired entries go when the file is written, so it doesn't grow with every episode ever played.
        entries = entries.filter { now.timeIntervalSince($0.value.fetchedAt) < ($0.value.entry == .none ? noneTTL : foundTTL) }
        guard let fileURL else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(entries) { try? data.write(to: fileURL, options: .atomic) }
    }
}
