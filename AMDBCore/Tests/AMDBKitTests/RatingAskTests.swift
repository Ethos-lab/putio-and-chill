import AMDBCore
import Testing
@testable import AMDBKit

/// When the player's close asks "How was it?", and about which title (`RatingAsk`).
@Suite struct RatingAskTests {
    // A 30-minute episode: watched from 1620 s (its last 10%, at most 10 minutes).

    @Test func closingPastTheWatchedPointReachedIt() {
        #expect(RatingAsk.reachedWatched(sessionSawWatched: false, position: 1750, duration: 1800, creditsStart: nil,
                                         startedAt: 1200, watchedBefore: false))
        #expect(!RatingAsk.reachedWatched(sessionSawWatched: false, position: 1500, duration: 1800, creditsStart: nil,
                                          startedAt: 1200, watchedBefore: false))
    }

    @Test func aKnownCreditsStartIsTheWatchedPoint() {
        #expect(RatingAsk.reachedWatched(sessionSawWatched: false, position: 1500, duration: 1800, creditsStart: 1450,
                                         startedAt: 0, watchedBefore: false))
    }

    @Test func theSessionsWatchedSaveCountsAfterSeekingBack() {
        #expect(RatingAsk.reachedWatched(sessionSawWatched: true, position: 300, duration: 1800, creditsStart: nil,
                                         startedAt: 0, watchedBefore: false))
    }

    /// Watched before, opened in its credits and closed again: not this play's doing.
    @Test func aWatchedTitleJustClosedAgainDoesNotCount() {
        #expect(!RatingAsk.reachedWatched(sessionSawWatched: true, position: 1760, duration: 1800, creditsStart: nil,
                                          startedAt: 1750, watchedBefore: true))
        #expect(!RatingAsk.reachedWatched(sessionSawWatched: false, position: 10, duration: 0, creditsStart: nil,
                                          startedAt: 0, watchedBefore: true))
    }

    /// Watched before and watched again through the watched point: it counts.
    @Test func aRewatchToTheEndCounts() {
        #expect(RatingAsk.reachedWatched(sessionSawWatched: true, position: 1790, duration: 1800, creditsStart: nil,
                                         startedAt: 0, watchedBefore: true))
    }

    @Test func noLengthNoWatchedPoint() {
        #expect(!RatingAsk.reachedWatched(sessionSawWatched: false, position: 1790, duration: .nan, creditsStart: nil,
                                          startedAt: 0, watchedBefore: false))
    }

    /// Autoplay through several episodes: each one finished is held while the next starts; the close asks once, about
    /// the last one finished.
    @Test func autoplayAsksOnceAboutTheLastOneFinished() {
        var held: String?
        // E4 finished, E5 starting.
        var step = RatingAsk.onClose(finished: "e:1:2:4", held: held, nextStarting: true)
        #expect(step.ask == nil)
        held = step.hold
        // E5 finished, E6 starting.
        step = RatingAsk.onClose(finished: "e:1:2:5", held: held, nextStarting: true)
        #expect(step.ask == nil && step.hold == "e:1:2:5")
        held = step.hold
        // E6 closed a few minutes in: asks about E5.
        step = RatingAsk.onClose(finished: nil, held: held, nextStarting: false)
        #expect(step.ask == "e:1:2:5" && step.hold == nil)
    }

    @Test func theLastEpisodeWatchedToTheEndIsTheOneAsked() {
        let step = RatingAsk.onClose(finished: "e:1:2:6", held: "e:1:2:5", nextStarting: false)
        #expect(step.ask == "e:1:2:6" && step.hold == nil)
    }

    @Test func aNextEpisodeStartingBeforeTheEndKeepsTheOneHeld() {
        let step = RatingAsk.onClose(finished: nil, held: "e:1:2:5", nextStarting: true)
        #expect(step.ask == nil && step.hold == "e:1:2:5")
    }

    @Test func nothingFinishedNothingAsked() {
        let step = RatingAsk.onClose(finished: String?.none, held: nil, nextStarting: false)
        #expect(step.ask == nil && step.hold == nil)
    }
}
