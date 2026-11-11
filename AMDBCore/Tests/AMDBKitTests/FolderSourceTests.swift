import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// A temporary folder tree, removed when the test is done.
final class TempTree {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "folders-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    /// Writes a file at a "/"-separated path below the top (folders made as needed), `bytes` long.
    @discardableResult
    func file(_ path: String, bytes: Int = 4) throws -> URL {
        let url = root.appending(path: path, directoryHint: .notDirectory)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 7, count: bytes).write(to: url)
        return url
    }

    func folder(_ path: String) throws {
        try FileManager.default.createDirectory(at: root.appending(path: path, directoryHint: .isDirectory), withIntermediateDirectories: true)
    }
}

/// Bookmarks are the folder's path as bytes; "gone" doesn't resolve; one in `stale` resolves and is replaced by
/// `fresh`. Counts access taken and given back.
final class FakeFolderAccess: FolderAccessing, @unchecked Sendable {
    private let lock = NSLock()
    private var _started: [URL] = []
    private var _stopped: [URL] = []
    var stale: Set<Data> = []
    var grants = true
    /// Bookmarks whose resolve hangs (a server in Files that stopped answering) until `release()`.
    var blocking: Set<Data> = []
    /// Bookmarks on a server volume that isn't mounted (the Mac): resolving them without mounting fails.
    var unmounted: Set<Data> = []
    private var _resolves: [Data: Int] = [:]
    private let gate = DispatchSemaphore(value: 0)
    let documents: URL?
    let documentsName = "On This iPhone"

    init(documents: URL? = nil) { self.documents = documents }

    var started: [URL] { lock.withLock { _started } }
    /// How many times `bookmark` was resolved (each blocked one counts).
    func resolves(_ bookmark: Data) -> Int { lock.withLock { _resolves[bookmark] ?? 0 } }
    var stopped: [URL] { lock.withLock { _stopped } }

    static func bookmark(_ url: URL) -> Data { Data(url.path(percentEncoded: false).utf8) }
    static let gone = Data("gone".utf8)
    static let fresh = Data("fresh".utf8)

    func bookmark(for url: URL) throws -> Data { Self.bookmark(url) }

    /// Lets every hanging resolve go on.
    func release() { for _ in 0..<64 { gate.signal() } }

    func resolve(_ bookmark: Data, mounting: Bool) throws -> FolderLocation {
        if !mounting, unmounted.contains(bookmark) { throw CocoaError(.fileReadNoSuchFile) }
        return try resolve(bookmark)
    }

    /// The path in the bookmark (this fake's bookmarks are paths).
    func storedPath(of bookmark: Data) -> String? {
        let path = String(decoding: bookmark, as: UTF8.self)
        return path.hasPrefix("/") ? path : nil
    }

    func resolve(_ bookmark: Data) throws -> FolderLocation {
        lock.withLock { _resolves[bookmark, default: 0] += 1 }
        if blocking.contains(bookmark) { _ = gate.wait(timeout: .now() + 30) }
        guard bookmark != Self.gone else { throw CocoaError(.fileNoSuchFile) }
        let path = String(decoding: bookmark, as: UTF8.self)
        return FolderLocation(url: URL(filePath: path, directoryHint: .isDirectory), refreshed: stale.contains(bookmark) ? Self.fresh : nil)
    }

    func startAccess(_ url: URL) -> Bool {
        guard grants else { return false }
        lock.withLock { _started.append(url) }
        return true
    }

    func stopAccess(_ url: URL) { lock.withLock { _stopped.append(url) } }
}

private final class LateBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Int?
    var value: Int? { lock.withLock { stored } }
    func set(_ value: Int) { lock.withLock { stored = value } }
}

private func source(_ tree: TempTree, id: String = "F1", access: FakeFolderAccess = FakeFolderAccess(),
                    limits: FolderSource.Limits = .standard) -> FolderSource {
    let root = tree.root
    return FolderSource(id: id, name: "Movies", access: access, limits: limits) { _ in root }
}

private func folderEntry(_ relativePath: String, id: String = "F1", size: Int64? = 4) -> LibraryEntry {
    let name = (relativePath as NSString).lastPathComponent
    return LibraryEntry(file: PutioFile(id: FolderSource.itemID(sourceID: id, relativePath: relativePath), name: name, size: size),
                        match: nil, folderName: FolderRules.showFolderName(path: relativePath),
                        source: .folder(FolderRef(sourceID: id, relativePath: relativePath, size: size)))
}

@Suite struct FolderSourceTests {
    @Test func readsVideosWithPathsIdsAndFolderNames() async throws {
        let tree = try TempTree()
        try tree.file("Sintel (2010)/Sintel (2010).mkv", bytes: 10)
        try tree.file("Sintel (2010)/Sintel (2010).srt")
        try tree.file("Shows/Flash Gordon/Season 01/Flash Gordon S01E01.mp4")
        try tree.file("Big Buck Bunny.MP4")
        let items = try await source(tree).library()
        let paths = items.compactMap { item -> String? in
            guard case let .folder(ref)? = item.entry.source else { return nil }
            return ref.relativePath
        }
        #expect(Set(paths) == ["Sintel (2010)/Sintel (2010).mkv", "Shows/Flash Gordon/Season 01/Flash Gordon S01E01.mp4",
                               "Big Buck Bunny.MP4"])
        let sintel = try #require(items.first { $0.entry.file.name == "Sintel (2010).mkv" })
        #expect(sintel.entry.id == SourceID.stable("dir:F1:Sintel (2010)/Sintel (2010).mkv"))
        #expect(sintel.entry.file.size == 10)
        #expect(sintel.entry.folderName == "Sintel (2010)")
        #expect(sintel.entry.source == .folder(FolderRef(sourceID: "F1", relativePath: "Sintel (2010)/Sintel (2010).mkv", size: 10,
                                                         subtitles: ["Sintel (2010)/Sintel (2010).srt"])))
        #expect(sintel.entry.sourceKey == .folder(id: "F1"))
        #expect(sintel.entry.match == nil)
        #expect(sintel.known == nil && sintel.progress == nil)
        #expect(sintel.entry.id < 0 && !sintel.entry.isPutio)
        // A season folder names the show above it; a file at the top has no folder.
        #expect(items.first { $0.entry.file.name.hasPrefix("Flash") }?.entry.folderName == "Flash Gordon")
        #expect(items.first { $0.entry.file.name.hasPrefix("Big") }?.entry.folderName == nil)
    }

    @Test func createdAtComesFromTheFileDates() async throws {
        let tree = try TempTree()
        let url = try tree.file("Film.mkv")
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: url.path(percentEncoded: false))
        let item = try #require(try await source(tree).library().first)
        #expect(item.entry.file.createdAt == JellyfinSource.dateString(date))
    }

    @Test func leavesOutHiddenSkippedPackagesLinksSamplesAndNonVideos() async throws {
        let tree = try TempTree()
        try tree.file("Keep/Film.mkv")
        try tree.file(".hidden.mp4")
        try tree.file("Keep/._Film.mkv")
        try tree.file(".Trash-1000/old.mp4")
        try tree.file(".git/x.mp4")
        try tree.file("@eaDir/thumb.mp4")
        try tree.file("#recycle/gone.mp4")
        try tree.file("Keep/Sample/sample-film.mkv")
        try tree.file("Keep/Subs/x.mp4")
        try tree.file("Keep/film-sample.mkv")
        try tree.file("Keep/poster.jpg")
        try tree.file("Keep/Film.mp4.part")
        try tree.file("Thing.bundle/Contents/inside.mp4")
        try FileManager.default.createSymbolicLink(at: tree.root.appending(path: "Link.mkv"),
                                                   withDestinationURL: tree.root.appending(path: "Keep/Film.mkv"))
        try FileManager.default.createSymbolicLink(at: tree.root.appending(path: "Loop"), withDestinationURL: tree.root)
        let items = try await source(tree).library()
        #expect(items.map(\.entry.file.name) == ["Film.mkv"])
    }

    @Test func idsAreNFCButTheFileKeepsItsOwnSpelling() async throws {
        let tree = try TempTree()
        let decomposed = "Ame\u{301}lie (2001)/Ame\u{301}lie.mkv"
        try tree.file(decomposed)
        try tree.file("Crouching Tiger 臥虎藏龍/臥虎藏龍 (2000).mp4")
        let items = try await source(tree).library()
        #expect(items.count == 2)
        let amelie = try #require(items.first { $0.entry.file.name.hasSuffix("lie.mkv") })
        let composed = "Am\u{E9}lie (2001)/Am\u{E9}lie.mkv"
        #expect(amelie.entry.id == SourceID.stable("dir:F1:\(composed)"))
        #expect(FolderSource.itemID(sourceID: "F1", relativePath: decomposed) == amelie.entry.id)
        // The ref keeps the name as it's spelled on disk (decomposed), which is what opens the file; Swift's == calls
        // both spellings equal, so the bytes are compared.
        guard case let .folder(ref)? = amelie.entry.source else { Issue.record("not a folder entry"); return }
        #expect(Array(ref.relativePath.utf8) == Array(decomposed.utf8))
        #expect(Array(amelie.entry.file.name.utf8) == Array("Am\u{E9}lie.mkv".utf8))
        #expect(Array((amelie.entry.folderName ?? "").utf8) == Array("Am\u{E9}lie (2001)".utf8))
        let tiger = try #require(items.first { $0.entry.file.name.hasPrefix("臥") })
        #expect(tiger.entry.id == SourceID.stable("dir:F1:Crouching Tiger 臥虎藏龍/臥虎藏龍 (2000).mp4"))
        // It plays from the file itself.
        let playback = try await source(tree).playback(for: amelie.entry, prefer: .original)
        #expect(FileManager.default.fileExists(atPath: playback.url.path(percentEncoded: false)))
    }

    @Test func depthLimit() async throws {
        let tree = try TempTree()
        try tree.file("top.mp4")
        try tree.file("a/one.mp4")
        try tree.file("a/b/two.mp4")
        try tree.file("1/2/3/4/5/6/six.mp4")
        try tree.file("1/2/3/4/5/6/7/seven.mp4")
        let one = try await source(tree, limits: .init(maxDepth: 1)).library()
        #expect(Set(one.map(\.entry.file.name)) == ["top.mp4", "one.mp4"])
        let zero = try await source(tree, limits: .init(maxDepth: 0)).library()
        #expect(zero.map(\.entry.file.name) == ["top.mp4"])
        // The standard limit reads six folders down, not seven.
        let standard = try await source(tree).library()
        #expect(Set(standard.map(\.entry.file.name)) == ["top.mp4", "one.mp4", "two.mp4", "six.mp4"])
        #expect(FolderSource.Limits.standard.maxDepth == 6 && FolderSource.Limits.standard.maxFiles == 20_000)
    }

    @Test func fileLimit() async throws {
        let tree = try TempTree()
        for index in 0..<5 { try tree.file("f/\(index).mkv") }
        try tree.file("f/notes.txt")
        #expect(try await source(tree, limits: .init(maxFiles: 3)).library().count == 3)
        #expect(try await source(tree, limits: .init(maxFiles: 0)).library().isEmpty)
        #expect(try await source(tree).library().count == 5)
    }

    @Test func aMissingFolderFails() async throws {
        let tree = try TempTree()
        let gone = tree.root.appending(path: "nope", directoryHint: .isDirectory)
        let source = FolderSource(id: "F1", name: "Gone", access: FakeFolderAccess()) { _ in gone }
        await #expect(throws: FolderAccessError.unreadable) { try await source.library() }
        #expect(FolderAccessError.unreadable.localizedDescription == "Reconnect the server in Files, then refresh.")
        #expect(!FolderSource.containsVideo(in: gone))
    }

    @Test func readingHoldsTheFoldersAccess() async throws {
        let tree = try TempTree()
        try tree.file("Film.mkv")
        let access = FakeFolderAccess()
        _ = try await source(tree, access: access).library()
        #expect(access.started == [tree.root])
        #expect(access.stopped == [tree.root])
        // Not granted (the Documents folder needs none): read all the same, nothing to give back.
        let open = FakeFolderAccess()
        open.grants = false
        #expect(try await source(tree, access: open).library().count == 1)
        #expect(open.stopped.isEmpty)
    }

    @Test func playbackIsTheFileItself() async throws {
        let tree = try TempTree()
        try tree.file("Shows/Flash Gordon/Season 01/E 01.mp4", bytes: 12)
        let entry = folderEntry("Shows/Flash Gordon/Season 01/E 01.mp4", size: 12)
        let source = source(tree)
        for preference in [PlaybackPreference.original, .hls] {
            let playback = try await source.playback(for: entry, prefer: preference)
            #expect(playback.kind == .original)
            #expect(playback.url.isFileURL)
            #expect(playback.url == tree.root.appending(path: "Shows/Flash Gordon/Season 01/E 01.mp4"))
            #expect(playback.fileSize == 12)
            #expect(playback.builtInHeaders.isEmpty)
            #expect(playback.refresh == nil)
        }
        // Another folder's entry isn't this one's.
        await #expect(throws: AppError.self) { try await source.playback(for: folderEntry("x.mp4", id: "F2"), prefer: .original) }
        await #expect(throws: AppError.self) { try await source.position(for: folderEntry("x.mp4", id: "F2")) }
        #expect(try await source.position(for: entry) == SourceProgress(seconds: 0, played: false))
        await source.report(.played, for: entry)
        #expect(try await source.subtitles(for: entry).isEmpty)
        #expect(!source.canTranscode)
    }

    @Test func subtitleFilesNextToAVideoComeWithIt() async throws {
        let tree = try TempTree()
        try tree.file("Sintel (2010)/Sintel (2010).mkv")
        try tree.file("Sintel (2010)/Sintel (2010).en.srt")
        try tree.file("Sintel (2010)/sintel (2010).Persian.forced.vtt")
        try tree.file("Sintel (2010)/Sintel (2010).srt")
        try tree.file("Sintel (2010)/Sintel (2010) Extras.srt")
        try tree.file("Sintel (2010)/Other.en.srt")
        try tree.file("Sintel (2010)/.Sintel (2010).en.srt")
        try tree.file("Sintel (2010)/Subs/Sintel (2010).fr.srt")
        try tree.file("Elsewhere/Sintel (2010).de.srt")
        try tree.file("Dune.mp4")
        let access = FakeFolderAccess()
        let source = source(tree, access: access)
        let items = try await source.library()
        let sintel = try #require(items.first { $0.entry.file.name == "Sintel (2010).mkv" })
        guard case let .folder(ref)? = sintel.entry.source else { Issue.record("not a folder entry"); return }
        #expect(Set(ref.subtitles) == ["Sintel (2010)/Sintel (2010).en.srt", "Sintel (2010)/sintel (2010).Persian.forced.vtt",
                                       "Sintel (2010)/Sintel (2010).srt"])
        let dune = try #require(items.first { $0.entry.file.name == "Dune.mp4" })
        #expect(try await source.subtitles(for: dune.entry).isEmpty)
        let tracks = try await source.subtitles(for: sintel.entry).sorted { $0.id < $1.id }
        #expect(tracks.map(\.language) == ["en", nil, "fa"])
        #expect(tracks.map(\.isForced) == [false, false, true])
        #expect(tracks.map(\.title) == ["Sintel (2010).en.srt", "Sintel (2010).srt", "sintel (2010).Persian.forced.vtt"])
        #expect(tracks.allSatisfy { $0.url.isFileURL && FileManager.default.fileExists(atPath: $0.url.path(percentEncoded: false)) })
        // Read from disk with the folder's access held.
        let started = access.started.count
        let data = try #require(try await source.subtitleData(tracks[0]))
        #expect(data == Data(repeating: 7, count: 4))
        #expect(access.started.count == started + 1)
        #expect(access.stopped.count == access.started.count)
        // Saved with the entry (and an entry without any saves as before).
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let withSubs = FolderRef(sourceID: "F1", relativePath: "a/b.mkv", size: 1, subtitles: ["a/b.en.srt"])
        let json = #"{"folder":{"_0":{"relativePath":"a/b.mkv","size":1,"sourceID":"F1","subtitles":["a/b.en.srt"]}}}"#
        #expect(String(decoding: try encoder.encode(EntrySource.folder(withSubs)), as: UTF8.self) == json)
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(json.utf8)) == .folder(withSubs))
    }

    @Test func openSubtitlesHashReadsTheFileOnDisk() async throws {
        let tree = try TempTree()
        let url = try tree.file("Big.mkv", bytes: 200_000)
        let access = FakeFolderAccess()
        let source = source(tree, access: access)
        let entry = folderEntry("Big.mkv", size: 200_000)
        let transport = RangeTransport()
        let hash = await PutioSubtitleSource.hasher(of: source, entry: entry, transport: transport)?()
        #expect(hash != nil)
        #expect(hash == (try OpenSubtitlesHash.compute(fileAt: url)))
        #expect(transport.urls.isEmpty)
        #expect(access.stopped.count == access.started.count)
    }

    @Test func playersHoldAccessWhilePlaying() async throws {
        let tree = try TempTree()
        let access = FakeFolderAccess()
        let source = source(tree, access: access)
        let hold = try #require(await source.beginAccess())
        #expect(access.started == [tree.root])
        #expect(access.stopped.isEmpty)
        hold.end()
        hold.end()
        #expect(access.stopped == [tree.root])
        // Released without end(): given back too.
        do { _ = await source.beginAccess() }
        #expect(access.stopped.count == 2)
        // Nothing granted: nothing to hold.
        access.grants = false
        #expect(await source.beginAccess() == nil)
        // Other sources need none.
        #expect(await PutioSource(putio: FakePutio()).beginAccess() == nil)
    }

    @Test func aFolderThatHangsIsGivenUpOnWithinItsTimeLimit() async throws {
        let tree = try TempTree()
        try tree.file("Film.mkv")
        let access = FakeFolderAccess()
        let bookmark = FakeFolderAccess.bookmark(tree.root)
        access.blocking = [bookmark]
        defer { access.release() }
        let limits = FolderSource.Limits(reachTimeout: .milliseconds(200))
        let source = FolderSource(id: "F1", name: "NAS", access: access, limits: limits) { _ in
            try access.resolve(bookmark).url
        }
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: FolderAccessError.unreadable) { try await source.library() }
        await #expect(throws: FolderAccessError.unreadable) { try await source.playback(for: folderEntry("Film.mkv"), prefer: .original) }
        #expect(await source.beginAccess() == nil)
        #expect(clock.now - start < .seconds(5))
        // The hung resolve ends later: the access it then takes is given back at once.
        access.release()
        for _ in 0..<100 where access.stopped.count < access.started.count { try await Task.sleep(for: .milliseconds(20)) }
        #expect(access.stopped.count == access.started.count)
    }

    @Test func aWalkThatHitsALimitKeepsWhatItFound() throws {
        let tree = try TempTree()
        for index in 0..<150 { try tree.file("f/\(index).mkv") }
        let visited = try FolderSource.walk(root: tree.root, sourceID: "F1", limits: .init(maxVisited: 10))
        #expect(visited.stoppedAt == .visited)
        #expect(!visited.items.isEmpty && visited.items.count < 10)
        let timed = try FolderSource.walk(root: tree.root, sourceID: "F1", limits: .init(scanBudget: .zero))
        // The budget is checked before the first file too (a partial walk: `theWalkChecksItsBudgetAtEveryFile`).
        #expect(timed.stoppedAt == .time)
        #expect(timed.items.isEmpty)
        let files = try FolderSource.walk(root: tree.root, sourceID: "F1", limits: .init(maxFiles: 5))
        #expect(files.stoppedAt == .files)
        #expect(files.items.count == 5)
        let whole = try FolderSource.walk(root: tree.root, sourceID: "F1")
        #expect(whole.stoppedAt == nil)
        #expect(whole.items.count == 150)
        #expect(FolderSource.Limits.standard.maxVisited == FolderRules.maxVisited)
        #expect(whole.complete)
        #expect(!visited.complete && !timed.complete && !files.complete, "stopped at a limit: not all of it")
    }

    /// A read in full or not (`libraryRead`): a folder below the top that can't be read is passed over, and what's
    /// in it may still be there.
    @Test func aReadThatPassesOverAFolderIsntInFull() async throws {
        let tree = try TempTree()
        try tree.file("Film.mkv")
        try tree.file("Locked/Other.mkv")
        #expect(try await source(tree).libraryRead().complete)
        let locked = tree.root.appending(path: "Locked", directoryHint: .isDirectory)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }
        let read = try await source(tree).libraryRead()
        #expect(read.items.map(\.entry.file.name) == ["Film.mkv"])
        #expect(!read.complete)
        #expect(try await !source(tree, limits: .init(maxFiles: 1)).libraryRead().complete)
    }

    /// A folder that stopped answering holds one blocked read at most: later refreshes, plays and subtitle reads fail
    /// at once instead of starting another, and once the blocked one ends the folder is read again.
    @Test func aStuckFolderHoldsOneBlockedReadAtMost() async throws {
        let tree = try TempTree()
        try tree.file("Film.mkv")
        try tree.file("Film.en.srt")
        let access = FakeFolderAccess()
        let bookmark = FakeFolderAccess.bookmark(tree.root)
        access.blocking = [bookmark]
        defer { access.release() }
        let jobs = FolderIOJobs()
        let source = FolderSource(id: "F1", name: "NAS", access: access, limits: .init(reachTimeout: .milliseconds(150)),
                                  jobs: jobs) { _ in try access.resolve(bookmark).url }
        let clock = ContinuousClock()
        await #expect(throws: FolderAccessError.unreadable) { try await source.library() }
        let start = clock.now
        for _ in 0..<5 {
            await #expect(throws: FolderAccessError.unreadable) { try await source.library() }
        }
        // Several at once, and the other uses of the folder.
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<5 { group.addTask { _ = try? await source.library() } }
        }
        await #expect(throws: FolderAccessError.unreadable) { try await source.playback(for: folderEntry("Film.mkv"), prefer: .original) }
        #expect(await source.beginAccess() == nil)
        let subtitle = SourceSubtitle(id: "Film.en.srt", language: "en", title: "Film.en.srt", url: tree.root.appending(path: "Film.en.srt"))
        await #expect(throws: FolderAccessError.unreadable) { _ = try await source.subtitleData(subtitle) }
        #expect(clock.now - start < .milliseconds(500), "they fail at once")
        #expect(access.resolves(bookmark) == 1)
        #expect(jobs.count("F1") == 1)
        // The server answers again: the blocked read ends, and the next one reads the folder.
        access.blocking = []
        access.release()
        for _ in 0..<100 where jobs.count("F1") > 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(jobs.count("F1") == 0)
        #expect(try await source.library().count == 1)
        #expect(access.resolves(bookmark) == 2)
    }

    /// Several reads at once while the folder is still being found: the later ones wait for the first instead of
    /// each starting a blocked resolve.
    @Test func readsAtOnceWaitForTheOneFindingTheFolder() async throws {
        let tree = try TempTree()
        try tree.file("Film.mkv")
        let access = FakeFolderAccess()
        let bookmark = FakeFolderAccess.bookmark(tree.root)
        access.blocking = [bookmark]
        defer { access.release() }
        let jobs = FolderIOJobs()
        let source = FolderSource(id: "F1", name: "NAS", access: access, limits: .init(reachTimeout: .milliseconds(200)),
                                  jobs: jobs) { _ in try access.resolve(bookmark).url }
        let failures = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<6 { group.addTask { (try? await source.library()) == nil } }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(failures == 6)
        #expect(access.resolves(bookmark) == 1)
        // A healthy folder's reads at once all go through.
        let root = tree.root
        let healthy = FolderSource(id: "F2", name: "Movies", access: access, jobs: jobs) { _ in root }
        let counts = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<4 { group.addTask { (try? await healthy.library().count) ?? -1 } }
            return await group.reduce(into: [Int]()) { $0.append($1) }
        }
        #expect(counts == [1, 1, 1, 1])
    }

    /// The walk checks its time budget at every file: a slow server can't carry it far past the budget.
    @Test func theWalkChecksItsBudgetAtEveryFile() throws {
        let tree = try TempTree()
        for index in 0..<20 { try tree.file("\(index).mkv") }
        let clock = ContinuousClock()
        let start = clock.now
        let scan = try FolderSource.walk(root: tree.root, sourceID: "F1", limits: .init(scanBudget: .milliseconds(100)),
                                         beforeEachFile: { _ in Thread.sleep(forTimeInterval: 0.03) })
        #expect(clock.now - start < .milliseconds(400))
        #expect(scan.stoppedAt == .time)
        #expect(!scan.items.isEmpty && scan.items.count < 20)
    }

    /// When the overall limit passes while the walk is stuck in one file, what it found by then is kept.
    @Test func aWalkStuckPastTheLimitKeepsWhatItFound() async throws {
        let tree = try TempTree()
        for index in 0..<10 { try tree.file("\(index).mkv") }
        let limits = FolderSource.Limits(reachTimeout: .seconds(1), scanBudget: .milliseconds(200), grace: .milliseconds(100))
        let root = tree.root
        // The fifth file takes 3 s (a server that stops answering in the middle of a walk).
        let source = FolderSource(id: "F1", name: "NAS", access: FakeFolderAccess(), limits: limits, jobs: FolderIOJobs(),
                                  beforeEachFile: { if $0 == 4 { Thread.sleep(forTimeInterval: 3) } }) { _ in root }
        let clock = ContinuousClock()
        let start = clock.now
        let items = try await source.library()
        #expect(clock.now - start < .milliseconds(2500))
        #expect(items.count == 4)
        // That walk is still stuck: the next read doesn't start another.
        await #expect(throws: FolderAccessError.unreadable) { try await source.library() }
    }

    @Test func aSubtitleFileOverFiveMegabytesIsntRead() async throws {
        let tree = try TempTree()
        try tree.file("Film.mkv")
        let big = try tree.file("Film.en.srt")
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(FolderRules.maxSubtitleBytes + 1))
        try handle.close()
        let source = source(tree)
        let subtitle = SourceSubtitle(id: "Film.en.srt", language: "en", title: "Film.en.srt", url: big)
        await #expect(throws: AppError.self) { _ = try await source.subtitleData(subtitle) }
    }

    @Test func folderIOGivesUpAtTheLimitAndHandsALateResultBack() async throws {
        let gate = DispatchSemaphore(value: 0)
        let late = LateBox()
        await #expect(throws: FolderAccessError.unreadable) {
            _ = try await FolderIO.run(reach: .milliseconds(100), abandoned: { late.set($0) }) { _ in
                _ = gate.wait(timeout: .now() + 10)
                return 7
            }
        }
        gate.signal()
        for _ in 0..<100 where late.value == nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(late.value == 7)
        // Past the first milestone only the total limit applies; a quick result comes back as it is.
        let value = try await FolderIO.run(reach: .milliseconds(50), total: .seconds(5)) { run in
            run.reached()
            Thread.sleep(forTimeInterval: 0.2)
            return 3
        }
        #expect(value == 3)
        await #expect(throws: FolderAccessError.unreadable) {
            _ = try await FolderIO.run(reach: .seconds(5), total: .milliseconds(100)) { run in
                run.reached()
                Thread.sleep(forTimeInterval: 1)
                return 1
            }
        }
        // Cancelled: it stops waiting at once.
        let task = Task { try await FolderIO.run(reach: .seconds(10)) { run in
            while !run.isAbandoned { Thread.sleep(forTimeInterval: 0.01) }
            return 0
        } }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { _ = try await task.value }
    }

    @Test func containsVideo() throws {
        let tree = try TempTree()
        #expect(!FolderSource.containsVideo(in: tree.root))
        try tree.file("Inbox/notes.srt")
        try tree.file(".hidden.mp4")
        #expect(!FolderSource.containsVideo(in: tree.root))
        try tree.file("Inbox/Film.m4v")
        #expect(FolderSource.containsVideo(in: tree.root))
    }

    @Test func mediaInfoComesFromTheFileExtension() {
        #expect(EntrySource.folder(FolderRef(sourceID: "F1", relativePath: "a/Film.MKV", size: nil)).mediaInfo
            == SourceMediaInfo(container: "mkv", videoCodec: nil, audioCodec: nil))
        #expect(EntrySource.folder(FolderRef(sourceID: "F1", relativePath: "noext", size: nil)).mediaInfo
            == SourceMediaInfo(container: nil, videoCodec: nil, audioCodec: nil))
    }

    /// How a folder entry is saved (the library cache, other devices' copies): pinned.
    @Test func entrySourceEncoding() throws {
        let ref = FolderRef(sourceID: "F1", relativePath: "Sintel (2010)/Sintel (2010).mkv", size: 14_625_077)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = #"{"folder":{"_0":{"relativePath":"Sintel (2010)/Sintel (2010).mkv","size":14625077,"sourceID":"F1"}}}"#
        #expect(String(decoding: try encoder.encode(EntrySource.folder(ref)), as: UTF8.self) == json)
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(json.utf8)) == .folder(ref))
        let minimal = #"{"folder":{"_0":{"relativePath":"a.mp4","sourceID":"documents"}}}"#
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(minimal.utf8))
            == .folder(FolderRef(sourceID: "documents", relativePath: "a.mp4", size: nil)))
        // The other sources' saved forms still decode as before.
        let dav = #"{"webdav":{"_0":{"path":"/a.mp4","sourceID":"D1"}}}"#
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(dav.utf8)) == .webdav(WebDAVRef(sourceID: "D1", path: "/a.mp4", size: nil)))
        let jf = #"{"jellyfin":{"_0":{"itemID":"abc","serverID":"srv"}}}"#
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(jf.utf8)) == .jellyfin(JellyfinRef(serverID: "srv", itemID: "abc")))
        let px = #"{"plex":{"_0":{"ratingKey":"101","serverID":"srv"}}}"#
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(px.utf8)) == .plex(PlexRef(serverID: "srv", ratingKey: "101")))
        // The id is pinned too.
        #expect(SourceID.stable("dir:F1:Sintel (2010)/Sintel (2010).mkv") == FolderSource.itemID(sourceID: "F1", relativePath: ref.relativePath))
        let entry = folderEntry(ref.relativePath)
        let decoded = try JSONDecoder().decode(LibraryEntry.self, from: JSONEncoder().encode(entry))
        #expect(decoded == entry)
        #expect(decoded.sourceKey == .folder(id: "F1"))
        #expect(String(decoding: try encoder.encode(SourceKey.folder(id: "F1")), as: UTF8.self) == #"{"folder":{"id":"F1"}}"#)
        #expect(FolderSource.documentsID == "documents")
    }
}
