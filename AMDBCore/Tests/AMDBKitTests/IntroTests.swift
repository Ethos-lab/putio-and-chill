import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// Where a TV episode's intro is: the server's marker, a chapter, then TheIntroDB; a range that looks wrong is dropped.
@Suite struct IntroTests {
    // MARK: Chapter names

    @Test(arguments: ["Intro", "Opening", "Opening Credits", "OP", "intro", "OPENING TITLES", "Title Sequence",
                      "Main Titles", "OP: Theme", "Opening Theme", "Opening Titles", "Opening Sequence"])
    func introNames(_ name: String) {
        #expect(Intro.isIntroName(name), "\(name)")
    }

    @Test(arguments: ["Recap", "Previously on", "Ending", "Outro", "Preview", "Credits", "End Credits", "Intro + Recap",
                      "Previously On / Opening", "Introduction", "Chapter 1", "Opera", "Next Episode Preview", "",
                      "Cold Open / Intro", "Opening Scene", "Teaser", "Cold Open", "Opening Act"])
    func notIntroNames(_ name: String) {
        #expect(!Intro.isIntroName(name), "\(name)")
    }

    // MARK: Plausibility

    @Test func plausibleRanges() {
        #expect(Intro.isPlausible(start: 0, end: 60, duration: 2600))
        #expect(Intro.isPlausible(start: 30, end: 35, duration: 2600), "5 s")
        #expect(Intro.isPlausible(start: 0, end: 300, duration: 2600), "300 s")
        #expect(Intro.isPlausible(start: 0, end: 60, duration: 0), "the duration unknown")
        #expect(Intro.isPlausible(start: 1240, end: 1300, duration: 2600), "ends at half")
    }

    @Test func implausibleRanges() {
        #expect(!Intro.isPlausible(start: 30, end: 34, duration: 2600), "4 s")
        #expect(!Intro.isPlausible(start: 0, end: 301, duration: 2600), "301 s")
        #expect(!Intro.isPlausible(start: 1250, end: 1310, duration: 2600), "ends past half")
        #expect(!Intro.isPlausible(start: -5, end: 60, duration: 2600), "before the start")
        #expect(!Intro.isPlausible(start: 60, end: 0, duration: 2600))
        #expect(!Intro.isPlausible(start: .nan, end: 60, duration: 2600))
        #expect(!Intro.isPlausible(start: 0, end: .infinity, duration: 0))
    }

    // MARK: Chapters

    @Test func theIntroChapter() {
        let chapters = [ChapterMark(name: "Cold Open", start: 0, duration: 120),
                        ChapterMark(name: "Opening", start: 120, duration: 45),
                        ChapterMark(name: "Part 1", start: 165, duration: 1200)]
        #expect(Intro.chapterRange(chapters, duration: 2600) == IntroRange(start: 120, end: 165, source: .chapter))
    }

    @Test func chaptersInAnyOrder() {
        let chapters = [ChapterMark(name: "Part 1", start: 90, duration: 1200), ChapterMark(name: "Intro", start: 0, duration: 90)]
        #expect(Intro.chapterRange(chapters, duration: 2600) == IntroRange(start: 0, end: 90, source: .chapter))
    }

    @Test func aChapterWithoutADurationEndsAtTheNext() {
        let chapters = [ChapterMark(name: "Intro", start: 10, duration: 0), ChapterMark(name: "Part 1", start: 70, duration: 0)]
        #expect(Intro.chapterRange(chapters, duration: 2600) == IntroRange(start: 10, end: 70, source: .chapter))
    }

    @Test func anImplausibleIntroChapterIsDropped() {
        #expect(Intro.chapterRange([ChapterMark(name: "Intro", start: 0, duration: 600)], duration: 2600) == nil)
        #expect(Intro.chapterRange([ChapterMark(name: "Intro", start: 0, duration: 3)], duration: 2600) == nil)
        #expect(Intro.chapterRange([ChapterMark(name: "Recap", start: 0, duration: 60)], duration: 2600) == nil)
    }

    // MARK: Source order

    @Test func theServerBeatsTheChapterBeatsTheDatabase() {
        let chapters = [ChapterMark(name: "Intro", start: 20, duration: 60)]
        #expect(Intro.range(server: 10...70, chapters: chapters, database: 30...90, duration: 2600)
            == IntroRange(start: 10, end: 70, source: .server))
        #expect(Intro.range(server: nil, chapters: chapters, database: 30...90, duration: 2600)
            == IntroRange(start: 20, end: 80, source: .chapter))
        #expect(Intro.range(server: nil, chapters: [], database: 30...90, duration: 2600)
            == IntroRange(start: 30, end: 90, source: .database))
        #expect(Intro.range(server: nil, chapters: [], database: nil, duration: 2600) == nil)
    }

    @Test func anImplausibleSourceFallsToTheNext() {
        let chapters = [ChapterMark(name: "Intro", start: 20, duration: 2)]
        #expect(Intro.range(server: 0...400, chapters: chapters, database: 30...90, duration: 2600)
            == IntroRange(start: 30, end: 90, source: .database))
        #expect(Intro.range(server: nil, chapters: [], database: 1500...1560, duration: 2600) == nil, "past half")
    }
}

// MARK: - The cache

@Suite struct IntroCacheTests {
    static let day = 24 * 3600.0

    @Test func keyIsShowSeasonEpisode() {
        #expect(IntroCache.key(showTMDBID: 1399, season: 2, episode: 3) == "1399-s2-e3")
    }

    @Test func aFoundRangeIsKeptThirtyDays() async {
        let cache = IntroCache(fileURL: nil)
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        await cache.store(.found(start: 0, end: 60), for: "k", now: t0)
        #expect(await cache.fresh("k", now: t0.addingTimeInterval(29 * Self.day)) == .found(start: 0, end: 60))
        #expect(await cache.fresh("k", now: t0.addingTimeInterval(30 * Self.day + 1)) == nil)
    }

    @Test func noneIsKeptThreeDays() async {
        let cache = IntroCache(fileURL: nil)
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        await cache.store(.none, for: "k", now: t0)
        #expect(await cache.fresh("k", now: t0.addingTimeInterval(2 * Self.day)) == IntroCache.Entry.none)
        #expect(await cache.fresh("k", now: t0.addingTimeInterval(3 * Self.day + 1)) == nil)
    }

    @Test func survivesARelaunch() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "intro-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let now = Date()
        await IntroCache(fileURL: url).store(.found(start: 5, end: 65), for: "1-s1-e1", now: now)
        await IntroCache(fileURL: url).store(.none, for: "1-s1-e2", now: now)
        let reread = IntroCache(fileURL: url)
        #expect(await reread.fresh("1-s1-e1", now: now) == .found(start: 5, end: 65))
        #expect(await reread.fresh("1-s1-e2", now: now) == IntroCache.Entry.none)
    }

    @Test func liveFileSitsWithTheOtherCaches() {
        #expect(IntroCache.defaultURL() == StorageLocation.directory.appending(path: "intro-times-v1.json"))
    }
}

// MARK: - The setting

@Suite struct SkipIntrosSettingTests {
    @Test func offByDefault() throws {
        #expect(!AppSettings.defaults.skipIntros)
        #expect(!AppSettings.defaults.personal.skipIntros)
        let older = try JSONDecoder().decode(PersonalSettings.self, from: Data(#"{"subtitleLanguage":"fr"}"#.utf8))
        #expect(!older.skipIntros, "a file from before build 59")
        let odd = try JSONDecoder().decode(PersonalSettings.self, from: Data(#"{"skipIntros":"sometimes"}"#.utf8))
        #expect(!odd.skipIntros, "a value this build can't read")
        let olderApp = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"autoPlayNextEpisode":false}"#.utf8))
        #expect(!olderApp.skipIntros)
    }

    @Test func aPersonalSetting() throws {
        var settings = AppSettings.defaults
        var personal = settings.personal
        personal.skipIntros = true
        #expect(personal != AppSettings.defaults.personal)
        settings.personal = personal
        #expect(settings.skipIntros)
        #expect(settings.personal == personal)
        let saved = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(settings))
        #expect(saved.skipIntros)
        var profile = ProfileFileTests.profile()
        profile.settings = personal
        let read = try ProfileFile.decode(ProfileFile.encode(profile))
        #expect(read.settings.skipIntros)
        #expect(read.settings.extra == nil, "a known setting")
    }
}
