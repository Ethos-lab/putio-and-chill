import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@MainActor
@Suite struct KidsGateTests {
    static let now = ProfilesTests.now
    /// Born in January ten years ago: 10 today, whatever today is.
    static let born = Calendar(identifier: .gregorian).component(.year, from: Date()) - 10

    static func movie(_ id: Int) -> CatalogItem { CatalogItem(tmdbID: id, mediaType: .movie, title: "M\(id)") }

    func kidsApp(_ putio: FakePutio = FakePutio(), defaults: UserDefaults = testDefaults(),
                 accounts: [String: FakePutio] = [:]) async -> (AppModel, Profile) {
        let app = AppProfilesTests().makeApp(putio, defaults: defaults, accounts: accounts)
        await app.startProfiles(now: Self.now)
        var kids = Profile(name: "Kids", icon: .paw, isMain: false, settings: app.settings.personal, now: Self.now)
        kids.kids = KidsInfo(birthYear: Self.born, birthMonth: 1)
        kids.imdbLink = "https://www.imdb.com/user/ur1/watchlist"
        await app.profiles.add(kids)
        return (app, kids)
    }

    @Test func onlyAllowedTitlesShowInAKidsProfile() async {
        let (app, kids) = await kidsApp()
        app.certifications.note(AgeRating(certification: "PG", country: "US"), for: TitleRef(tmdbID: 1, kind: .movie))
        app.certifications.note(AgeRating(certification: "PG-13", country: "US"), for: TitleRef(tmdbID: 2, kind: .movie))
        app.certifications.note(nil, for: TitleRef(tmdbID: 3, kind: .movie))
        let items = (1...4).map(Self.movie)
        #expect(app.kidsVisible(items) == items, "an ordinary profile sees everything")
        #expect(!app.isKidsActive)

        await app.switchProfile(to: kids.id)
        #expect(app.isKidsActive)
        #expect(app.kidsAge() == 10)
        #expect(app.kidsVisible(items).map(\.tmdbID) == [1], "PG yes; PG-13, unrated and not known yet: no")
        #expect(app.kidsAccess(TitleRef(tmdbID: 4, kind: .movie)) == .checking)
        #expect(app.kidsAccess(TitleRef(tmdbID: 2, kind: .movie)) == .hidden)
        #expect(app.kidsAccess(nil) == .hidden)
        let person = CatalogItem(tmdbID: 9, mediaType: .person, title: "P")
        #expect(app.kidsVisible([person]) == [person])
    }

    @Test func kidsCheckingIsTrueOnlyWhileAShownTitlesRatingIsUnknownInAKidsProfile() async {
        let (app, kids) = await kidsApp()
        app.certifications.note(AgeRating(certification: "PG", country: "US"), for: TitleRef(tmdbID: 1, kind: .movie))
        app.certifications.note(AgeRating(certification: "R", country: "US"), for: TitleRef(tmdbID: 2, kind: .movie))
        app.certifications.note(nil, for: TitleRef(tmdbID: 3, kind: .movie))
        let unknown = Self.movie(4)
        #expect(!app.kidsChecking([unknown]), "an ordinary profile never waits for a rating")
        #expect(!app.kidsChecking([unknown], ref: { TitleRef($0) }))

        await app.switchProfile(to: kids.id)
        #expect(!app.kidsChecking([Self.movie(1), Self.movie(2), Self.movie(3)]), "allowed, too old and unrated are all known")
        #expect(app.kidsChecking([Self.movie(1), unknown]))
        #expect(!app.kidsChecking([CatalogItem]()))
        let person = CatalogItem(tmdbID: 9, mediaType: .person, title: "P")
        #expect(!app.kidsChecking([person]), "people have no rating to wait for")
        // The ref form: no title at all is hidden, not checking.
        #expect(!app.kidsChecking([1, 2], ref: { _ in nil as TitleRef? }))
        #expect(app.kidsChecking([1, 4], ref: { TitleRef(tmdbID: $0, kind: .movie) }))
        app.certifications.note(AgeRating(certification: "G", country: "US"), for: TitleRef(tmdbID: 4, kind: .movie))
        #expect(!app.kidsChecking([1, 4], ref: { TitleRef(tmdbID: $0, kind: .movie) }), "known once it lands")
    }

    @Test func libraryFilesShowOnlyWhenMatchedAndAllowed() async {
        let (app, kids) = await kidsApp()
        app.certifications.note(AgeRating(certification: "G", country: "US"), for: TitleRef(tmdbID: 1, kind: .movie))
        app.certifications.note(AgeRating(certification: "TV-Y7", country: "US"), for: TitleRef(tmdbID: 5, kind: .tv))
        await app.switchProfile(to: kids.id)
        let movie = LibraryEntry(file: PutioFile(id: 11, name: "Up.mkv", fileType: "VIDEO", size: 1),
                                 match: LibraryMatch(tmdbID: 1, mediaType: .movie, season: nil, episode: nil, confidence: 1),
                                 folderName: nil)
        let episode = LibraryEntry(file: PutioFile(id: 12, name: "Bluey.S01E01.mkv", fileType: "VIDEO", size: 1),
                                   match: LibraryMatch(tmdbID: 5, mediaType: .tv, season: 1, episode: 1, confidence: 1),
                                   folderName: nil)
        let unmatched = LibraryEntry(file: PutioFile(id: 13, name: "home video.mkv", fileType: "VIDEO", size: 1),
                                     match: nil, folderName: nil)
        #expect(app.kidsVisible([movie, episode, unmatched]).map(\.id) == [11, 12], "an episode goes by its show's rating")
    }

    @Test func aKidsProfileHasNoGetAndNoIMDb() async {
        let (app, kids) = await kidsApp()
        var other = Profile(name: "Other", icon: .paw, isMain: false, settings: app.settings.personal, now: Self.now)
        other.imdbLink = "https://www.imdb.com/user/ur2345678/watchlist"
        await app.profiles.add(other)
        app.overrideReleaseSearcher(ReleaseAggregator(providers: []))
        await app.switchProfile(to: other.id)
        #expect(app.canGet)
        #expect(app.imdbLink == other.imdbLink)
        #expect(app.imdbWatchlist.isConnected)
        #expect(app.watchHistory.isLinked)

        await app.switchProfile(to: kids.id)
        #expect(!app.canGet)
        #expect(app.imdbLink == nil)
        #expect(!app.imdbWatchlist.isConnected, "the watchlist is configured with no link")
        #expect(!app.watchHistory.isLinked, "so is the history")
        if case .failed = await app.smartGet(.movie(imdbID: "tt1", title: "Up", year: nil), target: TransferTarget(tmdbID: 1, kind: .movie, title: "Up", posterPath: nil, backdropPath: nil, season: nil, episode: nil)) {} else {
            Issue.record("Smart Get must refuse in a Kids profile")
        }

        await app.switchProfile(to: other.id)
        #expect(app.canGet, "an ordinary profile gets Get back")
        #expect(app.imdbLink == other.imdbLink)
        #expect(app.imdbWatchlist.isConnected)
        #expect(app.watchHistory.isLinked)
    }

    @Test func aProfileWithOnlyUnreadableKidsDataStaysRestricted() async {
        let (app, _) = await kidsApp()
        var odd = Profile(name: "Odd", icon: .paw, isMain: false, settings: app.settings.personal, now: Self.now)
        odd.unreadKids = Data("{\"from\":\"a newer build\"}".utf8)
        await app.profiles.add(odd)
        app.certifications.note(AgeRating(certification: "G", country: "US"), for: TitleRef(tmdbID: 1, kind: .movie))
        await app.switchProfile(to: odd.id)
        #expect(app.isKidsActive)
        #expect(app.kidsAge() == 0)
        #expect(app.kidsVisible([Self.movie(1), Self.movie(2)]).map(\.tmdbID) == [1], "age 0: G only")
        #expect(app.kidsVisible([Self.movie(2)]).isEmpty, "unknown rating: hidden")
        #expect(!app.canGet)
    }

    @Test func kidsAllowedWaitsForTheLookups() async {
        let (app, kids) = await kidsApp()
        await app.switchProfile(to: kids.id)
        // FakeCatalog has no ratings: every lookup answers "none", so nothing is allowed.
        #expect(await app.kidsAllowed([Self.movie(1), Self.movie(2)]).isEmpty)
        #expect(app.kidsAccess(TitleRef(tmdbID: 1, kind: .movie)) == .hidden)
    }

    @Test func kidsAllowedWithARefWaitsForTheLookupsAndFilters() async {
        let (app, kids) = await kidsApp()
        let refs = [TitleRef(tmdbID: 1, kind: .movie), TitleRef(tmdbID: 2, kind: .movie), nil]
        #expect(await app.kidsAllowed(refs) { $0 } == refs, "an ordinary profile: unchanged")
        #expect(app.kidsAccess(TitleRef(tmdbID: 2, kind: .movie)) == .allowed)

        app.certifications.note(AgeRating(certification: "G", country: "US"), for: TitleRef(tmdbID: 1, kind: .movie))
        await app.switchProfile(to: kids.id)
        #expect(app.kidsAccess(TitleRef(tmdbID: 2, kind: .movie)) == .checking, "not looked up yet")
        // 2 is looked up (FakeCatalog: no rating, so hidden); nil has no title to check.
        #expect(await app.kidsAllowed(refs) { $0 } == [TitleRef(tmdbID: 1, kind: .movie)])
        #expect(app.kidsAccess(TitleRef(tmdbID: 2, kind: .movie)) == .hidden, "the lookup answered")
    }

    @Test func aKidsProfileWhoseCopyIsntReadYetStaysRestricted() async {
        let defaults = testDefaults()
        let putio = FakePutio()
        let (app, kids) = await kidsApp(putio, defaults: defaults)
        await app.switchProfile(to: kids.id)
        #expect(app.isKidsActive)

        // Launched again with no copies on the device (none kept in tests), before put.io's profiles are read.
        let relaunched = AppProfilesTests().makeApp(putio, defaults: defaults)
        #expect(!relaunched.profiles.all.contains { $0.id == kids.id }, "its copy isn't here")
        #expect(relaunched.isKidsActive, "fails closed: still a Kids profile")
        #expect(relaunched.kidsAge() == 0, "the most restrictive age until it's read")
        relaunched.certifications.note(AgeRating(certification: "G", country: "US"), for: TitleRef(tmdbID: 1, kind: .movie))
        relaunched.certifications.note(AgeRating(certification: "PG", country: "US"), for: TitleRef(tmdbID: 2, kind: .movie))
        #expect(relaunched.kidsVisible([Self.movie(1), Self.movie(2), Self.movie(3)]).map(\.tmdbID) == [1])
        #expect(!relaunched.canGet)
        #expect(relaunched.imdbLink == nil)

        await relaunched.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(relaunched.isKidsActive)
        #expect(relaunched.kidsAge() == 10, "the profile's own age once it's read")
    }

    @Test func anOrdinaryProfileWhoseCopyIsntReadYetIsntRestricted() async {
        let defaults = testDefaults()
        let putio = FakePutio()
        let (app, _) = await kidsApp(putio, defaults: defaults)
        let other = Profile(name: "Other", icon: .paw, isMain: false, settings: app.settings.personal, now: Self.now)
        await app.profiles.add(other)
        await app.switchProfile(to: other.id)
        #expect(!app.isKidsActive)

        let relaunched = AppProfilesTests().makeApp(putio, defaults: defaults)
        #expect(!relaunched.profiles.all.contains { $0.id == other.id })
        #expect(!relaunched.isKidsActive)
        #expect(relaunched.kidsVisible([Self.movie(3)]).map(\.tmdbID) == [3])
    }

    @Test func pinChecksAndLocksAfterFiveWrongTries() async {
        let defaults = testDefaults()
        let (app, _) = await kidsApp(defaults: defaults)
        #expect(app.checkKidsPin("1234", now: Self.now) == .noPin)
        #expect(await app.setKidsPin("1234", now: Self.now))
        #expect(app.hasKidsPin)
        #expect(app.profiles.all.first(where: \.isMain)?.kidsPinMatches("1234") == true)
        #expect(app.checkKidsPin("1234", now: Self.now) == .correct)
        for left in [4, 3, 2, 1] { #expect(app.checkKidsPin("0000", now: Self.now) == .wrong(triesLeft: left)) }
        #expect(app.checkKidsPin("0000", now: Self.now) == .locked(seconds: 60))
        #expect(app.checkKidsPin("1234", now: Self.now.addingTimeInterval(10)) == .locked(seconds: 50), "even the right one")
        let relaunched = AppProfilesTests().makeApp(FakePutio(), defaults: defaults)
        #expect(relaunched.kidsPinLockedSeconds(now: Self.now.addingTimeInterval(30)) == 30)
        #expect(app.checkKidsPin("1234", now: Self.now.addingTimeInterval(61)) == .correct)
    }

    @Test func deletingTheOnlyKidsProfileClearsThePin() async {
        let (app, kids) = await kidsApp()
        #expect(await app.setKidsPin("1234", now: Self.now))
        for _ in 0..<5 { _ = app.checkKidsPin("0000", now: Self.now) }
        #expect(!app.deletingNeedsNewKidsPin(kids.id), "no other Kids profile is left")
        #expect(await app.deleteProfile(kids.id))
        #expect(!app.hasKidsPin)
        #expect(app.kidsPinState == .notSet, "the next Kids profile asks for a new PIN")
        #expect(app.checkKidsPin("1234", now: Self.now) == .noPin, "the old PIN opens nothing")
        #expect(app.kidsPinLockedSeconds(now: Self.now) == nil, "and the lockout is gone")
        #expect(app.profiles.all.first(where: \.isMain)?.kidsPin?.isCleared == true, "a clear that reaches other devices")
    }

    @Test func deletingAnOrdinaryProfileKeepsThePin() async {
        let (app, _) = await kidsApp()
        #expect(await app.setKidsPin("1234", now: Self.now))
        let sam = Profile(name: "Sam", icon: .popcorn, isMain: false, settings: app.settings.personal, now: Self.now)
        await app.profiles.add(sam)
        #expect(!app.deletingNeedsNewKidsPin(sam.id))
        #expect(await app.deleteProfile(sam.id))
        #expect(app.checkKidsPin("1234", now: Self.now) == .correct)
    }

    @Test func deletingOneOfTwoKidsProfilesNeedsANewPinFirst() async {
        let (app, kids) = await kidsApp()
        #expect(await app.setKidsPin("1234", now: Self.now))
        var other = Profile(name: "Mia", icon: .paw, isMain: false, settings: app.settings.personal, now: Self.now)
        other.kids = KidsInfo(birthYear: Self.born, birthMonth: 6)
        await app.profiles.add(other)
        #expect(app.deletingNeedsNewKidsPin(kids.id))
        // The editor asks for the new PIN first, then deletes keeping it.
        #expect(await app.setKidsPin("5678", now: Self.now.addingTimeInterval(5)))
        #expect(await app.deleteProfile(kids.id, resetsKidsPin: false))
        #expect(app.checkKidsPin("5678", now: Self.now) == .correct)
        #expect(app.checkKidsPin("1234", now: Self.now) != .correct)
    }

    @Test func forgotPinWithTheSameAccountEndsALockout() async {
        let (app, _) = await kidsApp()
        #expect(await app.setKidsPin("1234", now: Self.now))
        for _ in 0..<5 { _ = app.checkKidsPin("0000", now: Self.now) }
        #expect(app.kidsPinLockedSeconds(now: Self.now) == 60)
        app.clearKidsPinAttempts()
        #expect(app.kidsPinLockedSeconds(now: Self.now) == nil)
        #expect(app.checkKidsPin("1234", now: Self.now) == .correct)
    }

    @Test func forgotPinNeedsTheSamePutioAccount() async {
        let mine = FakePutio()
        mine.accountUserID = 1
        let other = FakePutio()
        other.accountUserID = 2
        let offline = FakePutio()
        offline.accountFails = true
        let (app, _) = await kidsApp(mine, accounts: ["other": other, "offline": offline])
        #expect(await app.checkPutioAccount(token: "p") == .same)
        #expect(await app.checkPutioAccount(token: "other") == .different)
        #expect(await app.checkPutioAccount(token: "offline") == .couldNotCheck, "their account didn't answer")
        mine.accountFails = true
        #expect(await app.checkPutioAccount(token: "p") == .couldNotCheck, "this app's account didn't answer")
    }

    /// No PIN read yet, none set, one set: only a set PIN lets digits through; Forgot PIN? needs the main profile.
    @Test func withNoPinNoDigitsOpenAGate() async {
        let signedOut = AppProfilesTests().makeApp()
        #expect(signedOut.kidsPinState == .notRead, "profiles not read yet")
        #expect(!signedOut.kidsPinState.digitsCanPass)
        #expect(!signedOut.kidsPinState.canReset, "nowhere to keep a new PIN yet")
        #expect(signedOut.checkKidsPin("1234", now: Self.now) == .noPin)

        let defaults = testDefaults()
        let (app, kids) = await kidsApp(defaults: defaults)
        await app.switchProfile(to: kids.id)
        #expect(app.isKidsActive)
        #expect(app.kidsPinState == .notSet, "a Kids profile made where no PIN was set")
        #expect(!app.hasKidsPin)
        #expect(!app.kidsPinState.digitsCanPass)
        #expect(app.kidsPinState.canReset, "Forgot PIN? is the way through")
        for pin in ["0000", "1234", "9999", "5555", "1111", "2222"] {
            #expect(app.checkKidsPin(pin, now: Self.now) == .noPin, "no digits pass")
        }
        #expect(app.kidsPinLockedSeconds(now: Self.now) == nil, "and they aren't counted as wrong tries")

        #expect(await app.setKidsPin("4321", now: Self.now))
        #expect(app.kidsPinState == .set)
        #expect(app.kidsPinState.digitsCanPass)
        #expect(app.kidsPinState.canReset)
        #expect(app.checkKidsPin("4321", now: Self.now) == .correct)
    }

    @Test func appleTVOpensStraightIntoAKidsProfileUsedLast() async {
        let putio = FakePutio()
        let defaults = testDefaults()
        let (app, kids) = await kidsApp(putio, defaults: defaults)
        app.asksWhoIsWatchingEveryLaunch = true
        await app.pickProfile(kids.id)

        let relaunched = AppProfilesTests().makeApp(putio, defaults: defaults)
        relaunched.asksWhoIsWatchingEveryLaunch = true
        await relaunched.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(!relaunched.needsPicker)
        #expect(relaunched.profiles.active?.id == kids.id)

        // An ordinary profile used last: Apple TV still asks.
        let main = relaunched.profiles.all.first(where: \.isMain)!
        await relaunched.pickProfile(main.id)
        let again = AppProfilesTests().makeApp(putio, defaults: defaults)
        again.asksWhoIsWatchingEveryLaunch = true
        await again.startProfiles(now: Self.now.addingTimeInterval(20))
        #expect(again.needsPicker)
    }
}
