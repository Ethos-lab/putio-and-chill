import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

private func record(_ id: Int64, tmdb: Int? = 7, kind: MediaKind? = .movie, season: Int? = nil, episode: Int? = nil,
                    _ state: DownloadState) -> DownloadRecord {
    DownloadRecord(fileID: id, title: "T", posterPath: nil, tmdbID: tmdb, kind: kind, season: season, episode: episode,
                   state: state)
}

private func entry(_ id: Int64, match: LibraryMatch?) -> LibraryEntry {
    LibraryEntry(file: PutioFile(id: id, name: "a.mkv", fileType: "VIDEO", size: 1), match: match, folderName: nil)
}

private let movie7 = LibraryMatch(tmdbID: 7, mediaType: .movie, season: nil, episode: nil, confidence: 1)

@Suite struct DownloadStateCodingTests {
    @Test func everyStateRoundTrips() throws {
        let states: [DownloadState] = [.queued, .downloading(progress: 0.25), .done(relativePath: "Library/x.movpkg"),
                                       .failed(.noSpace), .failed(.goneFromPutio), .failed(.other), .converting,
                                       .waitingForConnection, .removed]
        for state in states {
            let decoded = try JSONDecoder().decode(DownloadState.self, from: JSONEncoder().encode(state))
            #expect(decoded == state)
        }
    }

    @Test func olderBuildsShapesStillRead() throws {
        // Saved by earlier builds (Swift's own enum coding): a failure carried its raw message.
        let failed = try JSONDecoder().decode(DownloadState.self, from: Data(#"{"failed":{"message":"The operation couldn’t be completed."}}"#.utf8))
        #expect(failed == .failed(.other))
        let done = try JSONDecoder().decode(DownloadState.self, from: Data(#"{"done":{"relativePath":"Library/a.movpkg"}}"#.utf8))
        #expect(done == .done(relativePath: "Library/a.movpkg"))
        let queued = try JSONDecoder().decode(DownloadState.self, from: Data(#"{"queued":{}}"#.utf8))
        #expect(queued == .queued)
        let downloading = try JSONDecoder().decode(DownloadState.self, from: Data(#"{"downloading":{"progress":0.5}}"#.utf8))
        #expect(downloading == .downloading(progress: 0.5))
    }

    @Test func recordWithoutNewerFieldsReads() throws {
        let json = #"{"fileID":3,"title":"Dune","tmdbID":1,"kind":"movie","state":{"failed":{"message":"x"}}}"#
        let decoded = try JSONDecoder().decode(DownloadRecord.self, from: Data(json.utf8))
        #expect(decoded.state == .failed(.other))
        #expect(decoded.partialPath == nil)
    }

    @Test func phasesAndLabels() {
        #expect(DownloadState.queued.phase == .waiting)
        #expect(DownloadState.converting.phase.label == "Converting for Mac…")
        #expect(DownloadState.removed.phase.label == "Removed from this device")
        #expect(DownloadState.failed(.noSpace).phase.label == "Not enough space on this device")
        #expect(DownloadState.waitingForConnection.phase.label == "Waiting for a connection")
        #expect(DownloadState.done(relativePath: "x").phase == .done)
    }

    @Test func convertingSaysMacOnlyOnTheMac() {
        #expect(DownloadPhase.converting.label(onMac: true) == "Converting for Mac…")
        #expect(DownloadPhase.converting.label(onMac: false) == "Converting with put.io…")
        #expect(DownloadPhase.removed.label(onMac: false) == "Removed from this device")
    }

    @Test func whatHoldsATitle() {
        let holding: [DownloadState] = [.queued, .downloading(progress: 0), .converting, .waitingForConnection, .done(relativePath: "x")]
        #expect(holding.allSatisfy { $0.holdsTitle })
        #expect(!DownloadState.failed(.other).holdsTitle)
        #expect(!DownloadState.removed.holdsTitle)
        #expect(DownloadState.converting.isActive)
        #expect(!DownloadState.done(relativePath: "x").isActive)
    }
}

@Suite struct DownloadRecordKeyTests {
    @Test func keysMatchTheLibrarysKeys() {
        #expect(record(1, tmdb: 7, kind: .movie, .queued).key == .movie(tmdb: 7))
        #expect(record(1, tmdb: 9, kind: .tv, season: 2, episode: 5, .queued).key == .episode(tmdb: 9, season: 2, episode: 5))
        #expect(record(1, tmdb: 9, kind: .tv, season: 2, episode: nil, .queued).key == .file(1))
        #expect(record(4, tmdb: nil, kind: nil, .queued).key == .file(4))
        #expect(record(4, .queued).key == DownloadKey.of(entry(9, match: movie7)))
    }
}

@MainActor
@Suite struct OneDownloadPerTitleTests {
    private func index(_ records: [DownloadRecord]) async -> DownloadsIndex {
        let downloads = DownloadsIndex(store: LocalStore(fileURL: nil))
        for record in records.reversed() { await downloads.upsert(record) }
        return downloads
    }

    @Test func anotherCopyOnTheDeviceHoldsTheTitle() async {
        let downloads = await index([record(1, .done(relativePath: "Library/a.movpkg"))])
        #expect(downloads.holder(for: entry(2, match: movie7))?.fileID == 1)
        #expect(downloads.shown(for: entry(2, match: movie7))?.fileID == 1)
        #expect(downloads.holder(for: entry(3, match: nil)) == nil)
    }

    @Test func downloadingOrWaitingCopiesHoldItToo() async {
        for state: DownloadState in [.queued, .downloading(progress: 0.3), .converting, .waitingForConnection] {
            let downloads = await index([record(1, state)])
            #expect(downloads.holder(for: entry(2, match: movie7))?.fileID == 1, "\(state)")
        }
    }

    @Test func failedOrRemovedCopiesDoNot() async {
        let downloads = await index([record(1, .failed(.other)), record(2, .removed)])
        #expect(downloads.holder(for: entry(3, match: movie7)) == nil)
        // The entry's own record still shows (to try again).
        #expect(downloads.shown(for: entry(2, match: movie7))?.state == .removed)
        #expect(downloads.shown(for: entry(3, match: movie7)) == nil)
    }

    @Test func aFinishedCopyIsPreferredOverOneOnItsWay() async {
        let downloads = await index([record(1, .downloading(progress: 0.1)), record(2, .done(relativePath: "x"))])
        #expect(downloads.holder(for: entry(3, match: movie7))?.fileID == 2)
    }

    @Test func ownRecordCountsEvenWithoutAMatch() async {
        // A record saved before the library knew the title (no tmdb id) still holds its own file.
        let downloads = await index([record(5, tmdb: nil, kind: nil, .done(relativePath: "x"))])
        #expect(downloads.holder(for: entry(5, match: movie7))?.fileID == 5)
    }

    @Test func staleCopiesOfTheTitleGoWhenItStartsAgain() async {
        let downloads = await index([record(1, .failed(.other)), record(2, .removed), record(3, .done(relativePath: "x")),
                                     record(9, tmdb: 8, .failed(.other))])
        let dropped = await downloads.dropStale(of: .movie(tmdb: 7), keeping: 2)
        #expect(dropped.map(\.fileID) == [1])
        #expect(downloads.records.map(\.fileID).sorted() == [2, 3, 9])
    }

    @Test func missingFilesBecomeRemoved() async {
        let downloads = await index([record(1, .done(relativePath: "Library/a.movpkg")), record(2, .done(relativePath: "Library/b.movpkg")),
                                     record(3, .downloading(progress: 0.2))])
        let removed = await downloads.markRemoved { $0.fileID == 2 || $0.fileID == 3 }
        #expect(removed == [2])
        #expect(downloads.record(fileID: 1)?.state == .done(relativePath: "Library/a.movpkg"))
        #expect(downloads.record(fileID: 2)?.state == .removed)
        #expect(downloads.record(fileID: 3)?.state == .downloading(progress: 0.2), "only finished downloads are checked")
        // Nothing missing: nothing changes.
        #expect(await downloads.markRemoved { _ in false }.isEmpty)
    }

    /// At launch: missing files first, then duplicates. The copy played last was deleted outside the app: the copy
    /// still on the device stays (it isn't collapsed away for a copy that's gone).
    @Test func missingCopiesAreLeftOutOfTheCollapse() async {
        let downloads = await index([record(1, .done(relativePath: "a")), record(2, .done(relativePath: "b"))])
        let result = await downloads.tidyFinished(isMissing: { $0.fileID == 1 }, bytes: [1: 0, 2: 50], lastPlayed: [1: Date()])
        #expect(result.removed == [1])
        #expect(result.dropped.isEmpty)
        #expect(downloads.record(fileID: 2)?.state == .done(relativePath: "b"))
        #expect(downloads.record(fileID: 1)?.state == .removed)
    }

    @Test func duplicateFinishedCopiesCollapseToOne() async {
        let downloads = await index([
            record(1, .done(relativePath: "a")), record(2, .done(relativePath: "b")), record(3, .done(relativePath: "c")),
            record(4, tmdb: 9, kind: .tv, season: 1, episode: 1, .done(relativePath: "d")),
            record(5, tmdb: 9, kind: .tv, season: 1, episode: 2, .done(relativePath: "e")),
            record(6, .downloading(progress: 0.5)),
        ])
        let dropped = await downloads.collapseDuplicates(bytes: [1: 10, 2: 50, 3: 20], lastPlayed: [:])
        #expect(Set(dropped.map(\.fileID)) == [1, 3], "the larger copy stays")
        #expect(downloads.records.map(\.fileID).sorted() == [2, 4, 5, 6])

        let played = await index([record(1, .done(relativePath: "a")), record(2, .done(relativePath: "b"))])
        let gone = await played.collapseDuplicates(bytes: [1: 10, 2: 50], lastPlayed: [1: Date()])
        #expect(gone.map(\.fileID) == [2], "the copy played last stays")
        #expect(await played.collapseDuplicates(bytes: [:], lastPlayed: [:]).isEmpty, "only once")
    }
}

@Suite struct DownloadRouteTests {
    private func first(remembered: PlaybackEngineKind? = nil, verdict: CodecVerdict = .unknown, mp4Ready: Bool = false,
                       preference: UnsupportedVideoPlayer = .builtIn, builtInAvailable: Bool = true) -> DownloadRoute {
        DownloadRoute.first(remembered: remembered, verdict: verdict, mp4Ready: mp4Ready, preference: preference,
                            builtInAvailable: builtInAvailable)
    }

    @Test func codecInfoDecidesWithoutTheConvertFlag() {
        // The player waits for "needs converting" too; a download goes by the codecs alone.
        #expect(first(verdict: .appleCannotPlay("mpeg4")) == .original)
        #expect(first(verdict: .appleCannotPlay("dts")) == .original)
        #expect(first(verdict: .applePlays) == .stream)
        #expect(first(verdict: .unknown) == .stream)
        // put.io already made an MP4: its stream plays.
        #expect(first(verdict: .appleCannotPlay("mpeg4"), mp4Ready: true) == .stream)
    }

    @Test func rememberedBuiltInPlayerGoesStraightToTheOriginal() {
        #expect(first(remembered: .builtIn) == .original)
        #expect(first(remembered: .apple, verdict: .unknown) == .stream)
    }

    @Test func macConvertsFirst() {
        #expect(first(verdict: .appleCannotPlay("mpeg4"), builtInAvailable: false) == .convert)
        #expect(first(remembered: .builtIn, builtInAvailable: false) == .stream)
        #expect(first(verdict: .appleCannotPlay("mpeg4"), preference: .convert) == .convert)
    }

    @Test func afterAFailedStream() {
        // iPhone / iPad: the original file for the built-in player.
        #expect(DownloadRoute.after(failed: .stream, converted: false, preference: .builtIn, builtInAvailable: true) == .original)
        // Mac: put.io's MP4, then (if that stream fails too) nothing.
        #expect(DownloadRoute.after(failed: .stream, converted: false, preference: .builtIn, builtInAvailable: false) == .convert)
        #expect(DownloadRoute.after(failed: .stream, converted: true, preference: .builtIn, builtInAvailable: false) == nil)
        // "Convert with put.io": converted first; the original file is the last thing left where there's a built-in player.
        #expect(DownloadRoute.after(failed: .stream, converted: false, preference: .convert, builtInAvailable: true) == .convert)
        #expect(DownloadRoute.after(failed: .stream, converted: true, preference: .convert, builtInAvailable: true) == .original)
    }

    @Test func afterAFailedConversionOrOriginal() {
        #expect(DownloadRoute.after(failed: .convert, converted: true, preference: .builtIn, builtInAvailable: false) == nil)
        #expect(DownloadRoute.after(failed: .convert, converted: true, preference: .convert, builtInAvailable: true) == .original)
        #expect(DownloadRoute.after(failed: .original, converted: false, preference: .builtIn, builtInAvailable: true) == nil)
    }

    @MainActor @Test func planAsksPutioForCodecsEvenWithoutTheConvertFlag() async {
        let plan = PlaybackPlan(fileID: 1, options: .init(preference: .builtIn, builtInAvailable: true),
                                memory: PlaybackEngineMemory(defaults: freshDefaults()),
                                mediaInfo: { _ in PutioMediaInfo(videoCodecs: ["mpeg4"], audioCodecs: ["mp3"], needConvert: false) },
                                needsConversion: { _ in false })
        #expect(await plan.downloadRoute() == .original)
        #expect(plan.verdict == .appleCannotPlay("mpeg4"))
    }

    @MainActor @Test func planOnTheMacConverts() async {
        let plan = PlaybackPlan(fileID: 1, options: .init(preference: .builtIn, builtInAvailable: false),
                                memory: PlaybackEngineMemory(defaults: freshDefaults()),
                                mediaInfo: { _ in PutioMediaInfo(videoCodecs: ["h264"], audioCodecs: ["dts"]) },
                                needsConversion: { _ in true })
        #expect(await plan.downloadRoute() == .convert)
    }

    @MainActor @Test func planWithoutAnswerStreams() async {
        let plan = PlaybackPlan(fileID: 1, options: .init(preference: .builtIn, builtInAvailable: true),
                                memory: PlaybackEngineMemory(defaults: freshDefaults()),
                                mediaInfo: { _ in
                                    try? await Task.sleep(for: .seconds(5))
                                    return PutioMediaInfo(videoCodecs: ["mpeg4"])
                                },
                                needsConversion: { _ in false })
        #expect(await plan.downloadRoute(infoTimeout: .milliseconds(50)) == .stream)
    }

    private func freshDefaults() -> UserDefaults {
        let name = "download-route-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }
}

@Suite struct DownloadSweepTests {
    private let home = "/var/mobile/Containers/Data/Application/ABC"

    private func orphans(_ found: [String], _ records: [DownloadRecord], running: Set<String> = [],
                         live: Set<Int64> = [], unknownLiveStreams: Bool = false) -> Set<String> {
        Set(DownloadSweep.orphans(found: found, records: records, running: running, liveFileIDs: live,
                                  unknownLiveStreams: unknownLiveStreams, home: home))
    }

    @Test func onlyWhatNoRecordOrTaskOwnsGoes() {
        let found = [
            "Library/com.apple.UserManagedAssets.X1/Dune_1.movpkg",       // finished, recorded
            "Library/com.apple.UserManagedAssets.X1/Dune_2.movpkg",       // a failed try's leftover
            "Library/com.apple.UserManagedAssets.X1/Heat_1.movpkg",       // being written (recorded as partial)
            "Library/com.apple.UserManagedAssets.X1/Heat_2.movpkg",       // running, location known this session
            "Library/Originals/10.mkv",                                    // finished original
            "Library/Originals/11.mkv",                                    // no record
            "Library/Originals/12.resume",                                 // stopped download that can carry on
            "Library/Originals/13.resume",                                 // no record
            "Library/Originals/10.resume",                                 // its record is there: kept
        ]
        let records = [
            record(1, .done(relativePath: "Library/com.apple.UserManagedAssets.X1/Dune_1.movpkg")),
            {
                var r = record(2, tmdb: 8, .downloading(progress: 0.4))
                r.partialPath = "Library/com.apple.UserManagedAssets.X1/Heat_1.movpkg"
                return r
            }(),
            record(10, tmdb: 11, .done(relativePath: "Library/Originals/10.mkv")),
            record(12, tmdb: 12, .failed(.other)),
        ]
        #expect(orphans(found, records, running: ["Library/com.apple.UserManagedAssets.X1/Heat_2.movpkg"])
            == ["Library/com.apple.UserManagedAssets.X1/Dune_2.movpkg", "Library/Originals/11.mkv", "Library/Originals/13.resume"])
    }

    /// An original that finished while the app was closed lands in Originals before its record says done: any file of
    /// an id with a record (in any state) stays.
    @Test func originalsOfAnyRecordStay() {
        let found = ["Library/Originals/20.mkv", "Library/Originals/21.avi", "Library/Originals/22.mkv"]
        let records = [record(20, .failed(.other)), record(21, tmdb: 9, .queued)]
        #expect(orphans(found, records) == ["Library/Originals/22.mkv"])
        // A running original download with no record yet (or any more) keeps its file too.
        #expect(orphans(found, records, live: [22]).isEmpty)
    }

    /// A stream download re-attached at launch whose location isn't known (started by an older build): no package can
    /// be told apart from its, so none goes.
    @Test func packagesStayWhileARunningDownloadsPlaceIsUnknown() {
        let found = ["Library/com.apple.UserManagedAssets.X1/Old_1.movpkg", "Library/Originals/30.mkv"]
        #expect(orphans(found, [], live: [5], unknownLiveStreams: true) == ["Library/Originals/30.mkv"])
        #expect(orphans(found, []) == Set(found))
    }

    @Test func recordsSavedWithAbsolutePathsStillCount() {
        let old = "/private/var/mobile/Containers/Data/Application/OLD/Library/com.apple.UserManagedAssets.X1/Dune_1.movpkg"
        #expect(orphans(["Library/com.apple.UserManagedAssets.X1/Dune_1.movpkg"], [record(1, .done(relativePath: old))]).isEmpty)
    }
}

@Suite struct StreamDownloadErrorTests {
    @Test func aFullDiskFromApplesStreamDownloadSaysSo() {
        let full = NSError(domain: "AVFoundationErrorDomain", code: -11807)
        #expect(DownloadProblemMapper.failure(for: full) == .problem(.noSpace))
        // Any other stream failure is worth another way of downloading.
        #expect(DownloadProblemMapper.failure(for: NSError(domain: "AVFoundationErrorDomain", code: -11800)) == .problem(.other))
    }
}

@Suite struct OfflineSubtitleRemovalTests {
    @Test func removingAFilesSubtitlesLeavesOthers() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "subs-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = SubtitleFileCache(directory: directory)
        cache.writePutio("one", fileID: 5, key: "eng")
        cache.writePutioList([], fileID: 5)
        cache.writePutio("two", fileID: 55, key: "eng")
        cache.write("os", for: 5)
        cache.removePutio(fileID: 5)
        #expect(cache.readPutio(fileID: 5, key: "eng") == nil)
        #expect(cache.readPutioList(fileID: 5) == nil)
        #expect(cache.readPutio(fileID: 55, key: "eng") == "two")
        #expect(cache.read(5) == "os", "OpenSubtitles files are by their own id, not the video's")
        // From disk too (a new cache has no memory of it).
        #expect(SubtitleFileCache(directory: directory).readPutio(fileID: 5, key: "eng") == nil)
        #expect(SubtitleFileCache(directory: directory).readPutio(fileID: 55, key: "eng") == "two")
    }
}
