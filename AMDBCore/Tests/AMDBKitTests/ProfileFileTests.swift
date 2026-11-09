import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

struct ProfileFileTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    static func profile(_ name: String = "Sara", now: Date = t0) -> Profile {
        Profile(name: name, icon: .star, isMain: false, settings: AppSettings.defaults.personal, now: now)
    }
    static let heat = SavedTitle(CatalogItem(tmdbID: 7, mediaType: .movie, title: "Heat", posterPath: nil, backdropPath: nil,
                                             year: 1995))

    @Test func roundTripKeepsEverythingAndUnknownFields() throws {
        var profile = Self.profile()
        profile.watch.positions[42] = WatchProgress(seconds: 600, at: Self.t0, source: .device, watchedAt: Self.t0)
        profile.subtitleChoices[42] = SubtitleChoice(subtitleFileID: 0, language: "en", release: "English", putioKey: "k")
        var object = try JSONSerialization.jsonObject(with: ProfileFile.encode(profile)) as! [String: Any]
        object["kidsMode"] = true
        let read = try ProfileFile.decode(JSONSerialization.data(withJSONObject: object))
        #expect(read.sameContent(as: profile.with(extra: read.extra)))
        #expect(read.extra != nil)
        let written = try JSONSerialization.jsonObject(with: ProfileFile.encode(read)) as! [String: Any]
        #expect(written["kidsMode"] as? Bool == true)
        #expect((written["watch"] as? [String: Any])?["positions"] is [String: Any])
        #expect(written["subtitleChoices"] is [String: Any])
    }

    @Test func roundTripKeepsFractionalSeconds() throws {
        var profile = Self.profile()
        profile.watch.positions[1] = WatchProgress(seconds: 5, at: Self.t0.addingTimeInterval(0.25), source: .device)
        let read = try ProfileFile.decode(ProfileFile.encode(profile))
        #expect(read.watch.positions[1]?.at == Self.t0.addingTimeInterval(0.25))
        #expect(read == profile)
    }

    @Test func readsDatesWithoutFractions() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let read = try ProfileFile.decode(encoder.encode(Self.profile()))
        #expect(read.createdAt == Self.t0)
    }

    @Test func personalSettingsMissingFromANewerOrOlderFileUseTheDefaults() throws {
        let read = try JSONDecoder().decode(PersonalSettings.self, from: Data(#"{"subtitleLanguage":"fr","unsupportedVideoPlayer":"vlc"}"#.utf8))
        var expected = AppSettings.defaults.personal
        expected.subtitleLanguage = "fr"
        #expect(read == expected)
    }

    @Test func personalSettingsReadAndWriteAppSettings() {
        var settings = AppSettings.defaults
        var personal = settings.personal
        personal.episodeAlertHour = 20
        personal.unsupportedVideoPlayer = .convert
        settings.personal = personal
        #expect(settings.episodeAlertHour == 20)
        #expect(settings.unsupportedVideoPlayer == .convert)
        #expect(settings.personal == personal)
    }

    @Test func unknownIconsShowAsPopcorn() {
        #expect(ProfileIcon.named("dragon") == .popcorn)
        #expect(ProfileIcon.named("moon").symbol == "moon.stars.fill")
    }

    @Test func sameContentIgnoresOnlyTheSaveDate() {
        let profile = Self.profile()
        var later = profile
        later.updatedAt = Self.t0.addingTimeInterval(100)
        #expect(later.sameContent(as: profile))
        later.recentSearches = ["heat"]
        #expect(!later.sameContent(as: profile))
    }

    @Test func mergeTakesTheNewestOfEachPart() throws {
        let a0 = Self.profile()
        var a = a0, b = a0
        a.name = "Sara A"; a.identityAt = Self.t0.addingTimeInterval(10)
        b.settings.subtitleLanguage = "fr"; b.settingsAt = Self.t0.addingTimeInterval(20)
        a.watch.positions[1] = WatchProgress(seconds: 100, at: Self.t0.addingTimeInterval(5), source: .device)
        b.watch.positions[1] = WatchProgress(seconds: 900, at: Self.t0.addingTimeInterval(50), source: .device)
        b.watch.positions[2] = WatchProgress(seconds: 50, at: Self.t0, source: .device)
        a.myList = [MyListChange(title: Self.heat, at: Self.t0.addingTimeInterval(1), removed: false)]
        b.myList = [MyListChange(title: Self.heat, at: Self.t0.addingTimeInterval(2), removed: true)]
        let m = Profile.merged(a, b, now: Self.t0.addingTimeInterval(60))
        #expect(m.name == "Sara A")
        #expect(m.settings.subtitleLanguage == "fr")
        #expect(m.watch.positions[1]?.seconds == 900)
        #expect(m.watch.positions[2]?.seconds == 50)
        #expect(m.watch.positions.values.allSatisfy { $0.source == .otherDevice && !$0.pending })
        #expect(MyListLog.titles(m.myList).isEmpty)
    }

    @Test func mergeKeepsTheLatestWatchDateAndFollowedTombstones() {
        let a0 = Self.profile()
        var a = a0, b = a0
        a.watch.positions[1] = WatchProgress(seconds: 100, at: Self.t0.addingTimeInterval(50), source: .device,
                                             watchedAt: Self.t0.addingTimeInterval(5))
        b.watch.positions[1] = WatchProgress(seconds: 900, at: Self.t0.addingTimeInterval(5), source: .device,
                                             watchedAt: Self.t0.addingTimeInterval(80), pending: true)
        // Followed on one device, unfollowed later on the other: it stays unfollowed whichever copy is first.
        a.followed = [MyListChange(title: Self.heat, at: Self.t0.addingTimeInterval(3), removed: true)]
        b.followed = [MyListChange(title: Self.heat, at: Self.t0.addingTimeInterval(1), removed: false)]
        for m in [Profile.merged(a, b, now: Self.t0), Profile.merged(b, a, now: Self.t0)] {
            #expect(m.watch.positions[1]?.seconds == 100)
            #expect(m.watch.positions[1]?.watchedAt == Self.t0.addingTimeInterval(80))
            #expect(MyListLog.titles(m.followed).isEmpty)
            #expect(m.followed.count == 1)
        }
    }

    @Test func mergeJoinsHiddenCardsAndSubtitleChoices() {
        let a0 = Self.profile()
        var a = a0, b = a0
        a.watch.hiddenCards = [1: 10, 2: 20]
        b.watch.hiddenCards = [2: 99, 3: 30]
        a.subtitleChoices = [1: SubtitleChoice(subtitleFileID: 1, language: "en", release: "a"),
                             2: SubtitleChoice(subtitleFileID: 2, language: "en", release: "a")]
        b.subtitleChoices = [2: SubtitleChoice(subtitleFileID: 3, language: "fr", release: "b")]
        b.recentSearches = ["heat"]
        b.extra = Data(#"{"kidsMode":true}"#.utf8)
        b.updatedAt = Self.t0.addingTimeInterval(10)
        let m = Profile.merged(a, b, now: Self.t0)
        #expect(m.watch.hiddenCards == [1: 10, 2: 20, 3: 30])
        #expect(m.subtitleChoices[1]?.subtitleFileID == 1)
        #expect(m.subtitleChoices[2]?.language == "fr")
        #expect(m.recentSearches == ["heat"])
        #expect(m.extra == b.extra)
        #expect(m.updatedAt == b.updatedAt)
    }
}

private extension Profile {
    func with(extra: Data?) -> Profile {
        var profile = self
        profile.extra = extra
        return profile
    }
}
