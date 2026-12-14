import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// The built-in Guest (every account has one, last in Who's watching?, never a put.io file) and the limit of 100
/// profiles (Guest not counted).
@MainActor
struct GuestProfilesTests {
    static let now = ProfilesTests.now

    func make() -> (Profiles, FakePutio) {
        let putio = FakePutio()
        return (ProfilesTests.device(putio), putio)
    }

    @Test func guestIsBuiltInAndLast() async throws {
        let (here, putio) = make()
        await here.add(ProfilesTests.profile("Me", icon: .popcorn, isMain: true))
        await here.add(ProfilesTests.profile("Sara", icon: .star))
        #expect(here.listed.map(\.name) == ["Me", "Sara", "Guest"])
        #expect(here.listed.last?.id == Profile.guestID)
        #expect(here.listed.last?.isGuest == true)
        #expect(!here.all.contains { $0.isGuest }, "not one of the stored profiles")
        #expect(here.profile(id: Profile.guestID)?.name == "Guest")
        #expect(!putio.uploads.contains { $0.hasPrefix(Profile.guestID) }, "no file in put.io")

        // Every device has it, without any file.
        let there = ProfilesTests.device(putio)
        #expect(await there.refresh(now: Self.now))
        #expect(there.listed.map(\.name) == ["Me", "Sara", "Guest"])
    }

    @Test func signedOutThereIsNoGuest() {
        let profiles = Profiles(defaults: ProfilesTests.defaults(), directory: nil)
        #expect(profiles.listed.isEmpty)
        #expect(profiles.profile(id: Profile.guestID) == nil)
    }

    @Test func guestCantBeSavedDeletedRenamedOrGivenAPhoto() async throws {
        let (here, putio) = make()
        await here.add(ProfilesTests.profile("Me", icon: .popcorn, isMain: true))
        let uploads = putio.uploads.count
        var guest = try #require(here.profile(id: Profile.guestID))
        guest.name = "Visitor"
        #expect(await here.save(guest) == false)
        #expect(await here.add(guest) == false)
        here.keep(guest)
        await here.setPhoto(Data([1, 2, 3]), for: Profile.guestID)
        await here.delete(Profile.guestID)
        #expect(putio.uploads.count == uploads)
        #expect(putio.deleted.isEmpty)
        #expect(here.profile(id: Profile.guestID)?.name == "Guest")
        #expect(here.profile(id: Profile.guestID)?.picture.photoAt == nil)
        #expect(here.photos[Profile.guestID] == nil)
        #expect(here.all.map(\.name) == ["Me"])
    }

    @Test func noProfileCanBeCalledGuest() async {
        let (here, _) = make()
        await here.add(ProfilesTests.profile("Me", icon: .popcorn, isMain: true))
        #expect(here.nameProblem("guest", excluding: nil) == "There's already a profile called Guest.")
        #expect(here.nameProblem(" GUEST ", excluding: nil) == "There's already a profile called Guest.")
        #expect(here.nameProblem("Guests", excluding: nil) == nil)
    }

    /// A main profile named after a put.io username "guest" keeps its name when it's edited.
    @Test func aMainProfileAlreadyCalledGuestKeepsItsName() async throws {
        let (here, _) = make()
        await here.add(ProfilesTests.profile("guest", icon: .popcorn, isMain: true))
        let main = try #require(here.all.first)
        #expect(here.nameProblem("guest", excluding: main.id) == nil)
        #expect(here.listed.map(\.name) == ["guest", "Guest"])
    }

    @Test func guestUsesTheDefaultsAndTheDeviceLanguage() {
        let guest = Profile.guest(language: "fr")
        #expect(guest.id == Profile.guestID)
        #expect(guest.name == "Guest")
        #expect(!guest.isMain && !guest.isKids && guest.isGuest)
        var expected = AppSettings.defaults.personal
        expected.subtitleLanguages = ["fr"]
        #expect(guest.settings == expected)
        #expect(Profile.guest(language: nil).settings == AppSettings.defaults.personal)
        #expect(Profile.guest(language: "fr").watch == ProfileWatchState())
        #expect(Profile.guest(language: "fr").imdbLink == nil)
    }

    // MARK: Up to 100

    @Test func addingStopsAtOneHundredGuestNotCounted() async throws {
        let (here, putio) = make()
        await here.add(ProfilesTests.profile("Me", icon: .popcorn, isMain: true))
        for index in 2...Profiles.maxProfiles {
            #expect(here.canAdd)
            #expect(await here.add(ProfilesTests.profile("P\(index)")))
        }
        #expect(here.all.count == 100)
        #expect(here.listed.count == 101, "and Guest")
        #expect(!here.canAdd)
        let uploads = putio.uploads.count
        #expect(await here.add(ProfilesTests.profile("One Too Many")) == false)
        #expect(here.all.count == 100)
        #expect(putio.uploads.count == uploads)
        #expect(Profiles.fullMessage == "100 profiles is the most.")
        #expect(here.problem == "100 profiles is the most.", "the editor says why")

        // Every one of them is read on another device.
        let there = ProfilesTests.device(putio)
        #expect(await there.refresh(now: Self.now))
        #expect(there.all.count == 100)
        #expect(there.listed.last?.isGuest == true)
    }

    // MARK: A profile called "Guest" from before

    @Test func aProfileCalledGuestIsReplacedByTheBuiltInOne() async throws {
        let (other, putio) = make()
        await other.add(ProfilesTests.profile("Me", icon: .popcorn, isMain: true))
        let old = ProfilesTests.profile("GUEST", icon: .star)
        await other.add(old)
        var kids = ProfilesTests.profile("guest ", icon: .paw)
        kids.kids = KidsInfo(birthYear: 2018, birthMonth: 3)
        await other.add(kids)

        let here = ProfilesTests.device(putio)
        #expect(await here.refresh(now: Self.now))
        // Kids profiles keep theirs (Kids rules are unchanged); the ordinary one is gone, its file deleted in put.io.
        #expect(here.listed.map(\.name) == ["Me", "guest ", "Guest"])
        #expect(here.listed.last?.isGuest == true)
        #expect(!here.all.contains { $0.id == old.id })
        let listing = try await ProfileStore(putio: putio).listing()
        #expect(!listing.profiles.contains { $0.id == old.id }, "deleted in put.io (it keeps it in Trash)")

        // Once: another read leaves the rest alone.
        let deletes = putio.deleted.count
        #expect(await here.refresh(now: Self.now))
        #expect(putio.deleted.count == deletes)
        #expect(here.all.count == 2)
    }

    /// A device that still has the old Guest's copy from before (offline) doesn't bring it back.
    @Test func aLocalCopyOfAnOldGuestIsDroppedToo() async throws {
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let putio = FakePutio()
        let defaults = ProfilesTests.defaults()
        let first = ProfilesTests.device(putio, directory: directory, defaults: defaults)
        await first.add(ProfilesTests.profile("Me", icon: .popcorn, isMain: true))
        let old = ProfilesTests.profile("Guest", icon: .star)
        first.keep(old)

        let again = ProfilesTests.device(putio, directory: directory, defaults: defaults)
        #expect(again.listed.map(\.name) == ["Me", "Guest"])
        #expect(again.listed.last?.isGuest == true)
        #expect(await again.refresh(now: Self.now))
        #expect(again.all.map(\.name) == ["Me"])
        let listing = try await ProfileStore(putio: putio).listing()
        #expect(!listing.profiles.contains { $0.id == old.id })
    }
}

/// Guest in the app: it records and syncs nothing, keeps positions in memory for the session only.
@MainActor
struct AppGuestTests {
    static let now = ProfilesTests.now
    static let heat = AppProfilesTests.heat
    static let severance = AppProfilesTests.severance

    func makeApp(_ putio: FakePutio = FakePutio(), tokens: [TokenKey: String] = [.putio: "p", .tmdb: "t"],
                 keychain: (any WatchLogStore)? = nil, defaults: UserDefaults = testDefaults(),
                 store: LocalStore = LocalStore(fileURL: nil), cache: LibraryCache = LibraryCache(fileURL: nil),
                 directory: URL? = nil) -> AppModel {
        AppProfilesTests().makeApp(putio, tokens: tokens, keychain: keychain, defaults: defaults, store: store, cache: cache,
                                   directory: directory)
    }

    static let withIMDb: [TokenKey: String] = [.putio: "p", .tmdb: "t", .imdb: AppProfilesTests.mainLink]

    func eventually(_ condition: () async -> Bool) async -> Bool {
        await AppProfilesTests().eventually(condition)
    }

    /// Guest can't link IMDb, and unlinking from Guest never removes main's link.
    @Test func guestNeverTouchesTheIMDbLink() async throws {
        let app = makeApp(tokens: Self.withIMDb)
        await app.startProfiles(now: Self.now)
        await app.pickProfile(Profile.guestID)
        #expect(app.isGuest)
        #expect(await app.connectIMDb("https://www.imdb.com/user/ur7654321/watchlist") != nil)
        app.disconnectIMDb()
        #expect(app.tokens.read(.imdb) == AppProfilesTests.mainLink, "main's link is still there")
        #expect(app.imdbLink == nil)
        let main = try #require(app.profiles.all.first { $0.isMain })
        await app.pickProfile(main.id)
        #expect(app.imdbLink == AppProfilesTests.mainLink)
    }

    @Test func pickingGuestStartsClean() async throws {
        let keychain = InMemoryWatchLogStore()
        let app = makeApp(tokens: Self.withIMDb, keychain: keychain)
        await app.startProfiles(now: Self.now)
        let main = try #require(app.profiles.active)
        #expect(app.imdbLink == AppProfilesTests.mainLink)
        await app.myList.toggle(Self.heat)
        await app.episodeAlerts.setFollowing(Self.severance, true)
        await app.store.update { $0.recentSearches = ["heat"]; $0.subtitleChoices[5] = .off }
        app.library.noteProgress(fileID: 5, seconds: 700)
        app.rate(key: "m:7", value: 8)
        var settings = app.settings
        settings.audioLanguage = "de"
        app.updateSettings(settings)

        await app.pickProfile(Profile.guestID)
        #expect(app.isGuest)
        #expect(app.profiles.active?.isGuest == true)
        #expect(!app.needsPicker)
        #expect(app.myList.items.isEmpty)
        #expect(app.episodeAlerts.followed.isEmpty)
        #expect(await app.store.snapshot.recentSearches.isEmpty)
        #expect(await app.store.snapshot.subtitleChoices.isEmpty)
        #expect(app.library.resumeSeconds(fileID: 5) == 0)
        #expect(app.ratings.isEmpty)
        #expect(app.settings.audioLanguage == AppSettings.defaults.audioLanguage)
        #expect(app.imdbLink == nil)
        #expect(!app.library.followsSharedWatchState)
        // Main kept what it had.
        let kept = try #require(app.profiles.all.first { $0.id == main.id })
        #expect(kept.watch.positions[5]?.seconds == 700)
        #expect(MyListLog.titles(kept.myList).map(\.tmdbID) == [7])
    }

    @Test func guestRecordsNothing() async throws {
        let putio = FakePutio()
        let keychain = CountingKeychain()
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = LibraryCache(fileURL: directory.appending(path: "library.json"))
        let app = makeApp(putio, keychain: keychain, cache: cache)
        await app.startProfiles(now: Self.now)
        // A library read, so it's saved as it changes.
        await app.library.refresh()
        #expect(app.library.lastUpdated != nil)
        await app.pickProfile(Profile.guestID)
        let uploads = putio.uploads.count
        let writes = keychain.writes

        // A whole play.
        let session = PlaybackSession(fileID: 5, resumeFrom: 0, putio: putio, library: app.library, store: app.store,
                                      watchLog: app.watchLog, retryDelay: .zero, sharesWatchState: app.library.followsSharedWatchState,
                                      recordsNothing: app.isGuest)
        await session.begin(seconds: 0)
        await session.tick(seconds: 300, duration: 1000)
        await session.finish(seconds: 400, duration: 1000)
        await session.close(seconds: 990, duration: 1000)
        // And everything else a profile keeps.
        await app.myList.toggle(Self.heat)
        await app.episodeAlerts.setFollowing(Self.severance, true)
        app.rate(key: "m:7", value: 9)
        app.markSeen(Self.heat)
        let search = SearchModel(catalog: FakeCatalog(), store: app.store, remembersSearches: { !app.isGuest })
        search.query = "heat"
        await search.commit()
        app.markAsked(key: "m:7")

        #expect(app.watchLog.entries.isEmpty)
        #expect(putio.startFromSets.isEmpty && putio.startFromResets.isEmpty)
        #expect(await app.store.snapshot.finished.isEmpty)
        #expect(app.myList.items.isEmpty)
        #expect(app.episodeAlerts.followed.isEmpty)
        #expect(app.ratings.isEmpty)
        #expect(app.rating(for: "m:7") == nil)
        #expect(await app.store.snapshot.recentSearches.isEmpty)
        #expect(!app.library.hasWatchedMark(tmdbID: 7, kind: .movie))
        #expect(!app.shouldAskToRate(key: "m:7"))

        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(60))
        app.appWillLeave()
        await app.library.saveWatchState()
        #expect(putio.uploads.count == uploads, "no profile file")
        #expect(keychain.writes == writes, "nothing synced through iCloud Keychain")
        #expect(app.library.resumeSeconds(fileID: 5) == 0 || app.library.isWatched(fileID: 5), "in memory")
        let saved = try #require(await cache.load())
        #expect(saved.allPositions[5] == nil, "the saved library has no Guest position")
        #expect(app.profiles.all.allSatisfy { $0.watch.positions[5] == nil })
    }

    @Test func resumeWorksForTheSessionOnly() async throws {
        let putio = FakePutio()
        let app = makeApp(putio)
        await app.startProfiles(now: Self.now)
        let main = try #require(app.profiles.active)
        await app.pickProfile(Profile.guestID)
        let session = PlaybackSession(fileID: 5, resumeFrom: 0, putio: putio, library: app.library, store: app.store,
                                      retryDelay: .zero, sharesWatchState: false, recordsNothing: true)
        await session.close(seconds: 512, duration: 1000)
        #expect(app.library.resumeSeconds(fileID: 5) == 512, "Resume works while Guest is in use")

        await app.pickProfile(main.id)
        #expect(app.library.resumeSeconds(fileID: 5) == 0)
        await app.pickProfile(Profile.guestID)
        #expect(app.library.resumeSeconds(fileID: 5) == 0, "gone once another profile was picked")
    }

    @Test func anotherSourceHearsNothingFromGuest() async {
        let source = FakeSource()
        let item = FakeSource.item("bbb", name: "Big Buck Bunny.mp4")
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.adoptWatchState(ProfileWatchState(), followsShared: false, inMemoryOnly: true)
        // Even told it shares the main profile's watch state, a Guest session reports nothing.
        let session = PlaybackSession(fileID: item.entry.id, resumeFrom: 0, source: source, entry: item.entry,
                                      library: library, sharesWatchState: true, recordsNothing: true)
        await session.begin(seconds: 0)
        await session.tick(seconds: 20, duration: 600)
        await session.close(seconds: 590, duration: 600)
        #expect(source.reports.isEmpty)
    }

    @Test func aPutioSessionForGuestSendsNothingEvenIfShared() async {
        let putio = FakePutio()
        let keychain = InMemoryWatchLogStore()
        let log = WatchLogSync(store: keychain, deviceName: "Test")
        log.use(account: "putio-1")
        let store = LocalStore(fileURL: nil)
        let library = LibraryIndex(store: store)
        library.configure(putio: putio, catalog: nil)
        let session = PlaybackSession(fileID: 5, resumeFrom: 0, putio: putio, library: library, store: store,
                                      watchLog: log, retryDelay: .zero, sharesWatchState: true, recordsNothing: true)
        await session.close(seconds: 990, duration: 1000)
        #expect(putio.startFromSets.isEmpty && putio.startFromResets.isEmpty)
        #expect(log.entries.isEmpty)
        #expect(await store.snapshot.finished.isEmpty)
    }

    @Test func autoCleanIgnoresGuest() async throws {
        let app = makeApp()
        await app.startProfiles(now: Self.now)
        await app.pickProfile(Profile.guestID)
        app.library.noteProgress(fileID: 5, seconds: 900)
        #expect(!app.autoCleanInProgress().contains(5), "a Guest's play doesn't hold a file back")
        #expect(!app.profiles.all.contains { $0.isGuest })
    }

    /// A Guest picked on this device is never remembered: the next launch asks Who's watching? and starts clean.
    @Test func theNextLaunchAfterGuestAsksAgainAndStartsClean() async throws {
        let putio = FakePutio()
        let defaults = testDefaults()
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let app = makeApp(putio, defaults: defaults, directory: directory)
        await app.startProfiles(now: Self.now)
        let main = try #require(app.profiles.active)
        await app.pickProfile(main.id)
        await app.pickProfile(Profile.guestID)
        app.library.noteProgress(fileID: 5, seconds: 700)
        #expect(app.profiles.rememberedID == nil)

        let next = makeApp(putio, defaults: defaults, directory: directory)
        #expect(!next.isGuest)
        #expect(next.library.resumeSeconds(fileID: 5) == 0)
        await next.startProfiles(now: Self.now)
        #expect(next.needsPicker)
        #expect(!next.isGuest)
    }

    // MARK: The failure screen

    /// "Continue as Guest" after "Couldn't load your profiles.": nothing of the main profile's shows, nothing is synced.
    @Test func continueAsGuestFromTheFailureScreen() async throws {
        let putio = FakePutio()
        let keychain = CountingKeychain()
        let first = makeApp(putio)
        await first.startProfiles(now: Self.now)

        // What the app has before profiles (the main profile's, as put.io and this device know it).
        let app = makeApp(putio, tokens: Self.withIMDb, keychain: keychain)
        #expect(app.imdbLink == AppProfilesTests.mainLink)
        await app.myList.toggle(Self.heat)
        app.library.noteProgress(fileID: 5, seconds: 700)
        putio.failsListing = true
        await app.startProfiles(now: Self.now)
        #expect(app.profileLoading == .failed)
        #expect(app.showsProfilesLoading)
        let uploads = putio.uploads.count
        let writes = keychain.writes

        await app.continueAsGuest()
        #expect(app.isGuest)
        #expect(!app.showsProfilesLoading)
        #expect(!app.needsPicker)
        #expect(app.myList.items.isEmpty)
        #expect(app.library.resumeSeconds(fileID: 5) == 0)
        #expect(app.imdbLink == nil)
        #expect(!app.imdbWatchlist.isConnected)

        // What runs under the screen and when the app comes back syncs nothing as Guest.
        await app.refreshContinueWatching()
        await app.syncIMDb(force: true)
        await app.myList.sync()
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(60))
        #expect(app.myList.items.isEmpty)
        #expect(app.library.resumeSeconds(fileID: 5) == 0)
        #expect(putio.uploads.count == uploads)
        #expect(keychain.writes == writes)

        // put.io answers later: the pick stands.
        putio.failsListing = false
        await app.retryProfiles()
        #expect(app.isGuest)
        #expect(!app.needsPicker)
    }

    /// Add Profile and Manage Profiles wait for the profile list (put.io's, or this device's copies): a profile added
    /// before a fresh account's were read would stop the main profile being made.
    @Test func addingAndManagingWaitForTheProfileList() async throws {
        let putio = FakePutio()
        putio.failsListing = true
        let app = makeApp(putio)
        #expect(!app.canManageProfiles)
        await app.startProfiles(now: Self.now)
        #expect(app.profileLoading == .failed)
        await app.continueAsGuest()
        #expect(app.isGuest)
        #expect(!app.canManageProfiles)
        // put.io answers: the main profile is made, and profiles can be added.
        putio.failsListing = false
        await app.retryProfiles()
        #expect(app.profiles.all.contains { $0.isMain })
        #expect(app.canManageProfiles)
    }

    @Test func thisDevicesCopiesAreEnoughToManageProfiles() async throws {
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let putio = FakePutio()
        let defaults = testDefaults()
        let first = makeApp(putio, defaults: defaults, directory: directory)
        await first.startProfiles(now: Self.now)
        putio.failsListing = true
        let again = makeApp(putio, defaults: defaults, directory: directory)
        #expect(again.canManageProfiles, "this device's copies have the main profile")
    }

    /// Who's watching? always asks once the profiles are read: Guest is a second choice.
    @Test func withOneProfileGuestIsASecondChoice() async throws {
        let app = makeApp()
        app.asksWhoIsWatchingEveryLaunch = true
        await app.startProfiles(now: Self.now)
        #expect(app.profiles.all.count == 1)
        #expect(app.profiles.listed.count == 2)
        #expect(app.needsPicker)
    }

    /// Kids rules still apply: the PIN is asked to leave a Kids profile for Guest (`needsPinToLeave`), and Guest is
    /// never a Kids profile.
    @Test func guestIsNeverAKidsProfile() async throws {
        let app = makeApp()
        await app.startProfiles(now: Self.now)
        await app.pickProfile(Profile.guestID)
        #expect(!app.isKidsActive)
        #expect(app.activeKids == nil)
    }

    // MARK: No connection

    /// Apple TV with no connection: the loading screen gives up after a while (15 s) rather than waiting for put.io.
    @Test func theLoadingGivesUpAfterTheLimitWithoutCopies() async throws {
        let putio = FakePutio()
        let first = makeApp(putio)
        await first.startProfiles(now: Self.now)
        let app = makeApp(putio)
        app.profilesLoadLimit = .milliseconds(200)
        putio.listDelay = .seconds(5)
        let started = ContinuousClock.now
        await app.startProfiles(now: Self.now)
        #expect(ContinuousClock.now - started < .seconds(3))
        #expect(app.profileLoading == .failed)
        #expect(app.showsProfilesLoading)
    }

    @Test func theLoadingGivesUpAfterTheLimitWithCopies() async throws {
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let putio = FakePutio()
        let defaults = testDefaults()
        let app = makeApp(putio, defaults: defaults, directory: directory)
        app.asksWhoIsWatchingEveryLaunch = true
        await app.startProfiles(now: Self.now)
        await app.profiles.add(Profile(name: "Sara", icon: .star, isMain: false, settings: app.settings.personal, now: Self.now))

        let tv = makeApp(putio, defaults: defaults, directory: directory)
        tv.asksWhoIsWatchingEveryLaunch = true
        tv.profilesLoadLimit = .milliseconds(200)
        putio.listDelay = .seconds(5)
        let started = ContinuousClock.now
        await tv.startProfiles(now: Self.now)
        #expect(ContinuousClock.now - started < .seconds(3))
        #expect(tv.profileLoading == .ready)
        #expect(tv.needsPicker, "Who's watching? from this device's copies")
        #expect(tv.profiles.listed.map(\.name).suffix(2) == ["Sara", "Guest"])
    }

    /// The limit is on no progress, not the whole read: 13 profiles read slowly but steadily (each file under the
    /// limit, all of them well past it) still load.
    @Test func aSlowButSteadyReadIsNotCutOff() async throws {
        let putio = FakePutio()
        let first = makeApp(putio)
        await first.startProfiles(now: Self.now)
        for number in 1...12 {
            await first.profiles.add(Profile(name: "P\(number)", icon: .star, isMain: false,
                                             settings: first.settings.personal, now: Self.now))
        }
        let app = makeApp(putio)
        app.profilesLoadLimit = .milliseconds(300)
        putio.dataDelay = .milliseconds(150)
        let started = ContinuousClock.now
        await app.startProfiles(now: Self.now)
        #expect(ContinuousClock.now - started > .milliseconds(300), "longer than the limit in all")
        #expect(app.profileLoading == .ready)
        #expect(app.profiles.all.count == 13)
    }

    /// A read that stops moving partway (a profile file never comes) still gives up after the limit.
    @Test func aReadThatStallsGivesUp() async throws {
        let putio = FakePutio()
        let first = makeApp(putio)
        await first.startProfiles(now: Self.now)
        let app = makeApp(putio)
        app.profilesLoadLimit = .milliseconds(200)
        putio.dataDelay = .seconds(5)
        let started = ContinuousClock.now
        await app.startProfiles(now: Self.now)
        #expect(ContinuousClock.now - started < .seconds(3))
        #expect(app.profileLoading == .failed)
    }

    @Test func aSlowAccountLookupCountsTowardsTheLimit() async throws {
        let putio = FakePutio()
        let first = makeApp(putio)
        await first.startProfiles(now: Self.now)
        let app = makeApp(putio)
        app.profilesLoadLimit = .milliseconds(200)
        putio.accountDelays = [.seconds(5)]
        let started = ContinuousClock.now
        await app.startProfiles(now: Self.now)
        #expect(ContinuousClock.now - started < .seconds(3))
    }
}

@MainActor
struct GuestRecordsTests {
    @Test func searchesArentRememberedWhenTold() async {
        let store = LocalStore(fileURL: nil)
        let search = SearchModel(catalog: FakeCatalog(), store: store, remembersSearches: { false })
        search.query = "heat"
        await search.commit()
        #expect(await store.snapshot.recentSearches.isEmpty)
        let remembering = SearchModel(catalog: FakeCatalog(), store: store)
        remembering.query = "heat"
        await remembering.commit()
        #expect(await store.snapshot.recentSearches == ["heat"])
    }

    @Test func subtitleChoicesArentRememberedWhenTold() async {
        let store = LocalStore(fileURL: nil)
        let context = SubtitleContext(fileID: 5, fileName: "Heat.mkv", title: "Heat", tmdbID: 7, kind: .movie, season: nil, episode: nil)
        let finder = SubtitleFinder(context: context, service: nil, store: store, cache: SubtitleFileCache(directory: nil),
                                    language: "en", remembersChoices: false)
        await finder.turnOff()
        #expect(await store.snapshot.subtitleChoices.isEmpty)
        #expect(finder.choice == .off, "still off for this play")
    }

    @Test func myListKeepsNothingWhenTold() async {
        let store = LocalStore(fileURL: nil)
        let keychain = CountingKeychain()
        let list = MyList(store: store, synced: keychain)
        await list.use(account: "mylist.guest", changes: [], keepsNothing: true)
        await list.toggle(AppProfilesTests.heat)
        await list.sync()
        #expect(list.items.isEmpty)
        #expect(keychain.writes.isEmpty)
        await list.use(account: "mylist", changes: [])
        await list.toggle(AppProfilesTests.heat)
        #expect(list.items.map(\.tmdbID) == [7])
    }
}

/// An iCloud Keychain stand-in that tells which items were written.
final class CountingKeychain: WatchLogStore, @unchecked Sendable {
    private let inner = InMemoryWatchLogStore()
    private let lock = NSLock()
    private var written: [String] = []
    var writes: [String] { lock.withLock { written } }
    func read(account: String) -> Data? { inner.read(account: account) }
    func write(_ data: Data, account: String) {
        lock.withLock { written.append(account) }
        inner.write(data, account: account)
    }
}
