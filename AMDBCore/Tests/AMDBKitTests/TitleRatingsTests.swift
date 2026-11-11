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
        let held = HeldRatings(profileID: "someone-else", ratings: [Self.ratedMovie: TitleRating(value: 2, at: Self.now)])
        await store.update { $0.heldRatings = held }
        let app = makeApp(store: LocalStore(fileURL: stateFile))
        #expect(app.ratings.isEmpty)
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
        let odd = try JSONDecoder().decode(LocalState.self, from: Data(#"{"recentSearches":["heat"],"ratingAsks":"x","heldRatings":[1]}"#.utf8))
        #expect(odd.recentSearches == ["heat"])
        #expect(odd.ratingAsks.isEmpty && odd.heldRatings == nil)
    }
}
