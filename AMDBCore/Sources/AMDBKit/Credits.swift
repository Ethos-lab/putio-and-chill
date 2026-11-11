import Foundation

/// A chapter of the video, in seconds. Both players map their own chapter types to this.
public struct ChapterMark: Sendable, Equatable {
    public let name: String
    public let start: Double
    public let duration: Double

    public init(name: String, start: Double, duration: Double) {
        self.name = name
        self.start = start
        self.duration = duration
    }
}

/// What is known about where a video's credits start.
public struct CreditsHints: Sendable, Equatable {
    /// A marker from the media server (Plex, Jellyfin), seconds from the start.
    public var serverStart: Double?
    public var chapters: [ChapterMark]
    /// How long before the end this show's credits usually start, learned on this device.
    public var learnedLength: Double?
    public var isEpisode: Bool

    public init(serverStart: Double? = nil, chapters: [ChapterMark] = [], learnedLength: Double? = nil, isEpisode: Bool = false) {
        self.serverStart = serverStart
        self.chapters = chapters
        self.learnedLength = learnedLength
        self.isEpisode = isEpisode
    }
}

public struct CreditsStart: Sendable, Equatable {
    public enum Source: Sendable { case server, chapter, learned, estimate }

    public let seconds: Double
    public let source: Source

    public init(seconds: Double, source: Source) {
        self.seconds = seconds
        self.source = source
    }
}

/// One answer to "when do the credits start?": the first layer that gives a plausible start wins (server marker,
/// chapter, learned timing, then an estimate).
public enum Credits {
    public static func start(duration: Double, hints: CreditsHints) -> CreditsStart? {
        guard duration.isFinite, duration > 0 else { return nil }
        if let server = hints.serverStart, isPlausible(server, duration: duration) {
            return CreditsStart(seconds: server, source: .server)
        }
        if let chapter = chapterStart(hints.chapters, duration: duration) {
            return CreditsStart(seconds: chapter, source: .chapter)
        }
        if let learned = hints.learnedLength, learned.isFinite, isPlausible(duration - learned, duration: duration) {
            return CreditsStart(seconds: duration - learned, source: .learned)
        }
        let estimate = duration - NextUp.creditsLength(duration: duration, isEpisode: hints.isEpisode)
        return CreditsStart(seconds: estimate, source: .estimate)
    }

    /// Between half the running time and 5 s before the end.
    public static func isPlausible(_ start: Double, duration: Double) -> Bool {
        guard start.isFinite, duration.isFinite, duration > 0 else { return false }
        return start >= duration * 0.5 && start <= duration - 5
    }

    /// The credits chapter: one named like credits, else a short last chapter among uneven ones.
    public static func chapterStart(_ chapters: [ChapterMark], duration: Double) -> Double? {
        guard duration.isFinite, duration > 0 else { return nil }
        if let named = chapters.filter({ isCreditsName($0.name) && isPlausible($0.start, duration: duration) })
            .max(by: { $0.start < $1.start }) {
            return named.start
        }
        guard chapters.count >= 4, let last = chapters.last,
              last.start >= duration * 0.85,
              last.duration <= min(480, duration * 0.12),
              isPlausible(last.start, duration: duration) else { return nil }
        let others = chapters.dropLast().map(\.duration)
        if let low = others.min(), let high = others.max(), high - low <= 2 { return nil }
        return last.start
    }

    private static let creditsWords = ["credits", "end credits", "closing credits", "end titles", "outro", "ending",
                                       "generique", "abspann", "creditos", "titoli di coda", "aftiteling",
                                       "napisy koncowe", "титры"]

    private static func fold(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let words = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return " " + words.joined(separator: " ") + " "
    }

    static func isCreditsName(_ name: String) -> Bool {
        let text = fold(name)
        if text.contains(" opening ") || text.contains(" intro ") { return false }
        return creditsWords.contains { text.contains(" \(fold($0).trimmingCharacters(in: .whitespaces)) ") }
    }
}
