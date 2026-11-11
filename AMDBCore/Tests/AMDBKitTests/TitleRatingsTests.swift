import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// "Your rating": each profile keeps its own 1–10 ratings in its profile file (`ratings`, keyed like `seen`), merged
/// newest first; nothing goes to put.io's other files, IMDb or any server.
struct TitleRatingsTests {
    static let t0 = ProfileFileTests.t0
    static let movie = "m:603"
    static let episode = "e:95396:2:4"

    static func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    // MARK: Merge

    @Test func theNewestRatingWins() {
        let a = [Self.movie: TitleRating(value: 6, at: Self.t0), Self.episode: TitleRating(value: 9, at: Self.t0.addingTimeInterval(5))]
        let b = [Self.movie: TitleRating(value: 8, at: Self.t0.addingTimeInterval(1)), Self.episode: TitleRating(value: 3, at: Self.t0),
                 "m:1": TitleRating(value: 10, at: Self.t0)]
        let expected = [Self.movie: TitleRating(value: 8, at: Self.t0.addingTimeInterval(1)),
                        Self.episode: TitleRating(value: 9, at: Self.t0.addingTimeInterval(5)),
                        "m:1": TitleRating(value: 10, at: Self.t0)]
        #expect(TitleRatings.merged(a, b) == expected)
        #expect(TitleRatings.merged(b, a) == expected)
    }

    @Test func aTieGoesToTheClearWhicheverCopyComesFirst() {
        let rated = [Self.movie: TitleRating(value: 7, at: Self.t0)]
        let cleared = [Self.movie: TitleRating(value: nil, at: Self.t0)]
        #expect(TitleRatings.merged(rated, cleared) == cleared)
        #expect(TitleRatings.merged(cleared, rated) == cleared)
        // Two values from the same millisecond: the same one either way.
        let other = [Self.movie: TitleRating(value: 4, at: Self.t0)]
        #expect(TitleRatings.merged(rated, other) == TitleRatings.merged(other, rated))
    }

    @Test func profilesMergeTheirRatings() {
        var a = ProfileFileTests.profile()
        var b = a
        a.ratings = [Self.movie: TitleRating(value: 8, at: Self.t0)]
        b.ratings = [Self.movie: TitleRating(value: nil, at: Self.t0.addingTimeInterval(1)),
                     Self.episode: TitleRating(value: 5, at: Self.t0)]
        // The older copy's newer rating still wins (ratings merge per title, not per copy).
        b.updatedAt = Self.t0.addingTimeInterval(-10)
        let merged = Profile.merged(a, b, now: Self.t0)
        #expect(merged.ratings == [Self.movie: TitleRating(value: nil, at: Self.t0.addingTimeInterval(1)),
                                   Self.episode: TitleRating(value: 5, at: Self.t0)])
    }

    // MARK: File

    @Test func theFileKeepsRatingsAtTheTopIncludingClears() throws {
        var profile = ProfileFileTests.profile()
        profile.ratings = [Self.movie: TitleRating(value: 8, at: Self.t0),
                           Self.episode: TitleRating(value: nil, at: Self.t0.addingTimeInterval(0.25))]
        let data = try ProfileFile.encode(profile)
        let object = try Self.object(data)
        let ratings = try #require(object["ratings"] as? [String: [String: Any]])
        #expect(ratings[Self.movie]?["v"] as? Int == 8)
        #expect(ratings[Self.movie]?["at"] as? String == "2027-01-15T08:00:00.000Z")
        #expect(ratings[Self.episode]?["v"] is NSNull, "a clear is written as null")
        #expect(ratings[Self.episode]?["at"] as? String == "2027-01-15T08:00:00.250Z")
        #expect((object["watch"] as? [String: Any])?["ratings"] == nil)
        let read = try ProfileFile.decode(data)
        #expect(read == profile)
        #expect(read.extra == nil && read.unreadRatings == nil)
        #expect(try ProfileFile.encode(read) == data, "the same bytes after a round trip")
    }

    @Test func aProfileWithoutRatingsWritesNone() throws {
        let object = try Self.object(ProfileFile.encode(ProfileFileTests.profile()))
        #expect(object["ratings"] == nil)
    }

    @Test func aFileWithoutRatingsReadsAsNone() throws {
        var object = try Self.object(ProfileFile.encode(ProfileFileTests.profile()))
        object["ratings"] = nil
        let read = try ProfileFile.decode(JSONSerialization.data(withJSONObject: object))
        #expect(read.ratings.isEmpty)
        #expect(read.unreadRatings == nil)
    }

    @Test func aDateWrittenAsMillisecondsReads() throws {
        var object = try Self.object(ProfileFile.encode(ProfileFileTests.profile()))
        object["ratings"] = [Self.movie: ["v": 9, "at": 1_800_000_000_250]]
        let read = try ProfileFile.decode(JSONSerialization.data(withJSONObject: object))
        #expect(read.ratings == [Self.movie: TitleRating(value: 9, at: Self.t0.addingTimeInterval(0.25))])
    }

    /// Entries this build can't read (a newer build's, or broken) don't cost the profile, and are written back as they
    /// were, unless this build has its own rating of that title.
    @Test func ratingsThisBuildCantReadSurviveASave() throws {
        var profile = ProfileFileTests.profile()
        profile.ratings = [Self.movie: TitleRating(value: 8, at: Self.t0)]
        var object = try Self.object(ProfileFile.encode(profile))
        var ratings = try #require(object["ratings"] as? [String: Any])
        ratings["m:604"] = ["v": 11, "at": "2027-01-15T08:00:00.000Z"]
        ratings["m:605"] = ["v": "great", "at": "2027-01-15T08:00:00.000Z"]
        ratings["m:606"] = ["v": 7, "at": "not a date"]
        ratings["m:607"] = ["stars": 4.5, "at": "2027-01-15T08:00:00.000Z"]
        ratings["m:608"] = "eight"
        object["ratings"] = ratings
        let read = try ProfileFile.decode(JSONSerialization.data(withJSONObject: object))
        #expect(read.ratings == [Self.movie: TitleRating(value: 8, at: Self.t0)])
        #expect(read.unreadRatings != nil)

        // Saved here after a change, merged with another copy on the way, and rated here (m:606: this build's own).
        var changed = read
        changed.ratings["m:700"] = TitleRating(value: 6, at: Self.t0.addingTimeInterval(60))
        changed.ratings["m:606"] = TitleRating(value: 5, at: Self.t0.addingTimeInterval(90))
        changed.updatedAt = Self.t0.addingTimeInterval(120)
        let saved = Profiles.asSaved(Profile.merged(ProfileFileTests.profile(), changed, now: Self.t0.addingTimeInterval(120)))
        let written = try #require(try Self.object(ProfileFile.encode(saved))["ratings"] as? [String: Any])
        #expect((written["m:604"] as? [String: Any])?["v"] as? Int == 11)
        #expect((written["m:605"] as? [String: Any])?["v"] as? String == "great")
        #expect((written["m:607"] as? [String: Any])?["stars"] as? Double == 4.5)
        #expect(written["m:608"] as? String == "eight")
        #expect((written["m:606"] as? [String: Any])?["v"] as? Int == 5)
        #expect((written["m:606"] as? [String: Any])?["at"] as? String == ProfileFile.string(from: Self.t0.addingTimeInterval(90)))
        #expect(written[Self.movie] != nil && written["m:700"] != nil)
        #expect(saved.ratings.count == 3)
    }

    /// Builds 53 and 54 keep `ratings` as an unknown field and can write an old copy of it back (with a newer position,
    /// say): the newest-wins merge here keeps every newer rating and clear, and that build's change.
    @Test func anOlderBuildWritingBackOldRatingsLosesNone() throws {
        let day: TimeInterval = 86_400
        var mine = ProfileFileTests.profile()
        mine.ratings = [Self.movie: TitleRating(value: 6, at: Self.t0), Self.episode: TitleRating(value: 9, at: Self.t0),
                        "m:604": TitleRating(value: 3, at: Self.t0)]
        mine.updatedAt = Self.t0
        let first = try ProfileFile.encode(mine)
        // This device then: the movie rated again, the episode's rating cleared, another movie rated.
        mine.ratings[Self.movie] = TitleRating(value: 8, at: Self.t0.addingTimeInterval(day))
        mine.ratings[Self.episode] = TitleRating(value: nil, at: Self.t0.addingTimeInterval(day))
        mine.ratings["m:605"] = TitleRating(value: 10, at: Self.t0.addingTimeInterval(day))
        mine.updatedAt = Self.t0.addingTimeInterval(day)
        // The older build read the first file, kept "ratings" as it was, and saved later with a new position.
        var old = try Self.object(first)
        var watch = try #require(old["watch"] as? [String: Any])
        var positions = watch["positions"] as? [String: Any] ?? [:]
        positions["42"] = ["seconds": 600, "at": ProfileFile.string(from: Self.t0.addingTimeInterval(2 * day)),
                           "source": "device", "pending": false]
        watch["positions"] = positions
        old["watch"] = watch
        old["updatedAt"] = ProfileFile.string(from: Self.t0.addingTimeInterval(2 * day))
        let theirs = try ProfileFile.decode(JSONSerialization.data(withJSONObject: old))
        #expect(theirs.ratings[Self.movie]?.value == 6, "the old rating")
        for merged in [Profile.merged(mine, theirs, now: Self.t0.addingTimeInterval(2 * day)),
                       Profile.merged(theirs, mine, now: Self.t0.addingTimeInterval(2 * day))] {
            let saved = Profiles.asSaved(merged)
            #expect(saved.ratings == mine.ratings)
            #expect(saved.ratings[Self.episode] == TitleRating(value: nil, at: Self.t0.addingTimeInterval(day)), "the clear stays")
            #expect(saved.watch.positions[42]?.seconds == 600, "that build's change is kept too")
            #expect(!saved.sameContent(as: theirs), "sent back to put.io")
            let written = try #require(try Self.object(ProfileFile.encode(saved))["ratings"] as? [String: [String: Any]])
            #expect(written[Self.episode]?["v"] is NSNull)
            #expect(written[Self.movie]?["v"] as? Int == 8)
        }
    }

    @Test func aBrokenRatingsFieldCostsNothingElse() throws {
        var profile = ProfileFileTests.profile()
        profile.watch.titles = [Self.movie: TitleMark(watched: true, at: Self.t0)]
        var object = try Self.object(ProfileFile.encode(profile))
        object["ratings"] = ["not", "an", "object"]
        let read = try ProfileFile.decode(JSONSerialization.data(withJSONObject: object))
        #expect(read.ratings.isEmpty)
        #expect(read.watch.titles == profile.watch.titles)
    }
}

// MARK: - The settings

extension TitleRatingsTests {
    @Test func askingForARatingIsOnByDefault() throws {
        #expect(AppSettings.defaults.askForRating)
        #expect(AppSettings.defaults.personal.askForRating)
        let older = try JSONDecoder().decode(PersonalSettings.self, from: Data(#"{"subtitleLanguage":"fr"}"#.utf8))
        #expect(older.askForRating, "a file from before build 55")
        let odd = try JSONDecoder().decode(PersonalSettings.self, from: Data(#"{"askForRating":"sometimes"}"#.utf8))
        #expect(odd.askForRating, "a value this build can't read")
        let olderApp = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"autoPlayNextEpisode":false}"#.utf8))
        #expect(olderApp.askForRating)
    }

    @Test func askingForARatingIsAPersonalSetting() throws {
        var settings = AppSettings.defaults
        var personal = settings.personal
        personal.askForRating = false
        #expect(personal != AppSettings.defaults.personal)
        settings.personal = personal
        #expect(!settings.askForRating)
        #expect(settings.personal == personal)
        let saved = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(!saved.askForRating)
        var profile = ProfileFileTests.profile()
        profile.settings = personal
        let read = try ProfileFile.decode(ProfileFile.encode(profile))
        #expect(!read.settings.askForRating)
        #expect(read.settings.extra == nil, "a known setting")
    }
}

// MARK: - IMDb

extension TitleRatingsTests {
    @MainActor @Test func theIMDbHistoryRatingIsTheTitles() async {
        let history = WatchHistory(fileURL: nil)
        history.configure(link: "https://www.imdb.com/user/ur123456/", service: WatchHistoryTests.service,
                          catalog: WatchHistoryTests.catalog())
        await history.load()
        #expect(history.rating(for: CatalogItem(tmdbID: 209274, mediaType: .movie, title: "Locke")) == 8)
        #expect(history.rating(for: CatalogItem(tmdbID: 209274, mediaType: .tv, title: "Not Locke")) == nil)
        #expect(history.rating(for: CatalogItem(tmdbID: 1396, mediaType: .tv, title: "Breaking Bad")) == nil, "watched, unrated")
        #expect(history.rating(for: CatalogItem(tmdbID: 949, mediaType: .movie, title: "Heat")) == nil)
    }
}

// MARK: - In the app

/// The active profile's ratings are the app's (`AppModel.ratings`), captured into its file and replaced on a switch,
/// like `seen`; whether to ask is per profile and per device (`LocalStore`).
extension AppProfilesTests {
    static let ratedMovie = TitleRatingsTests.movie
    static let ratedEpisode = TitleRatingsTests.episode

    static func temporaryStateFile() -> URL {
        ProfilesTests.temporaryDirectory().appending(path: "state.json")
    }

    @Test func aRatingIsOneToTenAndCanBeCleared() async throws {
        let app = makeApp()
        await app.startProfiles(now: Self.now)
        #expect(app.rating(for: Self.ratedMovie) == nil)
        app.rate(key: Self.ratedMovie, value: 8, now: Self.now)
        #expect(app.rating(for: Self.ratedMovie) == 8)
        app.rate(key: Self.ratedMovie, value: 8, now: Self.now.addingTimeInterval(1))
        #expect(app.ratings[Self.ratedMovie]?.at == Self.now, "the same rating again changes nothing")
        for wrong in [0, 11, -3] {
            app.rate(key: Self.ratedMovie, value: wrong, now: Self.now.addingTimeInterval(1))
            #expect(app.rating(for: Self.ratedMovie) == 8, "\(wrong) is no rating")
        }
        app.rate(key: "not a key", value: 5, now: Self.now)
        #expect(app.ratings["not a key"] == nil)
        app.rate(key: Self.ratedMovie, value: nil, now: Self.now.addingTimeInterval(2))
        #expect(app.rating(for: Self.ratedMovie) == nil)
        // Kept as a dated clear, so an older copy's rating can't come back.
        #expect(app.ratings[Self.ratedMovie] == TitleRating(value: nil, at: Self.now.addingTimeInterval(2)))
        // A change at the same moment (or a clock behind the last one) still counts as the newest.
        app.rate(key: Self.ratedMovie, value: 4, now: Self.now)
        #expect(app.rating(for: Self.ratedMovie) == 4)
        #expect(try #require(app.ratings[Self.ratedMovie]).at > Self.now.addingTimeInterval(2))
    }

    @Test func aRatingIsSavedInTheProfileFile() async throws {
        let putio = FakePutio()
        let app = makeApp(putio)
        await app.startProfiles(now: Self.now)
        app.rate(key: Self.ratedMovie, value: 9, now: Self.now.addingTimeInterval(10))
        await app.ratingsSave?.value
        #expect(app.profiles.active?.ratings[Self.ratedMovie]?.value == 9)
        let inPutio = try #require(try await ProfileStore(putio: putio).list().first { $0.id == app.profiles.activeID })
        #expect(inPutio.ratings[Self.ratedMovie] == TitleRating(value: 9, at: Self.now.addingTimeInterval(10)))
    }

    @Test func aRatingMakesTheNextCheckCapture() async throws {
        let app = makeApp(FakePutio())
        await app.startProfiles(now: Self.now)
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(30), throttled: true)
        let captures = app.profileCaptures
        app.ratings[Self.ratedMovie] = TitleRating(value: 3, at: Self.now)
        app.ratingsVersion += 1
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(60), throttled: true)
        #expect(app.profileCaptures == captures + 1)
        #expect(app.profiles.active?.ratings[Self.ratedMovie]?.value == 3)
    }

    @Test func anotherProfilesRatingsNeverMixIn() async throws {
        let putio = FakePutio()
        let app = makeApp(putio)
        await app.startProfiles(now: Self.now)
        let main = try #require(app.profiles.active)
        app.rate(key: Self.ratedMovie, value: 8, now: Self.now.addingTimeInterval(1))
        let sara = sara(app)
        await app.profiles.add(sara)

        await app.switchProfile(to: sara.id, now: Self.now.addingTimeInterval(10))
        #expect(app.ratings.isEmpty)
        #expect(app.rating(for: Self.ratedMovie) == nil)
        app.rate(key: Self.ratedMovie, value: 3, now: Self.now.addingTimeInterval(11))
        app.rate(key: Self.ratedEpisode, value: 6, now: Self.now.addingTimeInterval(12))

        await app.switchProfile(to: main.id, now: Self.now.addingTimeInterval(20))
        #expect(app.rating(for: Self.ratedMovie) == 8)
        #expect(app.rating(for: Self.ratedEpisode) == nil)
        #expect(app.ratings.count == 1)

        await app.switchProfile(to: sara.id, now: Self.now.addingTimeInterval(30))
        #expect(app.rating(for: Self.ratedMovie) == 3)
        #expect(app.rating(for: Self.ratedEpisode) == 6)

        await app.switchProfile(to: main.id, now: Self.now.addingTimeInterval(40))
        await app.ratingsSave?.value
        let files = try await ProfileStore(putio: putio).list()
        #expect(files.first { $0.id == main.id }?.ratings.mapValues(\.value) == [Self.ratedMovie: 8])
        #expect(files.first { $0.id == sara.id }?.ratings.mapValues(\.value) == [Self.ratedMovie: 3, Self.ratedEpisode: 6])
    }

    /// Falling back to the main profile's copy, or to the defaults without one: its ratings, or none; never the
    /// profile's before.
    @Test(arguments: [true, false])
    func fallingBackToMainOrTheDefaultsTakesItsRatings(withMainCopy: Bool) async throws {
        let putio = FakePutio()
        let app = makeApp(putio)
        await app.startProfiles(now: Self.now)
        let main = try #require(app.profiles.active)
        app.rate(key: Self.ratedMovie, value: 8, now: Self.now.addingTimeInterval(1))
        let sara = sara(app)
        await app.profiles.add(sara)
        await app.switchProfile(to: sara.id, now: Self.now.addingTimeInterval(10))
        app.rate(key: Self.ratedEpisode, value: 6, now: Self.now.addingTimeInterval(11))

        app.resetToMainOrDefaults(withMainCopy ? app.profiles.all.first(where: \.isMain) : nil, withoutPutio: true)
        #expect(app.ratings.mapValues(\.value) == (withMainCopy ? [Self.ratedMovie: 8] : [:]))
        await app.profileReset?.value
        await app.ratingsKept?.value
        let held = await app.store.snapshot.heldRatings
        #expect(held?.ratings == app.ratings)
        #expect(held?.profileID == (withMainCopy ? main.id : nil))
        if withMainCopy {
            await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(20))
            #expect(await mainInPutio(putio)?.ratings.mapValues(\.value) == [Self.ratedMovie: 8])
        }
    }

    /// The profile the app holds is deleted on another device: the main profile takes over with its own ratings, and
    /// gets none of the deleted one's.
    @Test func aProfileDeletedElsewhereLeavesItsRatingsBehind() async throws {
        let putio = FakePutio()
        let here = makeApp(putio)
        await here.startProfiles(now: Self.now)
        let main = try #require(here.profiles.active)
        here.rate(key: Self.ratedMovie, value: 8, now: Self.now.addingTimeInterval(1))
        await here.ratingsSave?.value
        let kid = Profile(name: "Kid", icon: .paw, isMain: false, settings: here.settings.personal, now: Self.now)
        await here.profiles.add(kid)
        await here.switchProfile(to: kid.id, now: Self.now.addingTimeInterval(2))
        here.rate(key: Self.ratedEpisode, value: 3, now: Self.now.addingTimeInterval(3))
        here.rate(key: Self.ratedMovie, value: 2, now: Self.now.addingTimeInterval(3))
        await here.ratingsSave?.value

        let there = makeApp(putio)
        await there.startProfiles(now: Self.now.addingTimeInterval(5))
        #expect(await there.deleteProfile(kid.id))

        here.rate(key: "m:700", value: 7, now: Self.now.addingTimeInterval(10))
        await here.ratingsSave?.value
        #expect(here.appliedProfileID == main.id)
        #expect(here.ratings.mapValues(\.value) == [Self.ratedMovie: 8])
        await here.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(20))
        #expect(await mainInPutio(putio)?.ratings.mapValues(\.value) == [Self.ratedMovie: 8])
    }

    @Test(arguments: [true, false])
    func ratingsSurviveARelaunch(main: Bool) async throws {
        let putio = FakePutio()
        let defaults = testDefaults()
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateFile = directory.appending(path: "state.json")
        let app = makeApp(putio, defaults: defaults, store: LocalStore(fileURL: stateFile), directory: directory)
        await app.startProfiles(now: Self.now)
        if !main {
            let sara = self.sara(app)
            await app.profiles.add(sara)
            await app.switchProfile(to: sara.id, now: Self.now.addingTimeInterval(5))
        }
        app.rate(key: Self.ratedMovie, value: 7, now: Self.now.addingTimeInterval(10))
        await app.ratingsKept?.value

        let relaunched = makeApp(putio, defaults: defaults, store: LocalStore(fileURL: stateFile), directory: directory)
        #expect(relaunched.rating(for: Self.ratedMovie) == 7, "at launch, before put.io is read")
        await relaunched.startProfiles(now: Self.now.addingTimeInterval(100))
        #expect(relaunched.rating(for: Self.ratedMovie) == 7, "after the profiles start")
    }

    /// The ratings kept on the device are the held profile's: a launch as another one doesn't show them.
    @Test func ratingsKeptOnTheDeviceAreOnlyTheirProfiles() async throws {
        let stateFile = Self.temporaryStateFile()
        defer { try? FileManager.default.removeItem(at: stateFile.deletingLastPathComponent()) }
        let store = LocalStore(fileURL: stateFile)
        let held = HeldRatings(profileID: "someone-else", ratings: [Self.ratedMovie: TitleRating(value: 2, at: Self.now)],
                               account: "putio-\(AppModel.tokenHash("p"))")
        await store.update { $0.heldRatings = held }
        let app = makeApp(store: LocalStore(fileURL: stateFile))
        #expect(app.ratings.isEmpty)
        // Nobody's profile (before any), but of no account it says: not this one's.
        await store.update { $0.heldRatings = HeldRatings(profileID: nil, ratings: held.ratings, account: nil) }
        #expect(makeApp(store: LocalStore(fileURL: stateFile)).ratings.isEmpty)
        // Nor another account's.
        await store.update { $0.heldRatings = HeldRatings(profileID: nil, ratings: held.ratings, account: "putio-other") }
        #expect(makeApp(store: LocalStore(fileURL: stateFile)).ratings.isEmpty)
    }

    @Test func anotherDevicesRatingArrives() async throws {
        let putio = FakePutio()
        let here = makeApp(putio)
        await here.startProfiles(now: Self.now)
        let there = makeApp(putio)
        await there.startProfiles(now: Self.now.addingTimeInterval(1))
        there.rate(key: Self.ratedEpisode, value: 10, now: Self.now.addingTimeInterval(20))
        await there.ratingsSave?.value
        here.rate(key: Self.ratedMovie, value: 5, now: Self.now.addingTimeInterval(25))
        await here.refreshProfiles(force: true, now: Self.now.addingTimeInterval(30))
        #expect(here.rating(for: Self.ratedEpisode) == 10)
        #expect(here.rating(for: Self.ratedMovie) == 5, "this device's own stays")
        await there.refreshProfiles(force: true, now: Self.now.addingTimeInterval(40))
        #expect(there.rating(for: Self.ratedMovie) == 5)
        // A clear made elsewhere later wins.
        there.rate(key: Self.ratedMovie, value: nil, now: Self.now.addingTimeInterval(50))
        await there.ratingsSave?.value
        await here.refreshProfiles(force: true, now: Self.now.addingTimeInterval(120))
        #expect(here.rating(for: Self.ratedMovie) == nil)
    }

    // MARK: Accounts

    /// Two put.io accounts, each with a main profile (B's made on another device, with a rating of its own), and an
    /// app signed in to A as its main profile with a rating.
    func twoAccounts(defaults: UserDefaults = testDefaults(), store: LocalStore = LocalStore(fileURL: nil),
                     directory: URL? = nil) async throws -> (app: AppModel, a: FakePutio, b: FakePutio) {
        let a = FakePutio()
        a.accountUserID = 1
        let b = FakePutio()
        b.accountUserID = 2
        let elsewhere = makeApp(b)
        await elsewhere.startProfiles(now: Self.now)
        elsewhere.rate(key: Self.ratedEpisode, value: 4, now: Self.now)
        await elsewhere.ratingsSave?.value
        let app = makeApp(a, defaults: defaults, store: store, directory: directory, accounts: ["q": b])
        await app.startProfiles(now: Self.now)
        app.rate(key: Self.ratedMovie, value: 9, now: Self.now.addingTimeInterval(1))
        await app.ratingsSave?.value
        await app.ratingsKept?.value
        return (app, a, b)
    }

    /// Signed out of A as its main profile, then in to B: B's main profile gets none of A's ratings (also when this
    /// device's history waits for a pick and goes to B's main), and A's are back when A signs in again.
    @Test(arguments: [false, true])
    func ratingsNeverGoToAnotherAccount(deviceHasHistory: Bool) async throws {
        let (app, a, b) = try await twoAccounts()
        if deviceHasHistory { await app.myList.toggle(Self.heat) }
        app.signOutOfPutio()
        #expect(app.rating(for: Self.ratedMovie) == nil, "A's ratings aren't shown signed out")

        app.setToken("q", for: .putio)
        await app.startProfiles(now: Self.now.addingTimeInterval(10))
        let bMain = try #require(app.profiles.all.first { $0.isMain })
        if deviceHasHistory {
            #expect(app.hasUnclaimedHistory)
            await app.pickProfile(bMain.id)
        }
        #expect(app.appliedProfileID == bMain.id)
        #expect(app.rating(for: Self.ratedMovie) == nil)
        #expect(app.rating(for: Self.ratedEpisode) == 4, "B's own")
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(20))
        await app.ratingsSave?.value
        #expect(await mainInPutio(b)?.ratings.mapValues(\.value) == [Self.ratedEpisode: 4])

        app.signOutOfPutio()
        app.setToken("p", for: .putio)
        await app.startProfiles(now: Self.now.addingTimeInterval(30))
        if deviceHasHistory, let aMain = app.profiles.all.first(where: { $0.isMain }) {
            #expect(app.hasUnclaimedHistory, "the history waits for a pick again")
            await app.pickProfile(aMain.id)
        }
        #expect(app.rating(for: Self.ratedMovie) == 9, "A's are back")
        #expect(app.rating(for: Self.ratedEpisode) == nil)
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(40))
        #expect(await mainInPutio(a)?.ratings.mapValues(\.value) == [Self.ratedMovie: 9])
    }

    /// Straight from A to B (another token, no sign-out between).
    @Test func ratingsStayWithTheirAccountWhenTheTokenChanges() async throws {
        let (app, _, b) = try await twoAccounts()
        app.setToken("q", for: .putio)
        #expect(app.ratings.isEmpty)
        await app.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(app.rating(for: Self.ratedMovie) == nil)
        #expect(app.rating(for: Self.ratedEpisode) == 4)
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(20))
        #expect(await mainInPutio(b)?.ratings.mapValues(\.value) == [Self.ratedEpisode: 4])
    }

    /// Back to A with a new token (its account learned from put.io): A's ratings, kept under A's key on the device.
    /// Also on Apple TV, where nothing is applied until Who's watching? is answered.
    @Test(arguments: [false, true])
    func signingInAgainWithANewTokenBringsTheRatingsBack(asksEveryLaunch: Bool) async throws {
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateFile = directory.appending(path: "state.json")
        let defaults = testDefaults()
        let (app, a, b) = try await twoAccounts(defaults: defaults, store: LocalStore(fileURL: stateFile), directory: directory)
        app.asksWhoIsWatchingEveryLaunch = asksEveryLaunch
        app.signOutOfPutio()
        app.setToken("p2", for: .putio)
        #expect(app.ratings.isEmpty, "not known to be A's yet")
        await app.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(app.rating(for: Self.ratedMovie) == 9)
        await app.ratingsKept?.value
        let relaunched = makeApp(a, tokens: [.putio: "p2", .tmdb: "t"], defaults: defaults,
                                 store: LocalStore(fileURL: stateFile), directory: directory, accounts: ["q": b])
        #expect(relaunched.rating(for: Self.ratedMovie) == 9, "at launch, before put.io is read")
    }

    /// Ratings made signed out (media servers only) stay this device's: across a relaunch signed out, never shown for
    /// or given to an account's profile, back once signed out again.
    @Test func ratingsMadeSignedOutStayOnTheDevice() async throws {
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateFile = directory.appending(path: "state.json")
        let defaults = testDefaults()
        let (app, a, b) = try await twoAccounts(defaults: defaults, store: LocalStore(fileURL: stateFile))
        app.signOutOfPutio()
        app.rate(key: Self.ratedEpisode, value: 7, now: Self.now.addingTimeInterval(5))
        await app.ratingsKept?.value
        #expect(app.ratings.mapValues(\.value) == [Self.ratedEpisode: 7])

        // A relaunch signed out shows what the session showed.
        let signedOut = makeApp(a, tokens: [.tmdb: "t"], defaults: defaults, store: LocalStore(fileURL: stateFile),
                                accounts: ["q": b])
        #expect(signedOut.ratings.mapValues(\.value) == [Self.ratedEpisode: 7])

        // A launch signed in to B: the device's copy isn't B's.
        let launchedAsB = makeApp(a, tokens: [.putio: "q", .tmdb: "t"], defaults: defaults,
                                  store: LocalStore(fileURL: stateFile), accounts: ["q": b])
        #expect(launchedAsB.ratings.isEmpty, "before put.io is read")
        await launchedAsB.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(launchedAsB.rating(for: Self.ratedEpisode) == 4, "B's own")
        await launchedAsB.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(20))
        #expect(await mainInPutio(b)?.ratings == [Self.ratedEpisode: TitleRating(value: 4, at: Self.now)])

        // Signing in during the session: the same.
        app.setToken("q", for: .putio)
        await app.startProfiles(now: Self.now.addingTimeInterval(30))
        #expect(app.rating(for: Self.ratedEpisode) == 4)
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(40))
        #expect(await mainInPutio(b)?.ratings == [Self.ratedEpisode: TitleRating(value: 4, at: Self.now)])
        app.signOutOfPutio()
        #expect(app.ratings.mapValues(\.value) == [Self.ratedEpisode: 7], "this device's own again")
        #expect(await mainInPutio(a)?.ratings.mapValues(\.value) == [Self.ratedMovie: 9])
    }

    /// Rated and asked signed out, then the first sign-in to an account without profiles: like `seen` and My List,
    /// they become the new main profile's (in its file), and the device keeps no signed-out copy of them.
    @Test func signedOutRatingsGoToTheFirstMainProfile() async throws {
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateFile = directory.appending(path: "state.json")
        let defaults = testDefaults()
        let putio = FakePutio()
        let app = makeApp(putio, tokens: [.tmdb: "t"], defaults: defaults, store: LocalStore(fileURL: stateFile))
        app.rate(key: Self.ratedMovie, value: 8, now: Self.now)
        app.markAsked(key: Self.ratedEpisode, now: Self.now)
        #expect(app.ratingAsks.keys.sorted() == [AppModel.signedOutRatingAsks])

        app.setToken("p", for: .putio)
        #expect(app.ratings.isEmpty, "not this account's until the main profile is made")
        // Asked signed in, before any profile: kept apart from the signed-out asks.
        app.markAsked(key: "m:42", now: Self.now)
        #expect(app.ratingAsks.keys.sorted() == ["", AppModel.signedOutRatingAsks])
        await app.startProfiles(now: Self.now.addingTimeInterval(10))
        let main = try #require(app.profiles.active)
        #expect(main.isMain)
        #expect(await mainInPutio(putio)?.ratings == [Self.ratedMovie: TitleRating(value: 8, at: Self.now)])
        #expect(app.rating(for: Self.ratedMovie) == 8)
        for key in [Self.ratedMovie, Self.ratedEpisode, "m:42"] {
            #expect(!app.shouldAskToRate(key: key), "\(key)")
        }
        #expect(app.ratingAsks == [main.id: [Self.ratedEpisode: Self.now, "m:42": Self.now]])
        await app.ratingsKept?.value
        let kept = await app.store.snapshot
        #expect(kept.signedOutRatings.isEmpty)
        #expect(kept.ratingAsks == app.ratingAsks)

        // Signed out again: they're the profile's now, with no stale copy here.
        app.signOutOfPutio()
        #expect(app.ratings.isEmpty)
        await app.ratingsKept?.value
        let relaunched = makeApp(putio, tokens: [.tmdb: "t"], defaults: defaults, store: LocalStore(fileURL: stateFile))
        #expect(relaunched.ratings.isEmpty)
        // Back in: the main profile has them.
        app.setToken("p", for: .putio)
        await app.startProfiles(now: Self.now.addingTimeInterval(20))
        #expect(app.rating(for: Self.ratedMovie) == 8)
    }

    /// Waits (2 s at most) until the first main profile is kept on the device: its upload is then on its way.
    func untilTheFirstMainIsKept(_ app: AppModel) async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while app.profiles.all.isEmpty, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(!app.profiles.all.isEmpty)
    }

    /// Signed out while the first main profile uploads, then rated signed out: that rating stays the device's (the
    /// ones given to the profile went before the upload), and no stale copy is left for a kill mid-upload.
    @Test func aRatingMadeSignedOutDuringTheFirstMainsUploadSurvives() async throws {
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateFile = directory.appending(path: "state.json")
        let defaults = testDefaults()
        let putio = FakePutio()
        let app = makeApp(putio, tokens: [.tmdb: "t"], defaults: defaults, store: LocalStore(fileURL: stateFile))
        app.rate(key: Self.ratedMovie, value: 8, now: Self.now)
        app.setToken("p", for: .putio)
        putio.uploadDelay = .milliseconds(400)
        let starting = Task { await app.startProfiles(now: Self.now.addingTimeInterval(10)) }
        try await untilTheFirstMainIsKept(app)
        await app.ratingsKept?.value
        #expect(await app.store.snapshot.signedOutRatings.isEmpty, "given before the upload: none left for a relaunch")
        app.signOutOfPutio()
        #expect(app.ratings.isEmpty, "the main profile's now")
        app.rate(key: Self.ratedEpisode, value: 7, now: Self.now.addingTimeInterval(20))
        await starting.value
        putio.uploadDelay = .zero
        #expect(app.ratings.mapValues(\.value) == [Self.ratedEpisode: 7])
        await app.ratingsKept?.value
        let relaunched = makeApp(putio, tokens: [.tmdb: "t"], defaults: defaults, store: LocalStore(fileURL: stateFile))
        #expect(relaunched.ratings.mapValues(\.value) == [Self.ratedEpisode: 7])
    }

    /// Only the ratings the first main profile took leave the device's signed-out copy: one changed or made since the
    /// copy was taken is newer, and stays.
    @Test func onlyTheRatingsGivenLeaveTheSignedOutCopy() async throws {
        let app = makeApp(FakePutio(), tokens: [.tmdb: "t"])
        app.rate(key: Self.ratedMovie, value: 8, now: Self.now)
        app.rate(key: "m:42", value: 5, now: Self.now)
        let given = app.signedOutRatings
        app.rate(key: Self.ratedMovie, value: 6, now: Self.now.addingTimeInterval(5))
        app.rate(key: Self.ratedEpisode, value: 7, now: Self.now.addingTimeInterval(6))
        app.signedOutRatingsGiven(given)
        #expect(app.ratings.mapValues(\.value) == [Self.ratedMovie: 6, Self.ratedEpisode: 7])
        #expect(app.signedOutRatings == app.ratings)
        await app.ratingsKept?.value
        #expect(await app.store.snapshot.signedOutRatings == app.ratings)
    }

    /// Signed out of A while its first main profile uploads, then in to B, which has no profiles yet: B's main profile
    /// gets none of the ratings A's took.
    @Test func signingOutDuringTheFirstMainsUploadGivesASecondAccountNone() async throws {
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = FakePutio()
        a.accountUserID = 1
        let b = FakePutio()
        b.accountUserID = 2
        let app = makeApp(a, tokens: [.tmdb: "t"], directory: directory, accounts: ["q": b])
        app.rate(key: Self.ratedMovie, value: 8, now: Self.now)
        app.setToken("p", for: .putio)
        a.uploadDelay = .milliseconds(400)
        let starting = Task { await app.startProfiles(now: Self.now.addingTimeInterval(10)) }
        try await untilTheFirstMainIsKept(app)
        app.signOutOfPutio()
        app.setToken("q", for: .putio)
        await app.startProfiles(now: Self.now.addingTimeInterval(20))
        let mainOfB = try #require(await mainInPutio(b))
        #expect(mainOfB.ratings.isEmpty)
        #expect(app.rating(for: Self.ratedMovie) == nil)
        await starting.value
        a.uploadDelay = .zero
        // A's main profile has them (its copy kept here, if the sign-out stopped the upload).
        app.setToken("p", for: .putio)
        await app.startProfiles(now: Self.now.addingTimeInterval(30))
        #expect(app.profiles.active?.isMain == true)
        #expect(app.rating(for: Self.ratedMovie) == 8)
    }

    /// The same start, but the account already has a main profile: none of it goes there, and it's all still on the
    /// device once signed out again.
    @Test func signedOutRatingsStayOffAnAccountThatHasAMain() async throws {
        let directory = ProfilesTests.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let stateFile = directory.appending(path: "state.json")
        let defaults = testDefaults()
        let b = FakePutio()
        let elsewhere = makeApp(b)
        await elsewhere.startProfiles(now: Self.now)
        elsewhere.rate(key: Self.ratedEpisode, value: 4, now: Self.now)
        await elsewhere.ratingsSave?.value

        let app = makeApp(b, tokens: [.tmdb: "t"], defaults: defaults, store: LocalStore(fileURL: stateFile))
        app.rate(key: Self.ratedMovie, value: 8, now: Self.now.addingTimeInterval(1))
        app.markAsked(key: "m:42", now: Self.now)
        app.setToken("p", for: .putio)
        await app.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(app.profiles.active?.isMain == true)
        #expect(app.rating(for: Self.ratedMovie) == nil)
        #expect(app.rating(for: Self.ratedEpisode) == 4)
        #expect(app.shouldAskToRate(key: "m:42"), "the signed-out asks aren't the profile's")
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(20))
        await app.ratingsSave?.value
        #expect(await mainInPutio(b)?.ratings == [Self.ratedEpisode: TitleRating(value: 4, at: Self.now)])

        app.signOutOfPutio()
        #expect(app.ratings.mapValues(\.value) == [Self.ratedMovie: 8])
        #expect(!app.shouldAskToRate(key: "m:42"))
        await app.ratingsKept?.value
        let relaunched = makeApp(b, tokens: [.tmdb: "t"], defaults: defaults, store: LocalStore(fileURL: stateFile))
        #expect(relaunched.ratings.mapValues(\.value) == [Self.ratedMovie: 8])
        #expect(!relaunched.shouldAskToRate(key: "m:42"))
    }

    /// Signed out as another profile: the main profile's copy is applied, but none of that account's ratings show.
    @Test func signingOutAsAnotherProfileShowsNoneOfTheAccountsRatings() async throws {
        let (app, _, b) = try await twoAccounts()
        let sara = sara(app)
        await app.profiles.add(sara)
        await app.switchProfile(to: sara.id, now: Self.now.addingTimeInterval(2))
        app.rate(key: Self.ratedEpisode, value: 2, now: Self.now.addingTimeInterval(3))
        app.signOutOfPutio()
        #expect(app.ratings.isEmpty)
        app.setToken("q", for: .putio)
        await app.startProfiles(now: Self.now.addingTimeInterval(10))
        await app.saveActiveProfileIfChanged(now: Self.now.addingTimeInterval(20))
        #expect(await mainInPutio(b)?.ratings == [Self.ratedEpisode: TitleRating(value: 4, at: Self.now)])
    }

    // MARK: Asking

    @Test func askingWaitsForTheSettingARatingAndAnEarlierAsk() async throws {
        let app = makeApp()
        await app.startProfiles(now: Self.now)
        #expect(app.shouldAskToRate(key: Self.ratedMovie))
        #expect(!app.shouldAskToRate(key: "not a key"))

        var settings = app.settings
        settings.askForRating = false
        app.updateSettings(settings)
        #expect(!app.shouldAskToRate(key: Self.ratedMovie), "the setting is off")
        settings.askForRating = true
        app.updateSettings(settings)

        app.rate(key: Self.ratedMovie, value: 6, now: Self.now)
        #expect(!app.shouldAskToRate(key: Self.ratedMovie), "already rated")
        app.rate(key: Self.ratedMovie, value: nil, now: Self.now.addingTimeInterval(1))
        #expect(!app.shouldAskToRate(key: Self.ratedMovie), "rated, then cleared on purpose")

        #expect(app.shouldAskToRate(key: Self.ratedEpisode))
        app.markAsked(key: Self.ratedEpisode)
        #expect(!app.shouldAskToRate(key: Self.ratedEpisode), "already asked")
    }

    @Test func eachProfileIsAskedOnItsOwn() async throws {
        let stateFile = Self.temporaryStateFile()
        defer { try? FileManager.default.removeItem(at: stateFile.deletingLastPathComponent()) }
        let putio = FakePutio()
        let defaults = testDefaults()
        let app = makeApp(putio, defaults: defaults, store: LocalStore(fileURL: stateFile))
        await app.startProfiles(now: Self.now)
        let main = try #require(app.profiles.active)
        app.markAsked(key: Self.ratedMovie)
        let sara = sara(app)
        await app.profiles.add(sara)
        await app.switchProfile(to: sara.id)
        #expect(app.shouldAskToRate(key: Self.ratedMovie), "Sara wasn't asked")
        app.markAsked(key: Self.ratedEpisode)
        await app.switchProfile(to: main.id)
        #expect(!app.shouldAskToRate(key: Self.ratedMovie))
        #expect(app.shouldAskToRate(key: Self.ratedEpisode))
        await app.ratingsKept?.value

        // On this device only, and across launches.
        let relaunched = makeApp(putio, defaults: defaults, store: LocalStore(fileURL: stateFile))
        #expect(!relaunched.shouldAskToRate(key: Self.ratedMovie))
        let another = makeApp(putio)
        await another.startProfiles(now: Self.now.addingTimeInterval(10))
        #expect(another.shouldAskToRate(key: Self.ratedMovie))
        // Asking never touches the profile file.
        #expect(try await ProfileStore(putio: putio).list().allSatisfy { $0.ratings.isEmpty && $0.extra == nil })
    }

    /// Asked before there was any profile: the main profile made from this device's data was asked.
    @Test func asksBeforeAnyProfileAreTheFirstMainProfiles() async throws {
        let app = makeApp(FakePutio())
        app.markAsked(key: Self.ratedMovie, now: Self.now)
        #expect(app.ratingAsks.keys.sorted() == [""])
        await app.startProfiles(now: Self.now.addingTimeInterval(1))
        let main = try #require(app.profiles.active)
        #expect(!app.shouldAskToRate(key: Self.ratedMovie))
        #expect(app.ratingAsks == [main.id: [Self.ratedMovie: Self.now]])
        await app.ratingsKept?.value
        #expect(await app.store.snapshot.ratingAsks == app.ratingAsks)
    }

    /// A state file from before signed-out asks had their own key: its "" asks load, count before any profile, and
    /// go to the first main profile, as before.
    @Test func olderAsksWithoutAProfileStillLoad() async throws {
        let stateFile = Self.temporaryStateFile()
        defer { try? FileManager.default.removeItem(at: stateFile.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: stateFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(#"{"ratingAsks":{"":{"m:603":800000000}}}"#.utf8).write(to: stateFile)
        let app = makeApp(FakePutio(), store: LocalStore(fileURL: stateFile))
        #expect(!app.ratingAsks.isEmpty)
        #expect(!app.shouldAskToRate(key: Self.ratedMovie))
        await app.startProfiles(now: Self.now)
        let main = try #require(app.profiles.active)
        #expect(Array(app.ratingAsks.keys) == [main.id])
        #expect(!app.shouldAskToRate(key: Self.ratedMovie))
    }

    /// A profile deleted (here, or on another device) takes this device's asks with it; another account's profiles
    /// keep theirs.
    @Test func asksGoWithTheirProfile() async throws {
        let (app, a, _) = try await twoAccounts()
        let main = try #require(app.profiles.active)
        let sara = sara(app)
        let kid = Profile(name: "Kid", icon: .paw, isMain: false, settings: app.settings.personal, now: Self.now)
        await app.profiles.add(sara)
        await app.profiles.add(kid)
        for profile in [sara, kid, main] {
            await app.switchProfile(to: profile.id, now: Self.now.addingTimeInterval(2))
            app.markAsked(key: Self.ratedMovie, now: Self.now)
        }
        #expect(Set(app.ratingAsks.keys) == [main.id, sara.id, kid.id])

        #expect(await app.deleteProfile(sara.id))
        #expect(Set(app.ratingAsks.keys) == [main.id, kid.id])
        let there = makeApp(a)
        await there.startProfiles(now: Self.now.addingTimeInterval(5))
        #expect(await there.deleteProfile(kid.id))
        // Gone from two listings in a row: deleted elsewhere.
        await app.refreshProfiles(force: true, now: Self.now.addingTimeInterval(10))
        await app.refreshProfiles(force: true, now: Self.now.addingTimeInterval(20))
        #expect(!app.profiles.all.contains { $0.id == kid.id })
        #expect(Set(app.ratingAsks.keys) == [main.id])
        await app.ratingsKept?.value
        #expect(Set(await app.store.snapshot.ratingAsks.keys) == [main.id])

        app.setToken("q", for: .putio)
        await app.startProfiles(now: Self.now.addingTimeInterval(30))
        await app.refreshProfiles(force: true, now: Self.now.addingTimeInterval(40))
        await app.refreshProfiles(force: true, now: Self.now.addingTimeInterval(50))
        #expect(app.ratingAsks[main.id] != nil, "A's main profile wasn't deleted")
    }

    @Test func theAskedListKeepsTheNewest500PerProfile() async throws {
        let app = makeApp()
        await app.startProfiles(now: Self.now)
        for n in 0..<505 { app.markAsked(key: "m:\(n)", now: Self.now.addingTimeInterval(Double(n))) }
        #expect(app.shouldAskToRate(key: "m:0") && app.shouldAskToRate(key: "m:4"), "the oldest went")
        #expect(!app.shouldAskToRate(key: "m:5") && !app.shouldAskToRate(key: "m:504"))
        await app.ratingsKept?.value
        let kept = await app.store.snapshot.ratingAsks
        #expect(kept.values.map(\.count) == [500])
    }

    @Test func anOlderStateFileStillLoads() throws {
        let older = try JSONDecoder().decode(LocalState.self, from: Data(#"{"recentSearches":["heat"]}"#.utf8))
        #expect(older.recentSearches == ["heat"])
        #expect(older.ratingAsks.isEmpty && older.heldRatings == nil)
        let odd = try JSONDecoder().decode(LocalState.self, from: Data(
            #"{"recentSearches":["heat"],"ratingAsks":"x","heldRatings":[1],"signedOutRatings":7}"#.utf8))
        #expect(odd.recentSearches == ["heat"])
        #expect(odd.ratingAsks.isEmpty && odd.heldRatings == nil && odd.signedOutRatings.isEmpty)
    }
}
