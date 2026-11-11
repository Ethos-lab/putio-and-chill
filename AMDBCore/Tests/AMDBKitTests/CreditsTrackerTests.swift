import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// One play's credits state, shared by the iPhone/iPad/Mac and Apple TV players: the server-marker hold, the resolved
/// start, and what the play teaches.
@MainActor
@Suite struct CreditsTrackerTests {
    /// A 2600 s episode: its estimate is 2510 s (3.5%, capped at 90 s).
    static let duration = 2600.0

    final class Clock {
        var now = ContinuousClock.now
        func advance(_ seconds: Double) { now = now + .milliseconds(Int(seconds * 1000)) }
    }

    /// A source whose marker answer comes when the test says so.
    final class MarkerSource: MediaSource, @unchecked Sendable {
        let key: SourceKey
        let displayName = "Marker server"
        let canHaveCreditsMarker: Bool
        private let lock = NSLock()
        private var storedAsked = 0
        private let answers: AsyncStream<Double?>
        private let answer: AsyncStream<Double?>.Continuation

        init(canHaveCreditsMarker: Bool = true) {
            key = canHaveCreditsMarker ? .plex(serverID: "srv") : .webdav(id: "dav")
            self.canHaveCreditsMarker = canHaveCreditsMarker
            (answers, answer) = AsyncStream<Double?>.makeStream()
        }

        var asked: Int { lock.withLock { storedAsked } }
        func answer(_ start: Double?) { answer.yield(start) }

        func creditsStart(for entry: LibraryEntry) async -> Double? {
            lock.withLock { storedAsked += 1 }
            for await start in answers { return start }
            return nil
        }

        func library() async throws -> [SourceItem] { [] }
        func playback(for entry: LibraryEntry, prefer: PlaybackPreference) async throws -> SourcePlayback {
            SourcePlayback(url: URL(string: "https://marker.test/1")!, kind: .original)
        }
        func position(for entry: LibraryEntry) async throws -> SourceProgress { SourceProgress(seconds: 0, played: false) }
        func report(_ event: PlaybackReport, for entry: LibraryEntry) async {}
        func subtitles(for entry: LibraryEntry) async throws -> [SourceSubtitle] { [] }
    }

    let clock = Clock()
    let entry = LibraryEntry(file: PutioFile(id: 1, name: "Show.S01E02.mkv", fileType: "VIDEO"), match: nil, folderName: nil)

    func tracker(source: (any MediaSource)? = nil, learned: Double? = nil, isEpisode: Bool = true,
                 demoStart: Double? = nil) -> CreditsTracker {
        let clock = clock
        let tracker = CreditsTracker(now: { clock.now })
        tracker.start(source: source, entry: entry, learned: learned, isEpisode: isEpisode, demoStart: demoStart)
        return tracker
    }

    func resolve(_ tracker: CreditsTracker, chapters: [ChapterMark] = []) -> CreditsStart? {
        tracker.resolve(duration: Self.duration, chapters: chapters)
    }

    // MARK: The hold while the server is asked

    @Test func putioIsNeverHeld() {
        let tracker = tracker(source: nil)
        #expect(!tracker.isHolding)
        #expect(resolve(tracker) == CreditsStart(seconds: 2510, source: .estimate))
        #expect(tracker.inCredits(position: 2510, start: resolve(tracker)!))
    }

    @Test func aSourceWithoutMarkersIsNeitherAskedNorHeld() async {
        let source = MarkerSource(canHaveCreditsMarker: false)
        let tracker = tracker(source: source)
        #expect(!tracker.isHolding)
        await tracker.markerSettled()
        #expect(source.asked == 0)
    }

    @Test func aMarkerServerHoldsUntilItAnswers() async throws {
        let source = MarkerSource()
        let tracker = tracker(source: source)
        #expect(tracker.isHolding)
        let estimate = try #require(resolve(tracker))
        #expect(!tracker.inCredits(position: 2550, start: estimate))
        clock.advance(4.9)
        #expect(tracker.isHolding)
        source.answer(2580)
        await tracker.markerSettled()
        #expect(source.asked == 1)
        #expect(!tracker.isHolding)
        let marker = try #require(resolve(tracker))
        #expect(marker == CreditsStart(seconds: 2580, source: .server))
        #expect(!tracker.inCredits(position: 2579, start: marker))
        #expect(tracker.inCredits(position: 2580, start: marker))
    }

    @Test func noMarkerReleasesTheHoldToo() async {
        let source = MarkerSource()
        let tracker = tracker(source: source)
        source.answer(nil)
        await tracker.markerSettled()
        #expect(!tracker.isHolding)
        #expect(resolve(tracker)?.source == .estimate)
    }

    @Test func theHoldEndsAfterFiveSeconds() throws {
        let source = MarkerSource()
        let tracker = tracker(source: source)
        _ = resolve(tracker)
        clock.advance(4.99)
        #expect(tracker.isHolding)
        clock.advance(0.01)
        #expect(!tracker.isHolding)
        #expect(tracker.inCredits(position: 2510, start: try #require(resolve(tracker))))
    }

    /// A slow start (a Plex transcode taking longer than 5 s to be ready): the 5 s count from the first tick with a
    /// running time, so resuming inside the credits doesn't show the card at the estimate before the marker answers.
    @Test func theHoldCountsFromTheFirstTickWithARunningTime() throws {
        let source = MarkerSource()
        let tracker = tracker(source: source)
        clock.advance(8)
        #expect(tracker.isHolding, "not ready yet")
        #expect(tracker.resolve(duration: 0, chapters: []) == nil)
        #expect(tracker.resolve(duration: .nan, chapters: []) == nil)
        clock.advance(2)
        #expect(tracker.isHolding, "no running time yet")
        let estimate = try #require(resolve(tracker))
        #expect(!tracker.inCredits(position: 2560, start: estimate))
        clock.advance(4.99)
        _ = resolve(tracker)
        #expect(tracker.isHolding)
        clock.advance(0.01)
        #expect(!tracker.isHolding)
        #expect(tracker.inCredits(position: 2560, start: try #require(resolve(tracker))))
    }

    @Test func theDemoMarkerIsThereAtOnce() {
        let tracker = tracker(source: MarkerSource(), demoStart: 2560)
        #expect(!tracker.isHolding)
        #expect(resolve(tracker) == CreditsStart(seconds: 2560, source: .server))
    }

    @Test func cancelStopsALateAnswerApplying() async {
        let source = MarkerSource()
        let tracker = tracker(source: source)
        tracker.cancel()
        #expect(!tracker.isHolding)
        source.answer(2580)
        await tracker.markerSettled()
        #expect(resolve(tracker)?.source == .estimate)
    }

    // MARK: Where the credits start

    @Test func serverThenChapterThenLearnedThenEstimate() {
        let credits = [ChapterMark(name: "Opening", start: 0, duration: 120),
                       ChapterMark(name: "End Credits", start: 2530, duration: 70)]
        #expect(resolve(tracker(learned: 75, demoStart: 2560), chapters: credits) == CreditsStart(seconds: 2560, source: .server))
        // A marker outside the plausible range is passed over.
        #expect(resolve(tracker(learned: 75, demoStart: 100), chapters: credits) == CreditsStart(seconds: 2530, source: .chapter))
        #expect(resolve(tracker(learned: 75)) == CreditsStart(seconds: 2525, source: .learned))
        #expect(resolve(tracker()) == CreditsStart(seconds: 2510, source: .estimate))
        #expect(resolve(tracker(isEpisode: false)) == CreditsStart(seconds: 2540, source: .estimate))
    }

    /// Only a found start (server, chapter, learned) is the watched point the players hand the session; the estimate
    /// never is.
    @Test func anEstimateGivesNoWatchedPoint() {
        #expect(resolve(tracker())?.watchedFrom == nil)
        #expect(resolve(tracker(isEpisode: false))?.watchedFrom == nil)
        #expect(resolve(tracker(learned: 75))?.watchedFrom == 2525)
        #expect(resolve(tracker(demoStart: 2560))?.watchedFrom == 2560)
    }

    @Test func theStartIsWorkedOutOnceUntilSomethingChanges() async {
        let source = MarkerSource()
        let tracker = tracker(source: source)
        _ = resolve(tracker)
        _ = resolve(tracker)
        #expect(tracker.resolutions == 1)
        let credits = [ChapterMark(name: "Credits", start: 2530, duration: 70)]
        #expect(resolve(tracker, chapters: credits)?.source == .chapter)
        #expect(resolve(tracker, chapters: credits)?.source == .chapter)
        #expect(tracker.resolutions == 2)
        source.answer(2580)
        await tracker.markerSettled()
        #expect(resolve(tracker, chapters: credits)?.source == .server)
        #expect(tracker.resolutions == 3)
        #expect(tracker.resolve(duration: 2700, chapters: credits)?.source == .server)
        #expect(tracker.resolutions == 4)
    }

    // MARK: What a play teaches

    func learn(_ tracker: CreditsTracker, at position: Double, pressedNext: Bool = false) -> Double? {
        tracker.learn(position: position, duration: Self.duration, chapters: [], playStartedAt: 0, pressedNext: pressedNext)
    }

    @Test func aPlayTeachesOnce() {
        let tracker = tracker(learned: 60)
        #expect(learn(tracker, at: 2500, pressedNext: true) == 2500)
        #expect(learn(tracker, at: 2580) == nil)
    }

    @Test func aCloseWellIntoTheCreditsTeaches() {
        #expect(learn(tracker(learned: 60), at: 2590) == 2590)
    }

    /// Apple TV's Get Next: offered once the credits start, it finishes the player when the download is ready (maybe
    /// 40 s later). That close must not record where the credits "started".
    @Test func nextPressedInTheCreditsThenALateCloseTeachesNothing() {
        let tracker = tracker(learned: 60)
        #expect(learn(tracker, at: 2545, pressedNext: true) == nil)
        #expect(learn(tracker, at: 2590) == nil)
    }

    @Test func watchCreditsTeachesNothing() {
        let tracker = tracker(learned: 60)
        tracker.watchCreditsChosen()
        #expect(learn(tracker, at: 2500, pressedNext: true) == nil)
        let closing = self.tracker(learned: 60)
        closing.watchCreditsChosen()
        #expect(learn(closing, at: 2590) == nil)
    }

    @Test func aServerMarkerOrAMovieTeachesNothing() {
        #expect(learn(tracker(demoStart: 2560), at: 2500) == nil)
        #expect(learn(tracker(isEpisode: false), at: 2500) == nil)
    }
}
