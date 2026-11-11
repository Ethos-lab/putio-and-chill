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

    /// The start to count a video as watched from (`Watched.threshold`): a found one, never the estimate.
    public var watchedFrom: Double? { source == .estimate ? nil : seconds }
}

/// One answer to "when do the credits start?": the first layer that gives a plausible start wins (server marker,
/// chapter, learned timing, then an estimate).
public enum Credits {
    /// The most a learned credits length can be (`CreditsMemory.learnedLength` gives nothing longer either).
    public static let maximumLearned = 180.0

    public static func start(duration: Double, hints: CreditsHints) -> CreditsStart? {
        guard duration.isFinite, duration > 0 else { return nil }
        if let server = hints.serverStart, isPlausible(server, duration: duration) {
            return CreditsStart(seconds: server, source: .server)
        }
        if let chapter = chapterStart(hints.chapters, duration: duration, isEpisode: hints.isEpisode) {
            return CreditsStart(seconds: chapter, source: .chapter)
        }
        // Never more than 3 minutes (an older build learned from stops up to 8 minutes before the end).
        if let learned = hints.learnedLength, learned.isFinite, learned <= maximumLearned,
           isPlausible(duration - learned, duration: duration) {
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

    /// The credits chapter: the first one named like credits (a post-credits scene comes after them), else a short
    /// last chapter among uneven ones: an episode's at most 3 minutes (a longer one is its last act), a movie's at most
    /// min(8 minutes, 12%).
    public static func chapterStart(_ unsorted: [ChapterMark], duration: Double, isEpisode: Bool = false) -> Double? {
        guard duration.isFinite, duration > 0 else { return nil }
        let chapters = unsorted.sorted { $0.start < $1.start }
        if let named = chapters.first(where: { isCreditsName($0.name) && isPlausible($0.start, duration: duration) }) {
            return named.start
        }
        guard chapters.count >= 4, let last = chapters.last,
              last.start >= duration * 0.85,
              last.duration <= (isEpisode ? 180 : min(480, duration * 0.12)),
              isPlausible(last.start, duration: duration) else { return nil }
        let others = chapters.dropLast().map(\.duration)
        if let low = others.min(), let high = others.max(), high - low <= 2 { return nil }
        return last.start
    }

    private static let creditsWords = ["credits", "end credits", "closing credits", "end titles",
                                       "generique", "abspann", "creditos", "titoli di coda", "aftiteling",
                                       "napisy koncowe", "титры"]
    /// Words that name the credits only as the whole chapter name ("Ending", "The Outro"): inside a longer name
    /// ("A Happy Ending", "Outro Song") they're story.
    private static let wholeNameWords = ["ending", "outro"]

    private static func fold(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let words = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return " " + words.joined(separator: " ") + " "
    }

    static func isCreditsName(_ name: String) -> Bool {
        let text = fold(name)
        let notTheCredits = [" opening ", " intro ", " post ", " mid ", " after ", " scene ", " stinger "]
        if notTheCredits.contains(where: text.contains) { return false }
        let name = text.trimmingCharacters(in: .whitespaces)
        if wholeNameWords.contains(where: { name == $0 || name == "the \($0)" }) { return true }
        return creditsWords.contains { text.contains(" \(fold($0).trimmingCharacters(in: .whitespaces)) ") }
    }
}
