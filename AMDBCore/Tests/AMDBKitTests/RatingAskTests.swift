import AMDBCore
import Foundation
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

    // MARK: The title held for the next player (`RatingHold`)

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    /// Autoplay: the next episode of the same show starts moments later and takes the title held for its close.
    @Test func theNextEpisodeOfTheSameShowTakesTheHeldTitle() {
        var hold = RatingHold<String>()
        hold.hold("e:1:2:4", show: 1, at: now)
        #expect(hold.take(startingShow: 1, at: now.addingTimeInterval(5)) == "e:1:2:4")
        #expect(hold.isEmpty, "taken once")
    }

    /// Another show (or a movie) starts instead: the held title isn't carried to that unrelated player's close.
    @Test func anotherShowStartingDropsTheHeldTitle() {
        var hold = RatingHold<String>()
        hold.hold("e:1:2:4", show: 1, at: now)
        #expect(hold.take(startingShow: 2, at: now.addingTimeInterval(5)) == nil)
        #expect(hold.isEmpty, "let go: not asked later out of context")
        hold.hold("e:1:2:4", show: 1, at: now)
        #expect(hold.take(startingShow: nil, at: now.addingTimeInterval(5)) == nil, "an unmatched file")
        #expect(hold.isEmpty)
    }

    /// Held long ago (the next player never started and nothing asked): not carried.
    @Test func aTitleHeldLongAgoIsNotCarried() {
        var hold = RatingHold<String>()
        hold.hold("e:1:2:4", show: 1, at: now)
        #expect(hold.take(startingShow: 1, at: now.addingTimeInterval(RatingHold<String>.maxAge + 1)) == nil)
        #expect(hold.isEmpty)
    }

    /// The next player doesn't start after all (its resume prompt cancelled, its versions closed, its stream not
    /// found): the held title is let go to be asked about now, once.
    @Test func theNextNotStartingReleasesTheHeldTitleOnce() {
        var hold = RatingHold<String>()
        hold.hold("e:1:2:4", show: 1, at: now)
        #expect(hold.release(at: now.addingTimeInterval(60)) == "e:1:2:4")
        #expect(hold.release(at: now.addingTimeInterval(60)) == nil, "asked once")
        #expect(hold.take(startingShow: 1, at: now) == nil, "nothing left for a later player")
    }

    /// A resume prompt left up for hours, then cancelled: the episode finished before it isn't asked about then, out
    /// of context. It's let go.
    @Test func aTitleHeldLongAgoIsNotReleased() {
        var hold = RatingHold<String>()
        hold.hold("e:1:2:4", show: 1, at: now)
        #expect(hold.release(at: now.addingTimeInterval(RatingHold<String>.maxAge + 1)) == nil)
        #expect(hold.isEmpty)
        hold.hold("e:1:2:5", show: 1, at: now)
        #expect(hold.release(at: now.addingTimeInterval(RatingHold<String>.maxAge - 1)) == "e:1:2:5")
    }

    /// A newer finished title replaces the one held; a profile switch drops it.
    @Test func theNewestHeldWinsAndDropLetsGo() {
        var hold = RatingHold<String>()
        hold.hold("e:1:2:4", show: 1, at: now)
        hold.hold("e:1:2:5", show: 1, at: now.addingTimeInterval(1800))
        #expect(hold.take(startingShow: 1, at: now.addingTimeInterval(1805)) == "e:1:2:5")
        hold.hold("e:1:2:6", show: 1, at: now)
        hold.drop()
        #expect(hold.release(at: now) == nil)
    }

    // MARK: When the card shows (`RatingAsk.canShowNow`)

    /// Something already presented (Settings, Versions, Fix Match, Add Source) or a player open: the card waits.
    @Test func theCardWaitsWhileSomethingElseIsUp() {
        #expect(RatingAsk.canShowNow(somethingPresented: false, playerOpen: false))
        #expect(!RatingAsk.canShowNow(somethingPresented: true, playerOpen: false))
        #expect(!RatingAsk.canShowNow(somethingPresented: false, playerOpen: true))
    }

    /// A card waiting (or up) for one profile isn't shown to, or saved for, another.
    @Test func aCardIsOnlyForTheProfileItWasAskedFor() {
        #expect(RatingAsk.isStillFor(askedFor: "alex", active: "alex"))
        #expect(!RatingAsk.isStillFor(askedFor: "alex", active: "sam"))
        #expect(!RatingAsk.isStillFor(askedFor: nil, active: "alex"), "asked signed out, then signed in")
        #expect(RatingAsk.isStillFor(askedFor: nil, active: nil))
    }

    // MARK: What the card names (`RatingAsk.titleLine`)

    /// The movie by itself; an episode as "Show · S2 E4 · name", the name left out until it's known.
    @Test func theCardNamesTheMovieOrTheEpisode() {
        #expect(RatingAsk.titleLine(title: "Furiosa", season: nil, episode: nil, episodeName: nil) == "Furiosa")
        #expect(RatingAsk.titleLine(title: "Severance", season: 2, episode: 4, episodeName: "Woe's Hollow")
            == "Severance · S2 E4 · Woe's Hollow")
        #expect(RatingAsk.titleLine(title: "Severance", season: 2, episode: 4, episodeName: nil) == "Severance · S2 E4")
        #expect(RatingAsk.titleLine(title: "Severance", season: 2, episode: 4, episodeName: "") == "Severance · S2 E4")
        #expect(RatingAsk.titleLine(title: "Severance", season: 2, episode: nil, episodeName: "x") == "Severance")
    }
}
