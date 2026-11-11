import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// "Seen" belongs to the movie or episode, not the file: a profile keeps a mark per title (`TitleMarks`), so another
/// copy of a watched episode (downloaded again, another version, a server's copy) shows as watched; resume positions
/// stay per file.
@MainActor @Suite struct TitleMarksTests {
    static let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    static let day: TimeInterval = 86_400
    static let episode = LibraryMatch(tmdbID: 95396, mediaType: .tv, season: 2, episode: 4, confidence: 1, title: "Severance")
    static let movie = LibraryMatch(tmdbID: 603, mediaType: .movie, season: nil, episode: nil, confidence: 1, title: "The Matrix")
    static let episodeKey = "e:95396:2:4"

    static func file(_ id: Int64, _ name: String = "Severance.S02E04.mkv") -> PutioFile {
        PutioFile(id: id, name: name, fileType: "VIDEO")
    }

    func library(followsShared: Bool = false) -> LibraryIndex {
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.adoptWatchState(ProfileWatchState(), followsShared: followsShared)
        return library
    }

    func entry(_ library: LibraryIndex, _ id: Int64) throws -> LibraryEntry {
        try #require(library.entries.first { $0.id == id })
    }

    // MARK: Keys

    @Test func keys() {
        #expect(TitleMarks.key(Self.movie) == "m:603")
        #expect(TitleMarks.key(Self.episode) == Self.episodeKey)
        #expect(TitleMarks.key(LibraryMatch(tmdbID: 1, mediaType: .tv, season: 2, episode: nil, confidence: 1)) == nil,
                "a season pack's file isn't one episode")
        #expect(TitleMarks.key(nil) == nil)
    }

    // MARK: Recording

    @Test func aMarkIsRecordedWhenAFileIsWatched() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode)
        library.noteProgress(fileID: 12, seconds: 900, now: Self.t0)
        #expect(library.exportWatchState().titles.isEmpty, "started isn't seen")
        let finished = Self.t0.addingTimeInterval(1800.000_4)
        library.noteProgress(fileID: 12, seconds: 0, now: finished, watched: true)
        let mark = try #require(library.exportWatchState().titles[Self.episodeKey])
        #expect(mark.watched)
        #expect(mark.at == ProfileFile.rounded(finished), "to the millisecond, as the profile file keeps it")
    }

    @Test func anUnmatchedFileRecordsNoMark() async {
        let library = library()
        library.noteProgress(fileID: 77, seconds: 0, now: Self.t0, watched: true)
        #expect(library.exportWatchState().titles.isEmpty)
    }

    // MARK: Another copy

    @Test func anotherFileOfTheSameEpisodeShowsWatched() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode)
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        // The file is deleted, and the episode downloaded again (another release).
        await library.forget([12])
        await library.record(file: Self.file(20, "Severance.S02E04.2160p.mkv"), match: Self.episode)
        let again = try entry(library, 20)
        #expect(library.isWatched(again))
        #expect(library.isWatched(fileID: 20))
        #expect(!library.isFileWatched(again), "its own state: never played")
        #expect(library.resumeSeconds(for: again) == 0, "positions stay per file")
        #expect(library.startSeconds(for: again) == 0)
        #expect(library.exportWatchState().positions[20] == nil)
        #expect(library.watchedEpisodes(tmdbID: 95396, season: 2) == [4])
    }

    @Test func aWatchedEpisodeWithNoFileLeftStillCounts() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode)
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        await library.forget([12])
        #expect(library.hasWatchedMark(tmdbID: 95396, kind: .tv, season: 2, episode: 4))
        #expect(!library.hasWatchedMark(tmdbID: 95396, kind: .tv, season: 2, episode: 5))
        #expect(library.watchedEpisodes(tmdbID: 95396, season: 2) == [4])
    }

    @Test func anotherDeviceOfTheSameProfileSeesItOnItsOwnCopy() async throws {
        let here = library()
        await here.record(file: Self.file(12), match: Self.episode)
        here.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        var profile = ProfileFileTests.profile()
        profile.watch = here.exportWatchState()
        let read = try ProfileFile.decode(ProfileFile.encode(profile))

        // A device with a Plex copy of the episode, never played there.
        let there = library()
        await there.record(file: Self.file(-5, "S02E04.mkv"), match: Self.episode)
        there.adoptWatchState(read.watch, followsShared: false)
        #expect(there.isWatched(try entry(there, -5)))
    }

    @Test func aPeekAtTheOtherCopyKeepsItWatched() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode)
        await library.record(file: Self.file(20), match: Self.episode)
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        library.noteProgress(fileID: 20, seconds: 10, now: Self.t0.addingTimeInterval(60))
        #expect(library.isWatched(try entry(library, 20)))
        #expect(library.exportWatchState().titles[Self.episodeKey]?.watched == true)
    }

    @Test func anOlderPositionOnTheOtherCopyDoesntHideTheMark() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode)
        await library.record(file: Self.file(20), match: Self.episode)
        // Started the 4K copy first, then watched the whole episode on the 1080p one.
        library.noteProgress(fileID: 20, seconds: 600, now: Self.t0)
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0.addingTimeInterval(3600), watched: true)
        let other = try entry(library, 20)
        #expect(library.isWatched(other))
        #expect(library.startSeconds(for: other) == 0)
        #expect(library.resumeSeconds(for: other) == 600, "its own position stays")
    }

    // MARK: Rewatch

    @Test func aRewatchUnmarksEveryCopy() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode)
        await library.record(file: Self.file(20), match: Self.episode)
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        #expect(library.isWatched(try entry(library, 20)))
        let rewatch = Self.t0.addingTimeInterval(Self.day)
        library.noteProgress(fileID: 12, seconds: 600, now: rewatch)
        #expect(!library.isWatched(try entry(library, 12)))
        #expect(!library.isWatched(try entry(library, 20)), "seen again from the start: not watched on any copy")
        let mark = try #require(library.exportWatchState().titles[Self.episodeKey])
        #expect(!mark.watched)
        #expect(mark.at == ProfileFile.rounded(rewatch))
        // Watched to the end again: seen.
        library.noteProgress(fileID: 12, seconds: 0, now: rewatch.addingTimeInterval(3000), watched: true)
        #expect(library.isWatched(try entry(library, 20)))
    }

    @Test func aRewatchOnTheOtherCopyUnmarksTheTitle() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode)
        await library.record(file: Self.file(20), match: Self.episode)
        await library.record(file: Self.file(30), match: Self.episode)
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        library.noteProgress(fileID: 20, seconds: 600, now: Self.t0.addingTimeInterval(Self.day))
        #expect(!library.isWatched(try entry(library, 20)), "being watched again")
        #expect(!library.isWatched(try entry(library, 30)))
        #expect(library.isWatched(try entry(library, 12)), "its own state: watched to the end")
        #expect(library.exportWatchState().titles[Self.episodeKey]?.watched == false)
    }

    @Test func anOlderCopyDoesntUndoARewatch() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode)
        await library.record(file: Self.file(20), match: Self.episode)
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        library.noteProgress(fileID: 12, seconds: 600, now: Self.t0.addingTimeInterval(2 * Self.day))
        // Another device's copy watched to the end before the rewatch.
        library.noteProfileCopy(positions: [20: WatchProgress(seconds: 0, at: Self.t0.addingTimeInterval(Self.day),
                                                              source: .otherDevice, finishedAt: Self.t0.addingTimeInterval(Self.day))],
                                hiddenCards: [:], titles: [Self.episodeKey: TitleMark(watched: true, at: Self.t0.addingTimeInterval(Self.day))])
        #expect(library.exportWatchState().titles[Self.episodeKey]?.watched == false)
        // A later watch elsewhere wins.
        let later = Self.t0.addingTimeInterval(3 * Self.day)
        library.noteProfileCopy(positions: [:], hiddenCards: [:], titles: [Self.episodeKey: TitleMark(watched: true, at: later)])
        #expect(library.exportWatchState().titles[Self.episodeKey] == TitleMark(watched: true, at: later))
    }

    @Test func putiosRewatchUnmarksTheMainProfilesTitle() async throws {
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.configure(putio: FakePutio(), catalog: nil)
        await library.record(file: Self.file(12), match: Self.episode)
        await library.record(file: Self.file(20), match: Self.episode)
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        library.markSent(fileID: 12, at: Self.t0)
        library.notePutioPositions([12: 900], readAt: Self.t0.addingTimeInterval(Self.day))
        #expect(!library.isWatched(try entry(library, 20)))
        #expect(library.exportWatchState().titles[Self.episodeKey]?.watched == false)
    }

    @Test func theMainProfilesServerPlayedStateMarksTheTitle() async throws {
        let source = FakeSource(items: [FakeSource.item("b", name: "The.Matrix.1999.mkv", progress: SourceProgress(seconds: 0, played: true))])
        let catalog = FakeCatalog(movieSearch: ["the matrix": [AMDBKitTests.movie(603, "The Matrix", year: 1999)]])
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.configure(sources: [source], putio: nil, catalog: catalog)
        await library.refresh()
        #expect(library.exportWatchState().titles["m:603"]?.watched == true)
    }

    // MARK: Continue Watching, history

    @Test func aCopyDownloadedAgainIsNoPlayToFollowUp() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode)
        await library.record(file: Self.file(21, "Severance.S02E05.mkv"),
                             match: LibraryMatch(tmdbID: 95396, mediaType: .tv, season: 2, episode: 5, confidence: 1, title: "Severance"))
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0, watched: true)
        #expect(library.continueWatchingCards.first?.upNext?.episode == 5)
        await library.forget([12])
        await library.record(file: Self.file(20, "Severance.S02E04.2160p.mkv"), match: Self.episode)
        #expect(library.continueWatchingCards.isEmpty, "never played: no card of its own")
    }

    @Test func aCopyStartedBeforeTheTitleWasSeenGivesUpNextNotResume() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode)
        await library.record(file: Self.file(20), match: Self.episode)
        await library.record(file: Self.file(21, "Severance.S02E05.mkv"),
                             match: LibraryMatch(tmdbID: 95396, mediaType: .tv, season: 2, episode: 5, confidence: 1, title: "Severance"))
        library.noteProgress(fileID: 20, seconds: 600, now: Self.t0)
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0.addingTimeInterval(3600), watched: true)
        await library.forget([12])
        #expect(library.continueWatchingCards.map(\.id) == ["upnext-95396"])
    }

    @Test func titlesSeenWithNoFileLeftJoinTheHistoryOnceLookedUp() async throws {
        let library = library()
        await library.record(file: Self.file(40, "The.Matrix.mkv"), match: Self.movie)
        await library.record(file: Self.file(12), match: Self.episode)
        library.noteProgress(fileID: 40, seconds: 0, now: Self.t0, watched: true)
        library.noteProgress(fileID: 12, seconds: 0, now: Self.t0.addingTimeInterval(60), watched: true)
        #expect(library.seenTitlesNotInLibrary.isEmpty, "both in the library")
        await library.forget([40, 12])
        let seen = library.seenTitlesNotInLibrary
        #expect(seen.map(\.id) == ["tv-95396", "movie-603"])
        #expect(seen.allSatisfy { $0.finished })
        #expect(seen.last?.lastSeen == Self.t0)
        // Known by id only: not counted until looked up (no name to show).
        #expect(WatchHistory(fileURL: nil).titles(played: [], seen: seen).isEmpty)
    }

    // MARK: Merge

    @Test func mergeKeepsTheNewestPerTitle() {
        let a: [String: TitleMark] = ["m:1": TitleMark(watched: true, at: Self.t0),
                                      "m:2": TitleMark(watched: false, at: Self.t0.addingTimeInterval(10)),
                                      "m:3": TitleMark(watched: true, at: Self.t0)]
        let b: [String: TitleMark] = ["m:1": TitleMark(watched: false, at: Self.t0.addingTimeInterval(5)),
                                      "m:2": TitleMark(watched: true, at: Self.t0.addingTimeInterval(5)),
                                      "m:4": TitleMark(watched: true, at: Self.t0)]
        let merged = TitleMarks.merged(a, b, now: Self.t0)
        #expect(merged == ["m:1": TitleMark(watched: false, at: Self.t0.addingTimeInterval(5)),
                           "m:2": TitleMark(watched: false, at: Self.t0.addingTimeInterval(10)),
                           "m:3": TitleMark(watched: true, at: Self.t0),
                           "m:4": TitleMark(watched: true, at: Self.t0)])
        #expect(TitleMarks.merged(b, a, now: Self.t0) == merged)
    }

    /// Two marks of a title from the same millisecond: unwatched wins, whichever copy comes first and wherever they
    /// meet (two profile copies, a copy from another device, the saved library, a play here), so copies converge.
    @Test func aTieGoesToUnwatchedEverywhere() async throws {
        let watched = TitleMark(watched: true, at: Self.t0), unwatched = TitleMark(watched: false, at: Self.t0)
        #expect(TitleMarks.merged(["m:1": watched], ["m:1": unwatched], now: Self.t0) == ["m:1": unwatched])
        #expect(TitleMarks.merged(["m:1": unwatched], ["m:1": watched], now: Self.t0) == ["m:1": unwatched])
        var a = ProfileFileTests.profile(), b = a
        a.watch.titles = ["m:1": watched]
        b.watch.titles = ["m:1": unwatched]
        #expect(Profile.merged(a, b, now: Self.t0).watch.titles == ["m:1": unwatched])
        #expect(Profile.merged(b, a, now: Self.t0).watch.titles == ["m:1": unwatched])

        let library = library()
        await library.record(file: Self.file(12), match: Self.episode)
        library.noteProfileCopy(positions: [:], hiddenCards: [:], titles: [Self.episodeKey: watched])
        library.noteProfileCopy(positions: [:], hiddenCards: [:], titles: [Self.episodeKey: unwatched])
        #expect(library.exportWatchState().titles[Self.episodeKey] == unwatched, "another device's copy")
        library.noteProfileCopy(positions: [:], hiddenCards: [:], titles: [Self.episodeKey: watched])
        #expect(library.exportWatchState().titles[Self.episodeKey] == unwatched)

        // A play here started again in the same millisecond the title was marked watched.
        let other = self.library()
        await other.record(file: Self.file(12), match: Self.episode)
        other.noteProfileCopy(positions: [:], hiddenCards: [:], titles: [Self.episodeKey: watched])
        other.noteProgress(fileID: 12, seconds: 900, now: Self.t0)
        #expect(other.exportWatchState().titles[Self.episodeKey] == unwatched, "a play here")

        // The saved library and what's in memory.
        let cache = LibraryCache(fileURL: nil)
        await cache.save(LibrarySnapshot(entries: [LibraryEntry(file: Self.file(12), match: Self.episode, folderName: nil)],
                                         updatedAt: Self.t0, titleMarks: [Self.episodeKey: unwatched]))
        let launched = LibraryIndex(store: LocalStore(fileURL: nil), cache: cache)
        launched.configure(putio: FakePutio(), catalog: nil)
        launched.noteProfileCopy(positions: [:], hiddenCards: [:], titles: [Self.episodeKey: watched])
        await launched.loadCached()
        #expect(launched.exportWatchState().titles[Self.episodeKey] == unwatched, "the saved library")
    }

    @Test func oldUnwatchedMarksAreDroppedButWatchedOnesStay() {
        let old = Self.t0.addingTimeInterval(-100 * Self.day)
        let marks: [String: TitleMark] = ["m:1": TitleMark(watched: false, at: old), "m:2": TitleMark(watched: true, at: old),
                                          "m:3": TitleMark(watched: false, at: Self.t0.addingTimeInterval(-80 * Self.day))]
        #expect(Set(TitleMarks.merged(marks, [:], now: Self.t0).keys) == ["m:2", "m:3"])
    }

    @Test func profilesMergeTheirMarks() {
        var a = ProfileFileTests.profile()
        var b = a
        a.watch.titles = ["m:1": TitleMark(watched: true, at: Self.t0)]
        b.watch.titles = ["m:1": TitleMark(watched: false, at: Self.t0.addingTimeInterval(1)),
                          "m:2": TitleMark(watched: true, at: Self.t0)]
        b.updatedAt = Self.t0.addingTimeInterval(-10)
        let merged = Profile.merged(a, b, now: Self.t0)
        #expect(merged.watch.titles == ["m:1": TitleMark(watched: false, at: Self.t0.addingTimeInterval(1)),
                                        "m:2": TitleMark(watched: true, at: Self.t0)])
    }

    // MARK: File

    @Test func theFileKeepsMarksAtTheTopSoOlderBuildsKeepThem() throws {
        var profile = ProfileFileTests.profile()
        profile.watch.titles = ["m:603": TitleMark(watched: true, at: Self.t0),
                                Self.episodeKey: TitleMark(watched: false, at: Self.t0.addingTimeInterval(0.25))]
        let data = try ProfileFile.encode(profile)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        // An older build keeps unknown top-level fields (never ones inside "watch").
        let seen = try #require(object["seen"] as? [String: [String: String]])
        #expect(seen["m:603"] == ["watchedAt": "2027-01-15T08:00:00.000Z"])
        #expect(seen[Self.episodeKey] == ["unwatchedAt": "2027-01-15T08:00:00.250Z"])
        #expect((object["watch"] as? [String: Any])?["titles"] == nil)
        let read = try ProfileFile.decode(data)
        #expect(read == profile)
        #expect(read.extra == nil)
    }

    @Test func aFileWithoutMarksReadsAsNone() throws {
        var object = try #require(try JSONSerialization.jsonObject(with: ProfileFile.encode(ProfileFileTests.profile())) as? [String: Any])
        object["seen"] = nil
        let read = try ProfileFile.decode(JSONSerialization.data(withJSONObject: object))
        #expect(read.watch.titles.isEmpty)
    }

    static func object(_ data: Data) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    /// A newer build's marks this build can't read are written back as they were, so a save here doesn't remove them.
    @Test func marksThisBuildCantReadSurviveASave() throws {
        var profile = ProfileFileTests.profile()
        profile.watch.titles = ["m:603": TitleMark(watched: true, at: Self.t0)]
        var object = try Self.object(ProfileFile.encode(profile))
        var seen = try #require(object["seen"] as? [String: Any])
        seen["m:604"] = ["watchedAt": "a newer kind of date"]
        seen["e:1:1:1"] = ["rewatchedAt": "2027-01-15T08:00:00.000Z", "times": 2]
        seen["m:605"] = ["watchedAt": "not a date either"]
        object["seen"] = seen
        let read = try ProfileFile.decode(JSONSerialization.data(withJSONObject: object))
        #expect(read.watch.titles == ["m:603": TitleMark(watched: true, at: Self.t0)])

        // Saved here after a change, merged with another copy on the way, and watched here (m:605: this build's own).
        var changed = read
        changed.watch.titles["m:700"] = TitleMark(watched: true, at: Self.t0.addingTimeInterval(60))
        changed.watch.titles["m:605"] = TitleMark(watched: true, at: Self.t0.addingTimeInterval(90))
        changed.updatedAt = Self.t0.addingTimeInterval(120)
        let other = ProfileFileTests.profile()
        let saved = Profiles.asSaved(Profile.merged(other, changed, now: Self.t0.addingTimeInterval(120)))
        let written = try #require(try Self.object(ProfileFile.encode(saved))["seen"] as? [String: Any])
        #expect(written["m:604"] as? [String: String] == ["watchedAt": "a newer kind of date"])
        let rewatched = try #require(written["e:1:1:1"] as? [String: Any])
        #expect(rewatched["rewatchedAt"] as? String == "2027-01-15T08:00:00.000Z")
        #expect(rewatched["times"] as? Int == 2)
        #expect(written["m:605"] as? [String: String] == ["watchedAt": ProfileFile.string(from: Self.t0.addingTimeInterval(90))])
        #expect(written["m:603"] != nil && written["m:700"] != nil)
        #expect(saved.watch.titles.count == 3)
    }

    /// Build 53 keeps `seen` as an unknown field and can write an old copy of it back (with newer positions, say):
    /// the newest-wins merge here keeps every newer mark.
    @Test func build53WritingBackAnOldSeenLosesNoMark() throws {
        var mine = ProfileFileTests.profile()
        mine.watch.titles = [Self.episodeKey: TitleMark(watched: true, at: Self.t0), "m:603": TitleMark(watched: true, at: Self.t0)]
        mine.updatedAt = Self.t0
        let first = try ProfileFile.encode(mine)
        // This device then: the episode started again, another movie seen.
        mine.watch.titles[Self.episodeKey] = TitleMark(watched: false, at: Self.t0.addingTimeInterval(Self.day))
        mine.watch.titles["m:604"] = TitleMark(watched: true, at: Self.t0.addingTimeInterval(Self.day))
        mine.updatedAt = Self.t0.addingTimeInterval(Self.day)
        // Build 53 read the first file, kept "seen" as it was, and saved later with a new position.
        var old = try Self.object(first)
        var watch = try #require(old["watch"] as? [String: Any])
        var positions = watch["positions"] as? [String: Any] ?? [:]
        positions["42"] = ["seconds": 600, "at": ProfileFile.string(from: Self.t0.addingTimeInterval(2 * Self.day)),
                           "source": "device", "pending": false]
        watch["positions"] = positions
        old["watch"] = watch
        old["updatedAt"] = ProfileFile.string(from: Self.t0.addingTimeInterval(2 * Self.day))
        let theirs = try ProfileFile.decode(JSONSerialization.data(withJSONObject: old))
        #expect(theirs.watch.titles[Self.episodeKey]?.watched == true, "the old mark")
        for merged in [Profile.merged(mine, theirs, now: Self.t0.addingTimeInterval(2 * Self.day)),
                       Profile.merged(theirs, mine, now: Self.t0.addingTimeInterval(2 * Self.day))] {
            let saved = Profiles.asSaved(merged)
            #expect(saved.watch.titles == mine.watch.titles)
            #expect(saved.watch.positions[42]?.seconds == 600, "build 53's change is kept too")
            #expect(!saved.sameContent(as: theirs), "sent back to put.io")
        }
    }

    // MARK: Migration

    @Test func marksComeFromPositionsWatchedBeforeThisBuild() async throws {
        let library = library()
        await library.record(file: Self.file(12), match: Self.episode)
        await library.record(file: Self.file(40, "The.Matrix.mkv"), match: Self.movie)
        let finished = Self.t0.addingTimeInterval(0.123_4)
        // A profile file from before marks: watched files, nothing else.
        library.adoptWatchState(ProfileWatchState(positions: [
            12: WatchProgress(seconds: 0, at: finished, source: .otherDevice, watchedAt: finished, finishedAt: finished),
            40: WatchProgress(seconds: 900, at: finished, source: .otherDevice, watchedAt: finished),
            99: WatchProgress(seconds: 0, at: finished, source: .otherDevice, finishedAt: finished),
        ]), followsShared: false)
        #expect(library.exportWatchState().titles == [Self.episodeKey: TitleMark(watched: true, at: ProfileFile.rounded(finished))])
    }

    static func logged(_ fileID: Int64, seconds: Int = 0, at: Date, watched: Bool = true) -> WatchLogEntry {
        WatchLogEntry(fileID: fileID, name: "Severance.S02E04.mkv", tmdbID: 95396, kind: .tv, season: 2, episode: 4,
                      title: "Severance", seconds: seconds, at: at, watched: watched)
    }

    /// The tester's case: an episode watched and deleted before marks, downloaded again since. Its old position has no
    /// file to match, but the watch log knows the play's title.
    @Test func marksComeFromTheWatchLog() async throws {
        let library = library()
        let watched = Self.t0.addingTimeInterval(0.123_4)
        // The old copy is gone from put.io; the profile's file still has its position (equal to the log's).
        library.goneFiles = [900]
        let old = WatchProgress(seconds: 0, at: watched, source: .otherDevice, watchedAt: watched, finishedAt: watched)
        library.adoptWatchState(ProfileWatchState(positions: [900: old]), followsShared: false)
        library.noteOtherDevices([Self.logged(900, at: watched)], now: Self.t0)
        #expect(library.exportWatchState().titles == [Self.episodeKey: TitleMark(watched: true, at: ProfileFile.rounded(watched))])
        await library.record(file: Self.file(901), match: Self.episode)
        #expect(library.isWatched(try entry(library, 901)), "the copy downloaded again")
    }

    @Test func aStartedPlayInTheLogMarksNothingAndAnOlderWatchedOneLosesToARewatch() async throws {
        let library = library()
        library.goneFiles = [900, 901]
        library.noteOtherDevices([Self.logged(900, seconds: 600, at: Self.t0, watched: false)], now: Self.t0)
        #expect(library.exportWatchState().titles.isEmpty, "started isn't seen")
        library.noteProfileCopy(positions: [:], hiddenCards: [:],
                                titles: [Self.episodeKey: TitleMark(watched: false, at: Self.t0.addingTimeInterval(Self.day))])
        library.noteOtherDevices([Self.logged(901, at: Self.t0)], now: Self.t0)
        #expect(library.exportWatchState().titles[Self.episodeKey]?.watched == false)
    }

    /// A play first known from another device's log, of a file this library doesn't have yet: added to the library
    /// before its position, so the play marks its title.
    @Test func anotherDevicesFirstPlayMarksItsTitle() async throws {
        let library = library()
        library.noteOtherDevices([Self.logged(902, at: Self.t0)], now: Self.t0)
        #expect(library.entries.contains { $0.id == 902 })
        #expect(library.exportWatchState().titles[Self.episodeKey]?.watched == true)
        // Started again on another device, a day later, on another new copy: the title is unwatched again.
        library.noteOtherDevices([Self.logged(903, seconds: 900, at: Self.t0.addingTimeInterval(Self.day), watched: false)],
                                 now: Self.t0)
        #expect(library.exportWatchState().titles[Self.episodeKey]
            == TitleMark(watched: false, at: ProfileFile.rounded(Self.t0.addingTimeInterval(Self.day))))
    }

    @Test func marksComeFromTheSavedLibraryAtLaunch() async throws {
        let cache = LibraryCache(fileURL: nil)
        let finished = Self.t0
        let entry = LibraryEntry(file: Self.file(12), match: Self.episode, folderName: nil)
        await cache.save(LibrarySnapshot(entries: [entry], updatedAt: Self.t0, positions: [
            12: WatchProgress(seconds: 0, at: finished, source: .device, watchedAt: finished, finishedAt: finished),
        ]))
        let library = LibraryIndex(store: LocalStore(fileURL: nil), cache: cache)
        library.configure(putio: FakePutio(), catalog: nil)
        await library.loadCached()
        #expect(library.exportWatchState().titles[Self.episodeKey]?.watched == true)
    }

    @Test func aCaptureCarriesTheMarksIntoTheProfile() async throws {
        let app = AppProfilesTests().makeApp()
        await app.startProfiles(now: ProfilesTests.now)
        let main = try #require(app.profiles.active)
        await app.library.record(file: Self.file(12), match: Self.episode)
        app.library.noteProgress(fileID: 12, seconds: 0, now: ProfilesTests.now, watched: true)
        let captured = await app.captureProfile(into: main, now: ProfilesTests.now.addingTimeInterval(60))
        #expect(captured.watch.titles[Self.episodeKey]?.watched == true)
        let again = await app.captureProfile(into: captured, now: ProfilesTests.now.addingTimeInterval(90))
        #expect(again.sameContent(as: captured), "nothing new: the same profile")
    }

    // MARK: Pruning

    @Test func positionsOfFilesGoneOverThirtyDaysArePruned() async throws {
        let putio = LibraryIndexTests.tree()
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.configure(putio: putio, catalog: LibraryIndexTests.catalog)
        await library.refresh(now: Self.t0)
        library.noteProgress(fileID: 11, seconds: 0, now: Self.t0, watched: true)
        library.markSent(fileID: 11, at: Self.t0)
        library.removeFromContinueWatching(.resume(try entry(library, 10)))
        library.noteProgress(fileID: 10, seconds: 700, now: Self.t0)
        library.markSent(fileID: 10, at: Self.t0)
        library.noteProgress(fileID: 14, seconds: 300, now: Self.t0)
        library.markSent(fileID: 14, at: Self.t0)
        // A position put.io was never sent: never pruned.
        library.noteProgress(fileID: 12, seconds: 400, now: Self.t0)
        try await putio.deleteFiles(ids: [10, 11, 12])

        await library.refresh(now: Self.t0.addingTimeInterval(Self.day))
        #expect(library.missingSince[11] == Self.t0.addingTimeInterval(Self.day))
        await library.refresh(now: Self.t0.addingTimeInterval(20 * Self.day))
        #expect(library.missingSince[11] == Self.t0.addingTimeInterval(Self.day), "the first time it was missing")
        #expect(library.longGone(now: Self.t0.addingTimeInterval(30 * Self.day)).isEmpty, "not before 30 days")
        #expect(library.exportWatchState().positions[11] != nil)

        await library.refresh(now: Self.t0.addingTimeInterval(32 * Self.day))
        #expect(library.longGone(now: Self.t0.addingTimeInterval(32 * Self.day)) == [10, 11, 12])
        let state = library.exportWatchState()
        #expect(state.positions[11] == nil)
        #expect(state.positions[10] == nil)
        #expect(state.hiddenCards[10] == nil)
        #expect(state.positions[12]?.pending == true, "unsent: kept")
        #expect(state.positions[14]?.seconds == 300, "still in the library: kept")
        #expect(state.titles["m:949"]?.watched == true, "the mark stays")
    }

    @Test func aFileBackInTheLibraryIsntMissing() async throws {
        let putio = LibraryIndexTests.tree()
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.configure(putio: putio, catalog: LibraryIndexTests.catalog)
        await library.refresh(now: Self.t0)
        library.noteProgress(fileID: 11, seconds: 700, now: Self.t0)
        await library.forget([11], now: Self.t0)
        #expect(library.missingSince[11] == Self.t0)
        await library.refresh(now: Self.t0.addingTimeInterval(40 * Self.day))
        #expect(library.missingSince[11] == nil, "put.io still has it")
        #expect(library.longGone(now: Self.t0.addingTimeInterval(40 * Self.day)).isEmpty)
        #expect(library.exportWatchState().positions[11]?.seconds == 700)
    }

    @Test func aFailedReadStartsNoClock() async throws {
        let putio = LibraryIndexTests.tree()
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.configure(putio: putio, catalog: LibraryIndexTests.catalog)
        await library.refresh(now: Self.t0)
        library.noteProgress(fileID: 777, seconds: 700, now: Self.t0)
        putio.failsListing = true
        await library.refresh(now: Self.t0.addingTimeInterval(Self.day))
        #expect(library.missingSince.isEmpty)
        putio.failsListing = false
        await library.refresh(now: Self.t0.addingTimeInterval(2 * Self.day))
        #expect(library.missingSince[777] == Self.t0.addingTimeInterval(2 * Self.day))
    }

    @Test func anotherSourcesFileNeverSeenHereIsNeverPruned() async throws {
        let putio = LibraryIndexTests.tree()
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.configure(putio: putio, catalog: LibraryIndexTests.catalog)
        // A Plex copy another device of this profile played: this device can't tell whether it's still there.
        library.noteProfileCopy(positions: [-42: WatchProgress(seconds: 700, at: Self.t0, source: .otherDevice)], hiddenCards: [:],
                                titles: [:])
        await library.refresh(now: Self.t0)
        await library.refresh(now: Self.t0.addingTimeInterval(60 * Self.day))
        #expect(library.missingSince[-42] == nil)
        #expect(library.exportWatchState().positions[-42] != nil)
    }

    // MARK: Pruning only what's known to be gone

    /// put.io's tree, plus a folder outside the library ("Downloads": not Movies or TV) with a video in it.
    static func treeWithDownloads() -> FakePutio {
        let putio = LibraryIndexTests.tree()
        putio.add(PutioFile(id: 3, name: "Downloads", fileType: "FOLDER"), to: 0)
        putio.add(PutioFile(id: 50, name: "Heat.1995.mkv", fileType: "VIDEO", size: 2_000_000_000, parentId: 3), to: 3)
        return putio
    }

    /// Another profile's library (no put.io fallback for its positions).
    func samsLibrary(_ putio: FakePutio, maxFolders: Int = 2000) -> LibraryIndex {
        let library = LibraryIndex(store: LocalStore(fileURL: nil), maxFolders: maxFolders)
        library.configure(putio: putio, catalog: LibraryIndexTests.catalog)
        library.adoptWatchState(ProfileWatchState(), followsShared: false)
        return library
    }

    func refresh(_ library: LibraryIndex, days: [Double]) async {
        for day in days { await library.refresh(now: Self.t0.addingTimeInterval(day * Self.day)) }
    }

    @Test func aFilePlayedFromFilesIsNeverPruned() async throws {
        let putio = Self.treeWithDownloads()
        let library = samsLibrary(putio)
        await library.refresh(now: Self.t0)
        // Sam plays it from the Files tab: it's in no folder the library reads.
        library.notePlayed(LibraryEntry(file: try await putio.file(id: 50), match: nil, folderName: "Downloads"))
        library.noteProgress(fileID: 50, seconds: 700, now: Self.t0)
        await refresh(library, days: [1, 31, 62])
        #expect(library.missingSince[50] == nil, "put.io still has it")
        #expect(library.longGone(now: Self.t0.addingTimeInterval(62 * Self.day)).isEmpty)
        #expect(library.exportWatchState().positions[50]?.seconds == 700)
    }

    @Test func theFolderCapStartsNoClock() async throws {
        let putio = LibraryIndexTests.tree()
        // Only the top of put.io is read: Movies (and Heat in it) is past the cap.
        let library = samsLibrary(putio, maxFolders: 1)
        await library.refresh(now: Self.t0)
        #expect(!library.entries.contains { $0.id == 11 })
        library.noteProgress(fileID: 11, seconds: 700, now: Self.t0)
        await refresh(library, days: [1, 40])
        #expect(library.missingSince[11] == nil)
        #expect(library.exportWatchState().positions[11]?.seconds == 700)
    }

    @Test func aPickedFolderThatFailsStartsNoClock() async throws {
        let putio = Self.treeWithDownloads()
        let library = samsLibrary(putio)
        library.scope = LibraryScope(pickedFolders: [PutioFolderRef(id: 3, path: "Downloads")])
        await library.refresh(now: Self.t0)
        #expect(library.entries.contains { $0.id == 50 })
        library.noteProgress(fileID: 50, seconds: 700, now: Self.t0)
        // put.io can't list the picked folder for a while: the walk goes on without it.
        putio.failingFolders = [3]
        await refresh(library, days: [1, 40])
        #expect(!library.entries.contains { $0.id == 50 })
        #expect(library.missingSince[50] == nil)
        #expect(library.exportWatchState().positions[50]?.seconds == 700)
    }

    @Test func aFileThatCantBeCheckedStartsNoClock() async throws {
        let putio = Self.treeWithDownloads()
        let library = samsLibrary(putio)
        await library.refresh(now: Self.t0)
        library.noteProgress(fileID: 50, seconds: 700, now: Self.t0)
        try await putio.deleteFiles(ids: [50])
        putio.failingLookups = [50]
        await refresh(library, days: [1, 40])
        #expect(library.missingSince[50] == nil, "put.io didn't say")
        #expect(library.exportWatchState().positions[50] != nil)
    }

    @Test func aFileDeletedFromPutioOutsideTheLibraryIsPruned() async throws {
        let putio = Self.treeWithDownloads()
        let library = samsLibrary(putio)
        await library.refresh(now: Self.t0)
        library.notePlayed(LibraryEntry(file: try await putio.file(id: 50), match: nil, folderName: "Downloads"))
        library.noteProgress(fileID: 50, seconds: 700, now: Self.t0)
        library.removeFromContinueWatching(.resume(try entry(library, 50)))
        // Deleted on put.io's site.
        try await putio.deleteFiles(ids: [50])
        await refresh(library, days: [1])
        #expect(library.missingSince[50] == Self.t0.addingTimeInterval(Self.day))
        await refresh(library, days: [32])
        let state = library.exportWatchState()
        #expect(state.positions[50] == nil)
        #expect(state.hiddenCards[50] == nil)
    }

    /// The watch log keeps its last 40 plays: one of a file long gone doesn't bring its position back (to be dropped
    /// again at the next update).
    @Test func aLongGoneFileDoesntComeBackFromTheWatchLog() async throws {
        let putio = Self.treeWithDownloads()
        let library = samsLibrary(putio)
        await library.refresh(now: Self.t0)
        library.noteProgress(fileID: 50, seconds: 700, now: Self.t0)
        try await putio.deleteFiles(ids: [50])
        await refresh(library, days: [1, 32])
        #expect(library.exportWatchState().positions[50] == nil)
        let play = WatchLogEntry(fileID: 50, name: "Heat.1995.mkv", tmdbID: 949, kind: .movie, title: "Heat", seconds: 700,
                                 at: Self.t0)
        library.noteOtherDevices([play], now: Self.t0.addingTimeInterval(33 * Self.day))
        #expect(library.exportWatchState().positions[50] == nil)
        #expect(!library.entries.contains { $0.id == 50 })
    }

    @Test func aFileStillOnPutioLosesItsClock() async throws {
        let putio = Self.treeWithDownloads()
        let library = samsLibrary(putio)
        await library.refresh(now: Self.t0)
        library.notePlayed(LibraryEntry(file: try await putio.file(id: 50), match: nil, folderName: "Downloads"))
        library.noteProgress(fileID: 50, seconds: 700, now: Self.t0)
        // Said to be deleted (then restored from put.io's trash, say): put.io has it after all.
        await library.forget([50], now: Self.t0)
        #expect(library.missingSince[50] == Self.t0)
        await refresh(library, days: [1])
        #expect(library.missingSince[50] == nil)
        await refresh(library, days: [40])
        #expect(library.exportWatchState().positions[50]?.seconds == 700)
    }

    @Test func putioIsAskedAboutAFewFilesAtATime() async throws {
        let putio = LibraryIndexTests.tree()
        let library = samsLibrary(putio)
        await library.refresh(now: Self.t0)
        // Positions of 30 files put.io no longer has (from another device, from before), none of them here.
        let ids = (0..<30).map { Int64(1000 + $0) }
        library.noteProfileCopy(positions: Dictionary(uniqueKeysWithValues: ids.map {
            ($0, WatchProgress(seconds: 700, at: Self.t0, source: .otherDevice))
        }), hiddenCards: [:], now: Self.t0)
        var asked: [[Int64]] = []
        for hour in 0..<4 {
            let before = putio.fileLookups.count
            await library.refresh(now: Self.t0.addingTimeInterval(Self.day + Double(hour) * 3600))
            asked.append(Array(putio.fileLookups[before...]))
        }
        #expect(asked.map(\.count) == [LibraryIndex.goneChecksPerUpdate, LibraryIndex.goneChecksPerUpdate,
                                       30 - 2 * LibraryIndex.goneChecksPerUpdate, 0], "none twice in a day")
        #expect(Set(asked.joined()) == Set(ids))
        #expect(Set(library.missingSince.keys) == Set(ids))
    }

    @Test func anotherSourcesPartialReadStartsNoClock() async throws {
        let a = FakeSource.item("a", name: "Heat.1995.mkv"), b = FakeSource.item("b", name: "Dune.Part.Two.2024.mkv")
        let source = FakeSource(items: [a, b])
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.configure(sources: [source], putio: nil, catalog: LibraryIndexTests.catalog)
        library.adoptWatchState(ProfileWatchState(), followsShared: false)
        await library.refresh(now: Self.t0)
        library.noteProgress(fileID: b.entry.id, seconds: 700, now: Self.t0)
        // The server's read stopped at a limit: what it didn't get to may still be there.
        source.items = [a]
        source.partial = true
        await refresh(library, days: [1])
        #expect(library.missingSince[b.entry.id] == nil)
        source.partial = false
        await refresh(library, days: [2])
        #expect(library.missingSince[b.entry.id] == Self.t0.addingTimeInterval(2 * Self.day), "read in full: gone")
    }

    @Test func anotherSourcesFullReadStartsTheClockAtOnce() async throws {
        let a = FakeSource.item("a", name: "Heat.1995.mkv"), b = FakeSource.item("b", name: "Dune.Part.Two.2024.mkv")
        let source = FakeSource(items: [a, b])
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.configure(sources: [source], putio: nil, catalog: LibraryIndexTests.catalog)
        library.adoptWatchState(ProfileWatchState(), followsShared: false)
        await library.refresh(now: Self.t0)
        library.noteProgress(fileID: b.entry.id, seconds: 700, now: Self.t0)
        // Deleted on the server; every read from here on is complete.
        source.items = [a]
        await refresh(library, days: [1, 2])
        #expect(library.missingSince[b.entry.id] == Self.t0.addingTimeInterval(Self.day), "gone in the first full read")
    }

    @Test func aCaptureLeavesLongGoneFilesOutOfTheProfile() async throws {
        let app = AppProfilesTests().makeApp()
        await app.startProfiles(now: ProfilesTests.now)
        var profile = try #require(app.profiles.active)
        // Another device's position, in the profile only, for a file gone from here for 40 days.
        profile.watch.positions[500] = WatchProgress(seconds: 600, at: ProfilesTests.now, source: .otherDevice)
        profile.watch.hiddenCards[500] = 600
        profile.watch.positions[501] = WatchProgress(seconds: 600, at: ProfilesTests.now, source: .otherDevice)
        await app.library.record(file: Self.file(500), match: Self.episode)
        await app.library.forget([500], now: ProfilesTests.now)
        let soon = await app.captureProfile(into: profile, now: ProfilesTests.now.addingTimeInterval(29 * Self.day))
        #expect(soon.watch.positions[500] != nil)
        let later = await app.captureProfile(into: profile, now: ProfilesTests.now.addingTimeInterval(31 * Self.day))
        #expect(later.watch.positions[500] == nil)
        #expect(later.watch.hiddenCards[500] == nil)
        #expect(later.watch.positions[501] != nil, "no clock for it here yet")
    }

    @Test func theProfileFileStopsGrowing() async throws {
        let app = AppProfilesTests().makeApp()
        await app.startProfiles(now: ProfilesTests.now)
        var profile = try #require(app.profiles.active)
        var sizes: [Int: Int] = [:]
        // A new download every day of one of a few movies, watched, then deleted; some left half-watched.
        for day in 1...200 {
            let now = ProfilesTests.now.addingTimeInterval(Double(day) * Self.day)
            let id = Int64(1000 + day)
            let match = LibraryMatch(tmdbID: 1 + day % 5, mediaType: .movie, season: nil, episode: nil, confidence: 1)
            await app.library.record(file: Self.file(id, "Movie.\(day).mkv"), match: match)
            app.library.noteProgress(fileID: id, seconds: 0, now: now, watched: day % 3 != 0)
            if day % 3 == 0 { app.library.noteProgress(fileID: id, seconds: 1200, now: now.addingTimeInterval(60)) }
            app.library.markSent(fileID: id, at: app.library.exportWatchState().positions[id]?.at ?? now)
            app.library.removeFromContinueWatching(.resume(try entry(app.library, id)))
            await app.library.forget([id], now: now.addingTimeInterval(3600))
            profile = await app.captureProfile(into: profile, now: now.addingTimeInterval(7200))
            sizes[day] = try ProfileFile.encode(profile).count
        }
        #expect(profile.watch.positions.count <= 31)
        #expect(profile.watch.hiddenCards.count <= 31)
        let at100 = try #require(sizes[100]), at200 = try #require(sizes[200])
        #expect(at200 <= at100 + 64, "\(at100) → \(at200) bytes")
    }
}
