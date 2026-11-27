import AMDBCore
import Foundation

/// Whether a profile has seen a movie or an episode, and since when: "seen" belongs to the title, not to a file, so
/// another copy (downloaded again, another version, a server's) shows as watched too. Unwatched marks are kept as well
/// (a rewatch, dated), so an older copy watched before it can't mark the title again (`TitleMarks.merged`).
public struct TitleMark: Sendable, Equatable {
    public var watched: Bool
    /// When it was watched to the end, or (unwatched) when it was started again.
    public var at: Date

    public init(watched: Bool, at: Date) { self.watched = watched; self.at = at }
}

extension TitleMark: Codable {
    // `{"watchedAt": …}` or `{"unwatchedAt": …}`: small, and readable in the file.
    enum CodingKeys: String, CodingKey { case watchedAt, unwatchedAt }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let at = try c.decodeIfPresent(Date.self, forKey: .watchedAt) {
            self.init(watched: true, at: at)
        } else {
            self.init(watched: false, at: try c.decode(Date.self, forKey: .unwatchedAt))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(at, forKey: watched ? .watchedAt : .unwatchedAt)
    }
}

/// A profile's marks per title (`ProfileWatchState.titles`): `m:<tmdb id>` for a movie, `e:<tmdb id>:<season>:<episode>`
/// for an episode, `t:<tmdb id>` for a whole show marked seen ("Seen it" in Surprise Me).
public enum TitleMarks {
    /// How long an unwatched mark is kept (as My List keeps removals): an older copy of the profile can't bring the
    /// watched mark back meanwhile. Watched marks are kept: they're the history.
    static let keepUnwatched: TimeInterval = 90 * 86_400

    public static func key(tmdbID: Int, kind: MediaKind, season: Int?, episode: Int?) -> String? {
        switch kind {
        case .movie: return "m:\(tmdbID)"
        case .tv:
            guard let season, let episode else { return nil }
            return "e:\(tmdbID):\(season):\(episode)"
        case .person: return nil
        }
    }

    /// A whole show marked seen ("Seen it" in Surprise Me), not one episode.
    public static func showKey(tmdbID: Int) -> String { "t:\(tmdbID)" }

    /// The title a library file is: nil when it isn't matched, or is a show's file that isn't one episode.
    public static func key(_ match: LibraryMatch?) -> String? {
        match.flatMap { key(tmdbID: $0.tmdbID, kind: $0.mediaType, season: $0.season, episode: $0.episode) }
    }

    /// The newest mark per title (`newer`); unwatched ones older than `keepUnwatched` are dropped.
    public static func merged(_ a: [String: TitleMark], _ b: [String: TitleMark], now: Date) -> [String: TitleMark] {
        pruned(a.merging(b, uniquingKeysWith: newer), now: now)
    }

    /// Whether `new` replaces `current`: it's newer; from the same moment (to the millisecond, as files keep it),
    /// only an unwatched mark replaces a watched one. Every merge then picks the same mark whichever copy comes first.
    static func wins(_ new: TitleMark, over current: TitleMark?) -> Bool {
        guard let current else { return true }
        return new.at != current.at ? new.at > current.at : !new.watched && current.watched
    }

    /// The one of two marks of a title that wins (`wins`).
    static func newer(_ x: TitleMark, _ y: TitleMark) -> TitleMark { wins(y, over: x) ? y : x }

    static func pruned(_ marks: [String: TitleMark], now: Date) -> [String: TitleMark] {
        marks.filter { $0.value.watched || now.timeIntervalSince($0.value.at) < keepUnwatched }
    }

    /// `mark` in `marks` when it wins over what's there (`wins`).
    static func note(_ mark: TitleMark, for key: String, in marks: inout [String: TitleMark]) -> Bool {
        guard wins(mark, over: marks[key]) else { return false }
        marks[key] = mark
        return true
    }

    /// The movie or show a key is about, and the episode (nil for a movie).
    static func parse(_ key: String) -> (tmdbID: Int, kind: MediaKind, season: Int?, episode: Int?)? {
        let parts = key.split(separator: ":")
        switch parts.first {
        case "m":
            guard parts.count == 2, let id = Int(parts[1]) else { return nil }
            return (id, .movie, nil, nil)
        case "e":
            guard parts.count == 4, let id = Int(parts[1]), let season = Int(parts[2]), let episode = Int(parts[3]) else { return nil }
            return (id, .tv, season, episode)
        case "t":
            guard parts.count == 2, let id = Int(parts[1]) else { return nil }
            return (id, .tv, nil, nil)
        default:
            return nil
        }
    }
}
