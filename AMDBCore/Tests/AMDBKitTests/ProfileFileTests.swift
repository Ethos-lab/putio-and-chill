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

    @Test func datesRoundTripExactly() throws {
        var random = SeededRandom(seed: 42)
        for _ in 0..<10_000 {
            // Any instant from 1970 to 2100, at sub-millisecond precision.
            let date = Date(timeIntervalSince1970: Double.random(in: 0..<4_102_444_800, using: &random))
            let text = ProfileFile.string(from: date)
            let read = try #require(ProfileFile.date(from: text))
            #expect(ProfileFile.string(from: read) == text)
            #expect(ProfileFile.date(from: ProfileFile.string(from: read)) == read)
            #expect(abs(read.timeIntervalSince(date)) <= 0.0005 + 1e-6)
            // Any ".SSS" text reads back to itself.
            let ms = Int.random(in: 0..<1000, using: &random)
            let written = String(text.dropLast(4)) + String(format: "%03dZ", ms)
            #expect(ProfileFile.string(from: try #require(ProfileFile.date(from: written))) == written)
        }
        #expect(ProfileFile.string(from: Date(timeIntervalSince1970: 1_800_000_000.0004)) == "2027-01-15T08:00:00.000Z")
        #expect(ProfileFile.string(from: Date(timeIntervalSince1970: 1_800_000_000.9996)) == "2027-01-15T08:00:01.000Z")
        #expect(ProfileFile.string(from: Date(timeIntervalSince1970: -0.25)) == "1969-12-31T23:59:59.750Z")
    }

    @Test func readsOtherDateForms() {
        let t = 1_800_000_000.0
        #expect(ProfileFile.date(from: "2027-01-15T08:00:00Z")?.timeIntervalSince1970 == t)
        #expect(ProfileFile.date(from: "2027-01-15T08:00:00.5Z")?.timeIntervalSince1970 == t + 0.5)
        #expect(abs((ProfileFile.date(from: "2027-01-15T08:00:00.123456Z")?.timeIntervalSince1970 ?? 0) - (t + 0.123456)) < 1e-6)
        #expect(ProfileFile.date(from: "2027-01-15T10:00:00.250+02:00")?.timeIntervalSince1970 == t + 0.25)
        #expect(ProfileFile.date(from: "2027-01-15T08:00:00.Z") == nil)
        #expect(ProfileFile.date(from: "yesterday") == nil)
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
        personal.subtitleLanguage = "fr"
        settings.personal = personal
        #expect(settings.episodeAlertHour == 20)
        #expect(settings.subtitleLanguage == "fr")
        #expect(settings.personal == personal)
    }

    /// Downloads and the player for unsupported videos are the device's: a profile applied here never changes them.
    @Test func deviceSettingsStayOnTheDevice() {
        var settings = AppSettings.defaults
        settings.preferDownloads = false
        settings.downloadDataSaver = true
        settings.unsupportedVideoPlayer = .convert
        var personal = AppSettings.defaults.personal
        personal.audioLanguage = "fr"
        settings.personal = personal
        #expect(settings.audioLanguage == "fr")
        #expect(!settings.preferDownloads)
        #expect(settings.downloadDataSaver)
        #expect(settings.unsupportedVideoPlayer == .convert)
    }

    /// Settings a newer build adds (and the device settings older files still carry) are kept and written back.
    @Test func unknownPersonalSettingsSurviveARoundTrip() throws {
        var object = try JSONSerialization.jsonObject(with: ProfileFile.encode(Self.profile())) as! [String: Any]
        var settings = object["settings"] as! [String: Any]
        settings["preferDownloads"] = false
        settings["kidsLock"] = ["on": true]
        object["settings"] = settings
        let read = try ProfileFile.decode(JSONSerialization.data(withJSONObject: object))
        #expect(read.settings == Self.profile().settings)
        let written = try JSONSerialization.jsonObject(with: ProfileFile.encode(read)) as! [String: Any]
        let writtenSettings = try #require(written["settings"] as? [String: Any])
        #expect(writtenSettings["preferDownloads"] as? Bool == false)
        #expect((writtenSettings["kidsLock"] as? [String: Any])?["on"] as? Bool == true)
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

/// A repeatable random source (SplitMix64), so a failing case can be reproduced.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
