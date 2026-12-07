import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// One play's intro state, for every player: the lookup (server, chapters, TheIntroDB with its cache), the Skip Intro
/// window and the once-only auto skip.
@MainActor
@Suite struct IntroTrackerTests {
    static let duration = 2600.0

    /// TheIntroDB, answering what the test says and counting the asks.
    final class FakeIntroDB: IntroTimesService, @unchecked Sendable {
        enum Answer { case range(ClosedRange<Double>?), failure }
        private let lock = NSLock()
        private var storedAnswer: Answer
        private var storedAsks: [(show: Int, season: Int, episode: Int, durationMs: Int?)] = []

        init(_ answer: Answer = .range(nil)) { storedAnswer = answer }

        var answer: Answer {
            get { lock.withLock { storedAnswer } }
            set { lock.withLock { storedAnswer = newValue } }
        }
        var asks: [(show: Int, season: Int, episode: Int, durationMs: Int?)] { lock.withLock { storedAsks } }

        func introRange(showTMDBID: Int, season: Int, episode: Int, durationMs: Int?) async throws -> ClosedRange<Double>? {
            let answer = lock.withLock { () -> Answer in
                storedAsks.append((showTMDBID, season, episode, durationMs))
                return storedAnswer
            }
            switch answer {
            case let .range(range): return range
            case .failure: throw AppError.http(service: "theintrodb", status: 429)
            }
        }
    }

    let entry = LibraryEntry(file: PutioFile(id: 1, name: "Show.S01E02.mkv", fileType: "VIDEO"), match: nil, folderName: nil)
    let db = FakeIntroDB()
    let cache = IntroCache(fileURL: nil)
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func tracker(source: (any MediaSource)? = nil, show: Int? = 1399, season: Int? = 1, episode: Int? = 2,
                 duration: Double? = IntroTrackerTests.duration) async -> IntroTracker {
        let t0 = t0
        let tracker = IntroTracker(introTimes: db, cache: cache, now: { t0 })
        tracker.start(source: source, entry: entry, showTMDBID: show, season: season, episode: episode, duration: duration)
        await tracker.settled()
        return tracker
    }

    // MARK: The lookup

    @Test func moviesAreNeverLookedUp() async {
        let source = FakeSource()
        source.introAnswer = 0...60
        db.answer = .range(0...60)
        let tracker = await tracker(source: source, show: 550, season: nil, episode: nil)
        tracker.resolve(duration: Self.duration, chapters: [ChapterMark(name: "Intro", start: 0, duration: 60)])
        await tracker.settled()
        #expect(tracker.range == nil)
        #expect(db.asks.isEmpty)
        #expect(source.introAsks == 0)
        #expect(tracker.update(position: 10, autoSkip: true) == IntroAction.none)
    }

    @Test func anUnmatchedEpisodeIsNotLookedUp() async {
        db.answer = .range(0...60)
        let tracker = await tracker(show: nil)
        #expect(tracker.range == nil)
        #expect(db.asks.isEmpty)
    }

    @Test func theServerMarkerWinsAndTheDatabaseIsNotAsked() async {
        let source = FakeSource()
        source.introAnswer = 10...70
        db.answer = .range(30...90)
        let tracker = await tracker(source: source)
        #expect(tracker.range == IntroRange(start: 10, end: 70, source: .server))
        tracker.resolve(duration: Self.duration, chapters: [ChapterMark(name: "Intro", start: 20, duration: 60)])
        #expect(tracker.range?.source == .server)
        #expect(db.asks.isEmpty)
    }

    @Test func aChapterBeatsTheDatabase() async {
        db.answer = .range(30...90)
        let tracker = await tracker()
        #expect(tracker.range == IntroRange(start: 30, end: 90, source: .database))
        tracker.resolve(duration: Self.duration, chapters: [ChapterMark(name: "Intro", start: 20, duration: 60)])
        #expect(tracker.range == IntroRange(start: 20, end: 80, source: .chapter))
    }

    @Test func chaptersKnownFirstMeanNoDatabaseAsk() async {
        let source = FakeSource()
        let hold = AsyncStream<Void>.makeStream()
        source.holdIntro = { for await _ in hold.stream { return } }
        let tracker = IntroTracker(introTimes: db, cache: cache, now: { Date() })
        tracker.start(source: source, entry: entry, showTMDBID: 1399, season: 1, episode: 2, duration: Self.duration)
        tracker.resolve(duration: Self.duration, chapters: [ChapterMark(name: "Opening", start: 20, duration: 60)])
        hold.continuation.yield()
        await tracker.settled()
        #expect(tracker.range == IntroRange(start: 20, end: 80, source: .chapter))
        #expect(db.asks.isEmpty)
    }

    @Test func theDatabaseIsAskedForTheEpisodeWithItsLength() async {
        db.answer = .range(0...45)
        let tracker = await tracker(source: FakeSource(), show: 1399, season: 3, episode: 4)
        #expect(tracker.range == IntroRange(start: 0, end: 45, source: .database))
        #expect(db.asks.count == 1)
        #expect(db.asks.first?.show == 1399)
        #expect(db.asks.first?.season == 3)
        #expect(db.asks.first?.episode == 4)
        #expect(db.asks.first?.durationMs == 2_600_000)
    }

    @Test func anUnknownLengthIsLeftOut() async {
        db.answer = .range(0...45)
        _ = await tracker(duration: nil)
        #expect(db.asks.first?.durationMs == nil)
    }

    @Test func anImplausibleServerMarkerFallsToTheDatabase() async {
        let source = FakeSource()
        source.introAnswer = 0...2
        db.answer = .range(5...65)
        let tracker = await tracker(source: source)
        #expect(tracker.range == IntroRange(start: 5, end: 65, source: .database))
    }

    @Test func aRangeThatTurnsOutPastHalfIsDropped() async {
        db.answer = .range(1000...1060)
        let tracker = await tracker(duration: nil)
        #expect(tracker.range?.source == .database)
        tracker.resolve(duration: 1800, chapters: [])
        #expect(tracker.range == nil)
    }

    // MARK: The cache

    @Test func aFoundRangeIsCachedThirtyDays() async {
        db.answer = .range(0...45)
        _ = await tracker()
        #expect(await cache.fresh("1399-s1-e2", now: t0.addingTimeInterval(29 * 86400)) == .found(start: 0, end: 45))
        #expect(await cache.fresh("1399-s1-e2", now: t0.addingTimeInterval(31 * 86400)) == nil)
        db.answer = .failure
        let again = await tracker()
        #expect(again.range == IntroRange(start: 0, end: 45, source: .database))
        #expect(db.asks.count == 1, "the second play reads the cache")
    }

    @Test func noneIsCachedThreeDays() async {
        db.answer = .range(nil)
        let tracker = await tracker()
        #expect(tracker.range == nil)
        #expect(await cache.fresh("1399-s1-e2", now: t0.addingTimeInterval(2 * 86400)) == IntroCache.Entry.none)
        #expect(await cache.fresh("1399-s1-e2", now: t0.addingTimeInterval(4 * 86400)) == nil)
        _ = await self.tracker()
        #expect(db.asks.count == 1)
    }

    @Test func aFailureIsNotCached() async {
        db.answer = .failure
        let tracker = await tracker()
        #expect(tracker.range == nil)
        #expect(await cache.fresh("1399-s1-e2", now: t0) == nil)
        db.answer = .range(0...45)
        #expect(await self.tracker().range == IntroRange(start: 0, end: 45, source: .database))
        #expect(db.asks.count == 2)
    }

    @Test func aCancelledLookupChangesNothing() async {
        let source = FakeSource()
        let hold = AsyncStream<Void>.makeStream()
        source.holdIntro = { for await _ in hold.stream { return } }
        source.introAnswer = 0...60
        let tracker = IntroTracker(introTimes: db, cache: cache, now: { Date() })
        tracker.start(source: source, entry: entry, showTMDBID: 1399, season: 1, episode: 2, duration: Self.duration)
        tracker.cancel()
        hold.continuation.yield()
        await tracker.settled()
        #expect(tracker.range == nil)
        #expect(db.asks.isEmpty)
    }

    // MARK: The Skip Intro window

    func found(_ range: ClosedRange<Double> = 10...70) async -> IntroTracker {
        db.answer = .range(range)
        return await tracker()
    }

    @Test func offeredFromTheStartToTwoSecondsBeforeTheEnd() async {
        let tracker = await found()
        #expect(tracker.update(position: 9.9, autoSkip: false) == IntroAction.none)
        #expect(tracker.update(position: 10, autoSkip: false) == .offer)
        #expect(tracker.update(position: 40, autoSkip: false) == .offer)
        #expect(tracker.update(position: 67.9, autoSkip: false) == .offer)
        #expect(tracker.update(position: 68, autoSkip: false) == IntroAction.none)
        #expect(tracker.update(position: 70, autoSkip: false) == IntroAction.none)
    }

    @Test func nothingIsOfferedBeforeTheRangeIsFound() async {
        let tracker = await tracker()
        #expect(tracker.update(position: 20, autoSkip: true) == IntroAction.none)
    }

    @Test func skippingHidesTheOfferUntilTheViewerGoesBack() async {
        let tracker = await found()
        #expect(tracker.update(position: 20, autoSkip: false) == .offer)
        tracker.skipped()
        #expect(tracker.update(position: 20.5, autoSkip: false) == IntroAction.none, "the seek hasn't landed yet")
        #expect(tracker.update(position: 70, autoSkip: false) == IntroAction.none)
        #expect(tracker.update(position: 15, autoSkip: false) == .offer, "back into the intro")
    }

    @Test func autoSkipsOnceInsideTheIntro() async {
        let tracker = await found()
        #expect(tracker.update(position: 5, autoSkip: true) == IntroAction.none)
        #expect(tracker.update(position: 10.5, autoSkip: true) == .autoSkip(to: 70))
        #expect(tracker.update(position: 11, autoSkip: true) == IntroAction.none, "the seek hasn't landed yet")
        #expect(tracker.update(position: 70, autoSkip: true) == IntroAction.none)
        #expect(tracker.update(position: 20, autoSkip: true) == .offer, "going back offers instead")
        #expect(tracker.update(position: 80, autoSkip: true) == IntroAction.none)
        #expect(tracker.update(position: 12, autoSkip: true) == .offer)
    }

    @Test func noAutoSkipInTheLastFiveSeconds() async {
        let tracker = await found()
        #expect(tracker.update(position: 65, autoSkip: true) == .offer)
        #expect(tracker.update(position: 66, autoSkip: true) == .offer)
    }

    /// Decided for build 59: the one automatic skip is spent on the first entry into the intro, even when that entry is
    /// in its last 5 s (no skip then, the button shows); coming back into the intro later offers the button too.
    @Test func theAutoSkipIsSpentOnTheFirstEntryEvenTooLateToSkip() async {
        let tracker = await found()
        #expect(tracker.update(position: 66, autoSkip: true) == .offer, "too close to the end to skip: offered")
        #expect(tracker.update(position: 75, autoSkip: true) == IntroAction.none)
        #expect(tracker.update(position: 20, autoSkip: true) == .offer, "back in the intro: offered, not skipped")
        #expect(tracker.update(position: 21, autoSkip: true) == .offer)
    }

    @Test func autoSkipOffOnlyOffers() async {
        let tracker = await found()
        #expect(tracker.update(position: 10.5, autoSkip: false) == .offer)
    }

    @Test func aRangeFoundMidIntroAutoSkipsThen() async {
        let source = FakeSource()
        let hold = AsyncStream<Void>.makeStream()
        source.holdIntro = { for await _ in hold.stream { return } }
        source.introAnswer = 10...70
        let tracker = IntroTracker(introTimes: db, cache: cache, now: { Date() })
        tracker.start(source: source, entry: entry, showTMDBID: 1399, season: 1, episode: 2, duration: Self.duration)
        #expect(tracker.update(position: 20, autoSkip: true) == IntroAction.none)
        hold.continuation.yield()
        await tracker.settled()
        #expect(tracker.update(position: 21, autoSkip: true) == .autoSkip(to: 70))
    }

    @Test func resolvingTheSameAgainIsCheap() async {
        let tracker = await found()
        let chapters = [ChapterMark(name: "Part 1", start: 0, duration: 1000)]
        tracker.resolve(duration: Self.duration, chapters: chapters)
        let before = tracker.resolutions
        for _ in 0..<10 { tracker.resolve(duration: Self.duration, chapters: chapters) }
        #expect(tracker.resolutions == before)
    }
}
