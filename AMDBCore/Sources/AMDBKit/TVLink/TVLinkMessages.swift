import AMDBCore
import Foundation

/// What the Apple TV is playing, as told to a paired phone.
public struct TVNowPlaying: Codable, Sendable, Equatable {
    /// One play: a new one for every video started.
    public var playID: String
    public var title: String
    /// "Season 2 · Episode 4", nil for a movie.
    public var episodeLabel: String?
    public var kind: MediaKind?
    public var tmdbID: Int?
    public var season: Int?
    public var episode: Int?
    public var posterPath: String?
    public var position: Double
    public var duration: Double
    public var isPlaying: Bool

    public init(playID: String, title: String, episodeLabel: String? = nil, kind: MediaKind? = nil, tmdbID: Int? = nil,
                season: Int? = nil, episode: Int? = nil, posterPath: String? = nil, position: Double, duration: Double, isPlaying: Bool) {
        self.playID = playID; self.title = title; self.episodeLabel = episodeLabel; self.kind = kind; self.tmdbID = tmdbID
        self.season = season; self.episode = episode; self.posterPath = posterPath
        self.position = position; self.duration = duration; self.isPlaying = isPlaying
    }

    /// Where playback is `elapsed` seconds after this was sent.
    public func position(after elapsed: TimeInterval) -> Double {
        let now = isPlaying ? position + max(0, elapsed) : position
        return duration > 0 ? min(now, duration) : now
    }

    /// Worth telling the phone about: another video, played or paused, or somewhere the phone wouldn't expect.
    public func changed(from sent: TVNowPlaying, after elapsed: TimeInterval) -> Bool {
        var same = sent
        same.position = position
        return same != self || abs(sent.position(after: elapsed) - position) > 1.5
    }
}

/// The spoken lines of what's playing, at the times they show on the TV (its subtitle timing applied).
public struct TVScript: Codable, Sendable, Equatable {
    public struct Line: Codable, Sendable, Equatable, Identifiable {
        public let id: Int
        public let start: Double
        public let end: Double
        public let text: String
    }

    public let playID: String
    public let lines: [Line]

    public init(playID: String, track: SubtitleTrack?, offset: Double) {
        self.playID = playID
        lines = (track?.cues ?? []).enumerated().map { index, cue in
            Line(id: index, start: max(0, cue.start + offset), end: max(0, cue.end + offset), text: cue.text)
        }
    }

    /// The line being said at `time`, else the last one said.
    public func line(at time: Double) -> Line? {
        var low = 0, high = lines.count
        while low < high {
            let mid = (low + high) / 2
            if lines[mid].start <= time { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? lines[low - 1] : nil
    }
}

public enum TVMessage: Codable, Sendable, Equatable {
    /// nil: nothing plays.
    case state(TVNowPlaying?)
    case script(TVScript)
}

public enum PhoneMessage: Codable, Sendable, Equatable {
    case playPause
    case skip(seconds: Double)
    case seek(seconds: Double)
    /// The phone shows the script page: find one when no subtitle is on.
    case wantScript
}

/// A paired device: a phone (on the TV) or a TV (on the phone), with the key only the two of them have.
public struct LinkPeer: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public var name: String
    let key: Data

    /// A name from another device: one line, short.
    static func clean(_ name: String, fallback: String) -> String {
        let line = name.components(separatedBy: .controlCharacters).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.isEmpty ? fallback : String(line.prefix(40))
    }
}

/// Paired devices in the Keychain (this device only).
struct LinkPeerStore {
    let tokens: any TokenStore
    let account: String

    func load() -> [LinkPeer] {
        tokens.read(account: account).flatMap { try? JSONDecoder().decode([LinkPeer].self, from: Data($0.utf8)) } ?? []
    }

    func save(_ peers: [LinkPeer]) {
        tokens.write(peers.isEmpty ? nil : (try? JSONEncoder().encode(peers)).flatMap { String(data: $0, encoding: .utf8) }, account: account)
    }
}
