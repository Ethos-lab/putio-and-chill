import AMDBCore
import Testing
@testable import AMDBKit

@MainActor @Suite struct PlaybackSessionTests {
    @Test func savesAtMostEveryTenSeconds() async {
        let putio = FakePutio()
        let session = PlaybackSession(fileID: 5, resumeFrom: 0, putio: putio, library: nil)
        for second in 0...25 { await session.tick(seconds: Double(second), duration: 1000) }
        #expect(putio.startFromSets.map(\.seconds) == [10, 20])
    }

    @Test func finishingNearTheEndResetsProgress() async {
        let putio = FakePutio()
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        let session = PlaybackSession(fileID: 5, resumeFrom: 400, putio: putio, library: library)
        await session.finish(seconds: 960, duration: 1000)
        // put.io's reset call, rather than saving 0.
        #expect(putio.startFromResets == [5])
        #expect(putio.startFromSets.isEmpty)
        #expect(library.resumeSeconds(fileID: 5) == 0)
    }

    @Test func finishingMidwaySavesPosition() async {
        let putio = FakePutio()
        let session = PlaybackSession(fileID: 5, resumeFrom: 0, putio: putio, library: nil)
        await session.finish(seconds: 512.7, duration: 1000)
        #expect(putio.startFromSets.map(\.seconds) == [512])
    }

    @Test func resumeOfferThresholdAndStreamURL() {
        let putio = FakePutio()
        #expect(PlaybackSession(fileID: 1, resumeFrom: 31, putio: putio, library: nil).shouldOfferResume)
        #expect(!PlaybackSession(fileID: 1, resumeFrom: 30, putio: putio, library: nil).shouldOfferResume)
        #expect(PlaybackSession(fileID: 1, resumeFrom: 0, putio: putio, library: nil).streamURL.absoluteString == "https://hls.test/1.m3u8")
    }

    @Test func aKnownCreditsStartMakesTheCreditsWatched() async {
        let putio = FakePutio()
        let session = PlaybackSession(fileID: 5, resumeFrom: 0, putio: putio, library: nil)
        session.creditsStart = 6480
        await session.finish(seconds: 6500, duration: 7200)
        #expect(putio.startFromResets == [5])
        #expect(putio.startFromSets.isEmpty)
    }

    @Test func withoutACreditsStartTheSamePositionIsSaved() async {
        let putio = FakePutio()
        let session = PlaybackSession(fileID: 5, resumeFrom: 0, putio: putio, library: nil)
        await session.finish(seconds: 6500, duration: 7200)
        #expect(putio.startFromSets.map(\.seconds) == [6500])
    }

    /// "How was it?" asks only when this play reached the watched point: the session remembers it, even when the
    /// player is then sought back before closing.
    @Test func theSessionRemembersThatThisPlayReachedWatched() async {
        let putio = FakePutio()
        let session = PlaybackSession(fileID: 5, resumeFrom: 0, putio: putio, library: nil)
        await session.finish(seconds: 400, duration: 1000)
        #expect(!session.reachedWatched)
        await session.finish(seconds: 960, duration: 1000)
        #expect(session.reachedWatched)
        await session.close(seconds: 300, duration: 1000)
        #expect(session.reachedWatched, "seeking back afterwards doesn't undo it")
    }

    @Test func movingOnToTheNextEpisodeCountsAsReachingWatched() async {
        let session = PlaybackSession(fileID: 5, resumeFrom: 0, putio: FakePutio(), library: nil)
        await session.markWatched(seconds: 500, duration: 1000)
        #expect(session.reachedWatched)
    }
}
