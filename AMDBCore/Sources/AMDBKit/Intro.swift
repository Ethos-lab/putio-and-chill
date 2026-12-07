import Foundation

/// A TV episode's intro (opening titles), in seconds, and where it was found.
public struct IntroRange: Equatable, Sendable {
    public enum Source: Sendable { case server, chapter, database }

    public let start: Double
    public let end: Double
    public let source: Source

    public init(start: Double, end: Double, source: Source) {
        self.start = start
        self.end = end
        self.source = source
    }
}

/// What the player does at a position (`IntroTracker.update`).
public enum IntroAction: Equatable, Sendable {
    case none
    /// Show Skip Intro.
    case offer
    /// Seek to the end of the intro now (Skip intros automatically).
    case autoSkip(to: Double)
}

/// One answer to "where is the intro?": the first source with a plausible range wins (the server's marker, a chapter
/// named like an intro, then TheIntroDB). A range that looks wrong is dropped: skipping late, or not at all, is better
/// than skipping story.
public enum Intro {
    public static let minimumLength = 5.0
    public static let maximumLength = 300.0

    /// The intro by source order, or nil.
    public static func range(server: ClosedRange<Double>?, chapters: [ChapterMark], database: ClosedRange<Double>?,
                             duration: Double) -> IntroRange? {
        if let server, isPlausible(start: server.lowerBound, end: server.upperBound, duration: duration) {
            return IntroRange(start: server.lowerBound, end: server.upperBound, source: .server)
        }
        if let chapter = chapterRange(chapters, duration: duration) { return chapter }
        if let database, isPlausible(start: database.lowerBound, end: database.upperBound, duration: duration) {
            return IntroRange(start: database.lowerBound, end: database.upperBound, source: .database)
        }
        return nil
    }

    /// 5–300 s long, from the start of the video on, and over by half the running time when that's known (> 0).
    public static func isPlausible(start: Double, end: Double, duration: Double) -> Bool {
        guard start.isFinite, end.isFinite, start >= 0 else { return false }
        let length = end - start
        guard length >= minimumLength, length <= maximumLength else { return false }
        if duration.isFinite, duration > 0, end > duration * 0.5 { return false }
        return true
    }

    /// The first chapter named like an intro whose range is plausible. A chapter without a length ends where the next
    /// one starts.
    public static func chapterRange(_ unsorted: [ChapterMark], duration: Double) -> IntroRange? {
        let chapters = unsorted.sorted { $0.start < $1.start }
        for (index, chapter) in chapters.enumerated() where isIntroName(chapter.name) {
            let end: Double
            if chapter.duration.isFinite, chapter.duration > 0 {
                end = chapter.start + chapter.duration
            } else if index + 1 < chapters.count {
                end = chapters[index + 1].start
            } else {
                continue
            }
            if isPlausible(start: chapter.start, end: end, duration: duration) {
                return IntroRange(start: chapter.start, end: end, source: .chapter)
            }
        }
        return nil
    }

    /// "Opening" alone is the whole name only (`isIntroName`); otherwise it takes one of these after it.
    private static let introPhrases = ["intro", "opening credits", "opening titles", "opening theme", "opening sequence",
                                       "title sequence", "main titles", "op"]
    /// A name that says any of these is something else (a recap, the end credits, a preview of the next episode, a
    /// cold open, a scene, a teaser).
    private static let otherWords = ["recap", "recaps", "previously", "ending", "outro", "preview", "previews",
                                     "cold", "scene", "scenes", "teaser", "teasers"]

    private static func fold(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        let words = folded.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return " " + words.joined(separator: " ") + " "
    }

    /// An intro name, as the whole name or as whole words ("Intro", "OP", "Opening Credits", "Opening Theme"),
    /// "Opening" only alone or followed by credits, titles, theme or sequence; never one that also says recap,
    /// previously, credits (other than "opening credits"), ending, outro, preview, cold, scene or teaser ("Cold Open /
    /// Intro", "Opening Scene" are story).
    static func isIntroName(_ name: String) -> Bool {
        let text = fold(name)
        if otherWords.contains(where: { text.contains(" \($0) ") }) { return false }
        if text.contains(" credits "), !text.contains(" opening credits ") { return false }
        if text == " opening " { return true }
        return introPhrases.contains { text.contains(" \($0) ") }
    }
}
