import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@MainActor
@Suite struct SurpriseSeenTests {
    @Test func seenIsWatchedMarkedOrRatedHere() async {
        let app = AppProfilesTests().makeApp()
        await app.startProfiles(now: ProfilesTests.now)
        app.rate(key: "m:7", value: 8)
        app.rate(key: "e:95396:2:4", value: 9)
        app.markSeen(CatalogItem(tmdbID: 11, mediaType: .movie, title: "Up"))
        app.markSeen(CatalogItem(tmdbID: 12, mediaType: .tv, title: "Bluey"))
        let seen = app.surpriseSeen()
        #expect(seen.isSuperset(of: ["movie-7", "tv-95396", "movie-11", "tv-12"]))
        #expect(app.library.exportWatchState().titles["m:11"]?.watched == true, "marked for this profile")
        #expect(app.library.exportWatchState().titles["t:12"]?.watched == true)
    }

    @Test func showKeysParse() {
        #expect(TitleMarks.showKey(tmdbID: 12) == "t:12")
        let parsed = TitleMarks.parse("t:12")
        #expect(parsed?.tmdbID == 12)
        #expect(parsed?.kind == .tv)
        #expect(parsed?.season == nil)
    }

    @Test func waitingForHistoryReturnsAtOnceWhenNothingIsRead() async {
        let app = AppProfilesTests().makeApp()
        let start = ContinuousClock.now
        await app.waitForWatchHistory(atMost: .seconds(3))
        #expect(ContinuousClock.now - start < .milliseconds(500))
    }
}
