import Testing
@testable import AMDBKit

@Suite struct CreditsTests {
    func marks(_ rows: [(String, Double, Double)]) -> [ChapterMark] {
        rows.map { ChapterMark(name: $0.0, start: $0.1, duration: $0.2) }
    }

    /// Six uneven chapters over 3000 s; the last starts at 90% and lasts 4 minutes.
    var uneven: [ChapterMark] {
        marks([("Chapter 1", 0, 300), ("Chapter 2", 300, 700), ("Chapter 3", 1000, 500),
               ("Chapter 4", 1500, 900), ("Chapter 5", 2400, 300), ("Chapter 6", 2700, 300)])
    }

    /// The same, but the last chapter lasts 2.5 minutes (an episode's credits).
    var unevenEpisode: [ChapterMark] {
        marks([("Chapter 1", 0, 300), ("Chapter 2", 300, 700), ("Chapter 3", 1000, 500),
               ("Chapter 4", 1500, 900), ("Chapter 5", 2400, 450), ("Chapter 6", 2850, 150)])
    }

    /// A 42-minute episode's act breaks: the last act starts at 90% and runs 4 minutes 12 s.
    var actBreaks: [ChapterMark] {
        marks([("Chapter 1", 0, 500), ("Chapter 2", 500, 800), ("Chapter 3", 1300, 600),
               ("Chapter 4", 1900, 368), ("Chapter 5", 2268, 252)])
    }

    @Test func serverWinsOverChaptersAndLearned() {
        let hints = CreditsHints(serverStart: 2800, chapters: marks([("End Credits", 2700, 300)]), learnedLength: 75, isEpisode: true)
        #expect(Credits.start(duration: 3000, hints: hints) == CreditsStart(seconds: 2800, source: .server))
    }

    @Test func implausibleServerStartsFallThrough() {
        let learned = CreditsHints(serverStart: 1200, chapters: [], learnedLength: 75, isEpisode: true)
        #expect(Credits.start(duration: 3000, hints: learned) == CreditsStart(seconds: 2925, source: .learned))
        let late = CreditsHints(serverStart: 2998, chapters: [], learnedLength: nil, isEpisode: true)
        #expect(Credits.start(duration: 3000, hints: late)?.source == .estimate)
        #expect(!Credits.isPlausible(1500 - 0.1, duration: 3000))
        #expect(Credits.isPlausible(1500, duration: 3000))
        #expect(Credits.isPlausible(2995, duration: 3000))
    }

    @Test func namedCreditsChaptersMatch() {
        for name in ["End Credits", "Générique de fin", "CRÉDITOS", "Abspann", "Titoli di coda", "Closing Credits", "Outro",
                     "Aftiteling", "Napisy końcowe", "Титры"] {
            #expect(Credits.chapterStart(marks([("Part 1", 0, 2700), (name, 2700, 300)]), duration: 3000) == 2700, "\(name)")
        }
    }

    /// "Ending" and "Outro" are the credits only as the whole name ("The Ending" too): a concert film's "Outro Song"
    /// or "A Happy Ending" half way through is story.
    @Test func endingAndOutroMatchOnlyAsTheWholeName() {
        for name in ["Ending", "The Ending", "ENDING", "Outro", "The Outro", "outro"] {
            #expect(Credits.isCreditsName(name), "\(name)")
        }
        for name in ["A Happy Ending", "The Ending Begins", "Outro Song", "Ending Theme Reprise", "Never Ending"] {
            #expect(!Credits.isCreditsName(name), "\(name)")
        }
        #expect(Credits.chapterStart(marks([("Part 1", 0, 1650), ("A Happy Ending", 1650, 1350)]), duration: 3000) == nil)
    }

    /// Credits words inside other words never match.
    @Test func creditsWordsInsideOtherWordsDoNotMatch() {
        for name in ["Trending", "Spending", "Pending", "Discredits", "Outrospective", "Accredits"] {
            #expect(!Credits.isCreditsName(name), "\(name)")
        }
        for name in ["End Credits", "Credits", "Closing Credits", "End Titles", "Credits (continued)"] {
            #expect(Credits.isCreditsName(name), "\(name)")
        }
    }

    @Test func openingCreditsNeverMatch() {
        #expect(Credits.chapterStart(marks([("Opening Credits", 1800, 100), ("Scene", 1900, 1100)]), duration: 3000) == nil)
        #expect(Credits.chapterStart(marks([("Intro Credits", 1600, 100)]), duration: 3000) == nil)
    }

    @Test func aPostCreditsSceneIsNotWhereTheCreditsStart() {
        let chapters = marks([("Part 1", 0, 2600), ("End Credits", 2600, 300), ("Post-Credits Scene", 2900, 100)])
        #expect(Credits.chapterStart(chapters, duration: 3000) == 2600)
        #expect(Credits.chapterStart(marks([("Part 1", 0, 2900), ("Mid-credits scene", 2900, 100)]), duration: 3000) == nil)
    }

    @Test func chaptersInAnyOrder() {
        #expect(Credits.chapterStart(uneven.reversed(), duration: 3000) == 2700)
        let named = marks([("Credits (continued)", 2800, 200), ("Credits", 2650, 150), ("Part 1", 0, 2650)])
        #expect(Credits.chapterStart(named, duration: 3000) == 2650)
    }

    @Test func onlyAFoundStartCountsTowardsWatched() {
        #expect(CreditsStart(seconds: 2700, source: .chapter).watchedFrom == 2700)
        #expect(CreditsStart(seconds: 2900, source: .estimate).watchedFrom == nil)
    }

    @Test func aNamedChapterMatchesEvenWhenEvenlySpaced() {
        let chapters = marks([("1", 0, 300), ("2", 300, 300), ("End Credits", 600, 300)])
        #expect(Credits.chapterStart(chapters, duration: 900) == 600)
    }

    @Test func aShortLastChapterCountsAsCredits() {
        #expect(Credits.chapterStart(uneven, duration: 3000) == 2700)
    }

    @Test func evenlySpacedChaptersAreAutomatic() {
        let chapters = marks((0..<10).map { ("Chapter \($0 + 1)", Double($0) * 300, 300) })
        #expect(Credits.chapterStart(chapters, duration: 3000) == nil)
    }

    @Test func fewerThanFourChaptersDoNotCount() {
        let chapters = marks([("A", 0, 1000), ("B", 1000, 1700), ("C", 2700, 300)])
        #expect(Credits.chapterStart(chapters, duration: 3000) == nil)
    }

    @Test func aLongOrEarlyLastChapterDoesNotCount() {
        // Starts before 85%.
        let early = marks([("A", 0, 300), ("B", 300, 900), ("C", 1200, 700), ("D", 1900, 600), ("E", 2500, 500)])
        #expect(Credits.chapterStart(early, duration: 3000) == nil)
        // Lasts longer than 12% of the running time.
        let long = marks([("A", 0, 300), ("B", 300, 900), ("C", 1200, 600), ("D", 1800, 500), ("E", 2300, 700)])
        #expect(Credits.chapterStart(long, duration: 3000) == nil)
    }

    /// A learned length over 3 minutes (from an older build's wider window) is passed over: the estimate instead.
    @Test func aLearnedLengthOverThreeMinutesIsIgnored() {
        let long = CreditsHints(learnedLength: 270, isEpisode: true)
        #expect(Credits.start(duration: 2700, hints: long)?.source == .estimate)
        let most = CreditsHints(learnedLength: 180, isEpisode: true)
        #expect(Credits.start(duration: 2700, hints: most) == CreditsStart(seconds: 2520, source: .learned))
    }

    @Test func learnedLengthCountsBackFromTheEnd() {
        let hints = CreditsHints(serverStart: nil, chapters: [], learnedLength: 75, isEpisode: true)
        #expect(Credits.start(duration: 45 * 60, hints: hints) == CreditsStart(seconds: 45 * 60 - 75, source: .learned))
    }

    @Test func chapterBeatsLearned() {
        let hints = CreditsHints(serverStart: nil, chapters: unevenEpisode, learnedLength: 75, isEpisode: true)
        #expect(Credits.start(duration: 3000, hints: hints) == CreditsStart(seconds: 2850, source: .chapter))
    }

    /// An episode's unnamed last chapter counts only when it lasts at most 3 minutes: a 4-minute last act isn't the
    /// credits. A movie's may last min(8 minutes, 12%).
    @Test func anEpisodesLastActIsNotItsCredits() {
        #expect(Credits.chapterStart(actBreaks, duration: 2520, isEpisode: true) == nil)
        #expect(Credits.start(duration: 2520, hints: CreditsHints(chapters: actBreaks, isEpisode: true))?.source == .estimate)
        #expect(Credits.chapterStart(actBreaks, duration: 2520) == 2268, "a movie's")
        #expect(Credits.start(duration: 2520, hints: CreditsHints(chapters: actBreaks))
            == CreditsStart(seconds: 2268, source: .chapter))
        #expect(Credits.chapterStart(unevenEpisode, duration: 3000, isEpisode: true) == 2850)
        #expect(Credits.chapterStart(uneven, duration: 3000, isEpisode: true) == nil, "5 minutes")
    }

    /// A chapter named like credits counts in an episode however long it is.
    @Test func anEpisodesNamedCreditsChapterStillCounts() {
        let named = marks([("Part 1", 0, 2268), ("End Credits", 2268, 252)])
        #expect(Credits.chapterStart(named, duration: 2520, isEpisode: true) == 2268)
    }

    @Test func estimateLengths() {
        func length(_ duration: Double, episode: Bool) -> Double {
            let start = Credits.start(duration: duration, hints: CreditsHints(isEpisode: episode))!
            #expect(start.source == .estimate)
            return duration - start.seconds
        }
        #expect(length(1500, episode: true) == 52.5)
        #expect(length(3000, episode: true) == 90)
        #expect(length(600, episode: true) == 30)
        #expect(length(7200, episode: false) == 60)
    }

    @Test func unusableDurationGivesNothing() {
        #expect(Credits.start(duration: 0, hints: CreditsHints()) == nil)
        #expect(Credits.start(duration: .nan, hints: CreditsHints()) == nil)
        #expect(Credits.start(duration: .infinity, hints: CreditsHints()) == nil)
    }
}
