import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// Personal settings changed here stay changed: through the 30-second check, coming back to the app (a read of put.io)
/// and a relaunch, for the main profile and another one (tester report on build 53).
extension AppProfilesTests {
    private func changeSubtitles(_ app: AppModel, to code: String) {
        var settings = app.settings
        settings.subtitleLanguage = code
        settings.oneTapGet = !settings.oneTapGet
        app.updateSettings(settings)
    }

    @Test(arguments: [true, false])
    func aSettingChangedHereSurvivesARefreshASaveAndARelaunch(main: Bool) async throws {
        let putio = FakePutio()
        let defaults = testDefaults()
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = makeApp(putio, defaults: defaults, directory: directory)
        await app.startProfiles(now: Self.now)
        if !main {
            let sara = self.sara(app)
            await app.profiles.add(sara)
            await app.switchProfile(to: sara.id)
        }
        let oneTap = !app.settings.oneTapGet
        changeSubtitles(app, to: "en")
        await app.refreshProfiles(force: true, now: Self.now.addingTimeInterval(10))
        #expect(app.settings.subtitleLanguage == "en", "coming back to the app")
        #expect(app.settings.oneTapGet == oneTap)
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(40), throttled: true)
        #expect(app.settings.subtitleLanguage == "en", "the 30-second check")
        await app.refreshProfiles(force: true, now: Self.now.addingTimeInterval(50))
        #expect(app.settings.subtitleLanguage == "en", "coming back again")
        let inPutio = try #require(try await ProfileStore(putio: putio).list().first { $0.id == app.profiles.activeID })
        #expect(inPutio.settings.subtitleLanguage == "en")

        let relaunched = makeApp(putio, defaults: defaults, directory: directory)
        #expect(relaunched.settings.subtitleLanguage == "en", "at launch")
        await relaunched.startProfiles(now: Self.now.addingTimeInterval(100))
        #expect(relaunched.settings.subtitleLanguage == "en", "after the profiles start")
        #expect(relaunched.settings.oneTapGet == oneTap)
    }

    /// Changed, then the app quits before any save: the next launch keeps the change and saves it.
    @Test(arguments: [true, false])
    func aSettingChangedJustBeforeQuittingSurvivesARelaunch(main: Bool) async throws {
        let putio = FakePutio()
        let defaults = testDefaults()
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = makeApp(putio, defaults: defaults, directory: directory)
        await app.startProfiles(now: Self.now)
        if !main {
            let sara = self.sara(app)
            await app.profiles.add(sara)
            await app.switchProfile(to: sara.id)
        }
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(30))
        changeSubtitles(app, to: "en")

        let relaunched = makeApp(putio, defaults: defaults, directory: directory)
        await relaunched.startProfiles(now: Self.now.addingTimeInterval(100))
        #expect(relaunched.settings.subtitleLanguage == "en")
        let inPutio = try #require(try await ProfileStore(putio: putio).list().first { $0.id == relaunched.profiles.activeID })
        #expect(inPutio.settings.subtitleLanguage == "en")
    }
}

extension AppProfilesTests {
    /// Another profile's IMDb link is its own through the 30-second check, coming back, a relaunch and another device
    /// (tester report on build 53: the link is per profile in the model; the fix made it findable in Settings).
    @Test func anotherProfilesIMDbLinkSurvivesASaveARelaunchAndAnotherDevice() async throws {
        let putio = FakePutio()
        let defaults = testDefaults()
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = makeApp(putio, tokens: [.putio: "p", .tmdb: "t", .imdb: Self.mainLink], defaults: defaults, directory: directory)
        await app.startProfiles(now: Self.now)
        let sara = self.sara(app)
        await app.profiles.add(sara)
        await app.switchProfile(to: sara.id, now: Self.now.addingTimeInterval(5))
        #expect(await app.connectIMDb(Self.saraLink, now: Self.now.addingTimeInterval(10)) == nil)
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(40), throttled: true)
        #expect(app.imdbLink == Self.saraLink, "30 s")
        await app.refreshProfiles(force: true, now: Self.now.addingTimeInterval(50))
        #expect(app.imdbLink == Self.saraLink, "refresh")
        #expect(app.imdbWatchlist.isConnected)
        let relaunched = makeApp(putio, tokens: [.putio: "p", .tmdb: "t", .imdb: Self.mainLink], defaults: defaults, directory: directory)
        #expect(relaunched.imdbLink == Self.saraLink, "at launch")
        #expect(relaunched.imdbWatchlist.isConnected, "at launch")
        await relaunched.startProfiles(now: Self.now.addingTimeInterval(100))
        #expect(relaunched.imdbLink == Self.saraLink, "after start")
        #expect(relaunched.imdbWatchlist.isConnected, "after start")
        let other = makeApp(putio, tokens: [.putio: "p", .tmdb: "t", .imdb: Self.mainLink])
        await other.startProfiles(now: Self.now.addingTimeInterval(200))
        await other.switchProfile(to: sara.id, now: Self.now.addingTimeInterval(205))
        #expect(other.imdbLink == Self.saraLink, "another device")
        #expect(other.imdbWatchlist.isConnected, "another device")
    }
}
