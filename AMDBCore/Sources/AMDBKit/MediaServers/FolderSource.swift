import AMDBCore
import Foundation
import os

/// A folder the user picked in the Files app (a folder on the device, iCloud Drive, a connected server…): its name
/// and the bookmark that finds it again (kept in state.json; the folder itself is never written to).
public struct FolderRecord: Codable, Hashable, Sendable, Identifiable {
    /// Made when it's added (a UUID); its items' ids are made from it.
    public let id: String
    public var name: String
    /// From `FolderAccessing.bookmark(for:)`; replaced when the system says it's stale.
    public var bookmark: Data

    public init(id: String = UUID().uuidString, name: String, bookmark: Data) {
        self.id = id; self.name = name; self.bookmark = bookmark
    }
}

/// Where a bookmark points now.
public struct FolderLocation: Sendable, Hashable {
    public let url: URL
    /// A new bookmark when the old one was stale (the folder moved or was renamed): saved in its place.
    public let refreshed: Data?

    public init(url: URL, refreshed: Data? = nil) { self.url = url; self.refreshed = refreshed }
}

/// What the app does with the system for folders (bookmarks and security-scoped access, which differ between iOS and
/// the Mac): the app's `FolderAccess` on iPhone, iPad and Mac; none on Apple TV (no Files app there). Kept out of
/// AMDBKit so it stays UIKit-free and testable with a temp directory.
public protocol FolderAccessing: Sendable {
    /// A bookmark for a folder the user picked (its URL from the document picker).
    func bookmark(for url: URL) throws -> Data
    /// Where a bookmark points now; throws when it can't be found (a server that's gone from Files, a deleted folder).
    func resolve(_ bookmark: Data) throws -> FolderLocation
    /// The same; `mounting` false: a server volume that isn't mounted isn't mounted for this (the Mac, during a
    /// refresh), so the resolve fails instead.
    func resolve(_ bookmark: Data, mounting: Bool) throws -> FolderLocation
    /// Starts security-scoped access to a resolved folder; false when none was granted (or none is needed, as for the
    /// app's own Documents folder). Each `true` is balanced by one `stopAccess`.
    func startAccess(_ url: URL) -> Bool
    func stopAccess(_ url: URL)
    /// The app's own Documents folder (shown as "On This iPhone" once it has a video); nil: none (the Mac, where it's
    /// inside the app's sandbox container).
    var documents: URL? { get }
    /// What the Documents folder is called: "On This iPhone", "On This iPad".
    var documentsName: String { get }
    /// The path a bookmark was made for, read from the bookmark itself (nothing is resolved or mounted); nil when it
    /// has none.
    func storedPath(of bookmark: Data) -> String?
}

extension FolderAccessing {
    public func resolve(_ bookmark: Data, mounting: Bool) throws -> FolderLocation { try resolve(bookmark) }

    public func storedPath(of bookmark: Data) -> String? {
        URL.resourceValues(forKeys: [.pathKey], fromBookmarkData: bookmark)?.path
    }
}

/// Why a folder can't be read.
public enum FolderAccessError: Error, LocalizedError, Equatable {
    /// The bookmark doesn't resolve any more.
    case unresolvable
    /// It resolves, but the folder can't be opened (a server in Files that's off or signed out).
    case unreadable

    public var errorDescription: String? {
        switch self {
        case .unresolvable, .unreadable: Self.reconnect
        }
    }

    /// What to do about a folder that can't be read: servers are connected in Files on iPhone and iPad, in Finder on
    /// the Mac.
    public static let reconnect = reconnectText(onMac: isMacApp)

    public static func reconnectText(onMac: Bool) -> String {
        onMac ? "Reconnect the server in Finder, then refresh." : "Reconnect the server in Files, then refresh."
    }

    private static var isMacApp: Bool {
        #if targetEnvironment(macCatalyst)
        true
        #else
        false
        #endif
    }
}

/// One folder as a library source: a folder picked in the Files app, or the app's own Documents folder ("On This
/// iPhone"). Files carry no metadata: they're matched by file and folder name. Nothing keeps watch state for them
/// (positions are this device's and the iCloud watch log's) and there's no transcode.
///
/// Security scope: `library()` holds the folder's access while it reads. A video plays straight from its file URL,
/// which the app can only open while the access is held: the player takes `beginAccess()` before it opens the URL
/// and keeps the returned `SourceAccess` until it closes.
///
/// A folder on a server in Files can stop answering (the server is off, asleep or out of reach): every resolve and
/// read runs on `FolderIO`'s queue with a time limit (`Limits.reachTimeout` for the bookmark and the top listing,
/// `Limits.scanBudget` for the rest of the walk), so a refresh, an add or a play gives up instead of waiting.
public struct FolderSource: MediaSource {
    public struct Limits: Sendable {
        /// Folders below the top that are read (the top is 0).
        public var maxDepth: Int
        /// Videos kept; the walk stops there.
        public var maxFiles: Int
        /// Files and folders gone through; the walk stops there.
        public var maxVisited: Int
        /// How long finding the folder (its bookmark) and listing its top may take: past it the folder is unreadable.
        public var reachTimeout: Duration
        /// How long the rest of the walk may take: past it, what was found is kept (a partial read).
        public var scanBudget: Duration
        /// How long past `scanBudget` the walk may be stuck in one file (a slow server) before the read stops waiting
        /// for it and keeps what was found.
        public var grace: Duration

        public init(maxDepth: Int = FolderRules.maxDepth, maxFiles: Int = FolderRules.maxFiles,
                    maxVisited: Int = FolderRules.maxVisited, reachTimeout: Duration = .seconds(10),
                    scanBudget: Duration = .seconds(60), grace: Duration = .seconds(5)) {
            self.maxDepth = maxDepth; self.maxFiles = maxFiles; self.maxVisited = maxVisited
            self.reachTimeout = reachTimeout; self.scanBudget = scanBudget; self.grace = grace
        }

        public static let standard = Limits()
    }

    /// The app's Documents folder's source id.
    public static let documentsID = "documents"

    public let id: String
    public let name: String
    /// Finds the folder (resolving its bookmark; `refreshing`: for a library read, which doesn't mount a server
    /// volume on the Mac); throws `FolderAccessError` when it can't. It may block: only called on `FolderIO`'s queue.
    let locate: @Sendable (_ refreshing: Bool) throws -> URL
    let access: any FolderAccessing
    let limits: Limits
    /// This folder's runs on `FolderIO`'s queue (shared with the registry's other uses of it): one that's stuck isn't
    /// joined by another (see `FolderIOSingle`).
    let single: FolderIOSingle
    /// Called by the walk before it reads each file or folder (with how many it read before): tests make a slow server
    /// with it.
    let beforeEachFile: @Sendable (Int) -> Void

    static let log = Logger(subsystem: "app.amdb", category: "sources")

    public init(id: String, name: String, access: any FolderAccessing, limits: Limits = .standard,
                locate: @escaping @Sendable (_ refreshing: Bool) throws -> URL) {
        self.init(id: id, name: name, access: access, limits: limits, jobs: FolderIOJobs(), locate: locate)
    }

    init(id: String, name: String, access: any FolderAccessing, limits: Limits = .standard, jobs: FolderIOJobs,
         beforeEachFile: @escaping @Sendable (Int) -> Void = { _ in }, locate: @escaping @Sendable (_ refreshing: Bool) throws -> URL) {
        self.id = id; self.name = name; self.access = access; self.limits = limits; self.locate = locate
        single = FolderIOSingle(jobs: jobs, key: id)
        self.beforeEachFile = beforeEachFile
    }

    public var key: SourceKey { .folder(id: id) }
    public var displayName: String { name }

    /// The library id of a file in a folder (the relative path NFC-normalized, so the same name typed or copied
    /// differently gives the same id; the entry's `FolderRef` keeps the path as it's spelled on disk).
    public static func itemID(sourceID: String, relativePath: String) -> Int64 {
        SourceID.stable("dir:\(sourceID):\(relativePath.precomposedStringWithCanonicalMapping)")
    }

    // MARK: Library

    /// Every video in the folder (see `scan`), read while its access is held, on `FolderIO`'s queue: the bookmark and
    /// the top listing within `limits.reachTimeout`, the whole walk within `limits.scanBudget` more (a walk that hits a
    /// limit keeps what it found, and says so in the log). A walk stuck in one file past that (and `limits.grace`)
    /// isn't waited for: what it had found by then is kept. While an earlier read of this folder is stuck, this fails
    /// at once (`FolderAccessError.unreadable`) instead of starting another.
    public func library() async throws -> [SourceItem] { try await libraryRead().items }

    /// `library`, in full unless the walk stopped at a limit or passed over something it couldn't read.
    public func libraryRead() async throws -> SourceLibrary {
        let (id, limits, locate, access, beforeEachFile) = (id, limits, locate, access, beforeEachFile)
        let progress = FolderScanProgress()
        let scanned: FolderScan
        do {
            scanned = try await FolderIO.run(reach: limits.reachTimeout, total: limits.reachTimeout + limits.scanBudget + limits.grace,
                                             single: single) { run in
                let root = try locate(true)
                let started = access.startAccess(root)
                defer { if started { access.stopAccess(root) } }
                return try Self.walk(root: root, sourceID: id, limits: limits, progress: progress, onReached: run.reached,
                                     isAbandoned: { run.isAbandoned }, beforeEachFile: beforeEachFile)
            }
        } catch FolderAccessError.unreadable where progress.hasReached {
            // The overall limit passed while the walk was stuck in one file: what it found so far is kept.
            let partial = progress.scan(sourceID: id, stoppedAt: .time)
            Self.log.notice("Folder \(id, privacy: .public): read stopped waiting at its time limit; \(partial.items.count) videos kept")
            return SourceLibrary(items: partial.items, complete: false)
        } catch let error as FolderAccessError {
            throw error
        } catch let error as AppError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw FolderAccessError.unreadable
        }
        if let limit = scanned.stoppedAt {
            Self.log.notice("Folder \(id, privacy: .public): read stopped at its \(limit.rawValue, privacy: .public) limit; \(scanned.items.count) videos kept")
        }
        return SourceLibrary(items: scanned.items, complete: scanned.complete)
    }

    /// Every video below `root` (see `walk`), without time limits.
    public static func scan(root: URL, sourceID: String, limits: Limits = .standard,
                            fileManager: FileManager = .default) throws -> [SourceItem] {
        try walk(root: root, sourceID: sourceID, limits: limits, fileManager: fileManager).items
    }

    /// Every video below `root`: down to `maxDepth` folders deep, up to `maxFiles` videos, leaving out hidden files and
    /// folders, packages and what's inside them, symbolic links, a Synology's `@eaDir` and `#recycle`, put.io's
    /// skipped folders (Sample, Subs…) and samples. A folder below the top that can't be read is passed over; the top
    /// must be readable (`FolderAccessError.unreadable`). Each video carries the subtitle files next to it
    /// (`SidecarSubtitles`) seen during the same walk (once a limit is reached the walk stops, so the last folder's
    /// later files aren't seen). It stops early, keeping what it found (`FolderScan.stoppedAt`), after `maxFiles`
    /// videos, `maxVisited` files and folders, or `scanBudget` from when the top was listed; `onReached` is called once
    /// the top is listed; `isAbandoned` (nobody waits for the result any more) stops it with `CancellationError`.
    ///
    /// What it finds goes into `progress` as it goes, so a caller that stops waiting (`FolderIO`'s overall limit) can
    /// keep it; the time budget and `isAbandoned` are checked before every file and folder.
    static func walk(root: URL, sourceID: String, limits: Limits = .standard, fileManager: FileManager = .default,
                     progress: FolderScanProgress = FolderScanProgress(),
                     onReached: () -> Void = {}, isAbandoned: () -> Bool = { false },
                     beforeEachFile: (Int) -> Void = { _ in }) throws -> FolderScan {
        do {
            _ = try fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        } catch {
            throw FolderAccessError.unreadable
        }
        onReached()
        progress.reached()
        let deadline = ContinuousClock.now + limits.scanBudget
        let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey,
                                      .creationDateKey, .contentModificationDateKey]
        guard limits.maxFiles > 0,
              let walk = fileManager.enumerator(at: root, includingPropertiesForKeys: keys,
                                                options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                errorHandler: { _, _ in progress.passedOver(); return true }) else {
            return FolderScan(items: [], stoppedAt: nil)
        }
        let prefixes = rootPrefixes(root)
        var ids = Set<Int64>()
        var videoCount = 0
        var seen = 0
        var stoppedAt: FolderScan.Limit?
        while true {
            if seen >= limits.maxVisited { stoppedAt = .visited; break }
            // Every time: one slow file on a server mustn't carry the walk far past its budget.
            if isAbandoned() || Task.isCancelled { throw CancellationError() }
            if ContinuousClock.now >= deadline { stoppedAt = .time; break }
            beforeEachFile(seen)
            guard let url = walk.nextObject() as? URL else { break }
            seen += 1
            let name = url.lastPathComponent
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else {
                progress.passedOver()
                continue
            }
            if values.isSymbolicLink == true { continue }
            if values.isDirectory == true {
                // A folder at enumerator level n is n folders below the top.
                if values.isPackage == true || FolderRules.skipsFolder(name) || walk.level > limits.maxDepth {
                    walk.skipDescendants()
                }
                continue
            }
            guard values.isRegularFile == true, !FolderRules.skipsFile(name), let relative = relativePath(url, prefixes: prefixes) else {
                continue
            }
            if SidecarSubtitles.isSubtitle(name) {
                progress.addSubtitle(relative, folder: folder(of: relative))
                continue
            }
            guard FolderRules.isVideo(name) else { continue }
            let size = values.fileSize.map(Int64.init)
            let id = itemID(sourceID: sourceID, relativePath: relative)
            let file = PutioFile(id: id, name: name.precomposedStringWithCanonicalMapping, size: size,
                                 createdAt: (values.creationDate ?? values.contentModificationDate).map(JellyfinSource.dateString))
            guard !LibraryIndex.isSample(file), ids.insert(id).inserted else { continue }
            progress.addVideo(file, relative: relative, size: size)
            videoCount += 1
            if videoCount >= limits.maxFiles { stoppedAt = .files; break }
        }
        return progress.scan(sourceID: sourceID, stoppedAt: stoppedAt)
    }

    /// The folder part of a relative path ("" at the top).
    static func folder(of relative: String) -> String {
        guard let slash = relative.lastIndex(of: "/") else { return "" }
        return String(relative[..<slash])
    }

    /// Whether there's at least one video below `root` (by the same rules) among the first `lookingAtMost` files and
    /// folders; false when it can't be read.
    public static func containsVideo(in root: URL, lookingAtMost: Int = .max, fileManager: FileManager = .default) -> Bool {
        let items = try? scan(root: root, sourceID: documentsID, limits: Limits(maxFiles: 1, maxVisited: lookingAtMost),
                              fileManager: fileManager)
        return items?.isEmpty == false
    }

    /// The top folder's path with a trailing "/", as given and with symbolic links resolved (a temporary folder's
    /// /var is /private/var): the enumerator may hand back either form.
    private static func rootPrefixes(_ root: URL) -> [String] {
        let paths = [root.standardizedFileURL.path(percentEncoded: false),
                     root.resolvingSymlinksInPath().path(percentEncoded: false)]
        var prefixes: [String] = []
        for path in paths {
            let prefix = path.hasSuffix("/") ? path : path + "/"
            if !prefixes.contains(prefix) { prefixes.append(prefix) }
        }
        return prefixes
    }

    /// The file's path below the top ("Show/Season 01/E01.mkv"), spelled as on disk; nil when it isn't below it.
    private static func relativePath(_ url: URL, prefixes: [String]) -> String? {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        for prefix in prefixes where path.hasPrefix(prefix) {
            let relative = String(path.dropFirst(prefix.count))
            return relative.isEmpty ? nil : relative
        }
        return nil
    }

    // MARK: Playback

    private func ref(_ entry: LibraryEntry) throws -> FolderRef {
        guard case let .folder(ref)? = entry.source, ref.sourceID == id else {
            throw AppError.decoding(service: "folder", detail: "entry \(entry.id) is not from this folder")
        }
        return ref
    }

    /// A folder has no transcode: what Apple's player can't play goes to the built-in player (`SourceRoute`).
    public var canTranscode: Bool { false }

    /// The file itself, whatever's asked for (there's no transcode). Opening it needs the folder's access held (see
    /// `beginAccess`).
    public func playback(for entry: LibraryEntry, prefer _: PlaybackPreference) async throws -> SourcePlayback {
        let ref = try ref(entry)
        let url = try await root().appending(path: ref.relativePath, directoryHint: .notDirectory)
        return SourcePlayback(url: url, kind: .original, fileSize: ref.size ?? entry.file.size)
    }

    /// Where the folder is now (its bookmark resolved on `FolderIO`'s queue, within `limits.reachTimeout`).
    private func root() async throws -> URL {
        let locate = locate
        return try await FolderIO.run(reach: limits.reachTimeout, single: single) { _ in try locate(false) }
    }

    /// Holds the folder's security-scoped access until the returned value is ended or released; nil when the folder
    /// can't be found within `limits.reachTimeout` or no access is granted (none is needed for the app's own
    /// Documents folder).
    public func beginAccess() async -> SourceAccess? { await hold() }

    private func hold() async -> SourceAccess? {
        let (locate, access) = (locate, access)
        let held = try? await FolderIO.run(reach: limits.reachTimeout, single: single, abandoned: { url, started in
            if started { access.stopAccess(url) }
        }) { _ -> (URL, Bool) in
            let root = try locate(false)
            return (root, access.startAccess(root))
        }
        guard let (root, started) = held, started else { return nil }
        return SourceAccess { access.stopAccess(root) }
    }

    /// Nothing keeps watch state for a folder: nothing to merge.
    public func position(for entry: LibraryEntry) async throws -> SourceProgress {
        _ = try ref(entry)
        return SourceProgress(seconds: 0, played: false)
    }

    /// Nothing to tell a folder.
    public func report(_ event: PlaybackReport, for entry: LibraryEntry) async {}

    /// The subtitle files found next to the video when the folder was read (`SidecarSubtitles`); the id is the file's
    /// relative path.
    public func subtitles(for entry: LibraryEntry) async throws -> [SourceSubtitle] {
        let ref = try ref(entry)
        guard !ref.subtitles.isEmpty else { return [] }
        let root = try await root()
        let video = (ref.relativePath as NSString).lastPathComponent
        return ref.subtitles.compactMap { relative in
            let name = (relative as NSString).lastPathComponent
            guard let tags = SidecarSubtitles.tags(of: name, for: video) else { return nil }
            return SourceSubtitle(id: relative, language: tags.language, title: name.precomposedStringWithCanonicalMapping,
                                  url: root.appending(path: relative, directoryHint: .notDirectory), isForced: tags.isForced, isSDH: tags.isSDH)
        }
    }

    /// A subtitle file read from disk (on `FolderIO`'s queue, within `limits.reachTimeout`), with the folder's access
    /// held meanwhile. A file over `FolderRules.maxSubtitleBytes` isn't a subtitle file: it isn't read.
    public func subtitleData(_ subtitle: SourceSubtitle) async throws -> Data? {
        let held = await hold()
        defer { held?.end() }
        let url = subtitle.url
        return try await FolderIO.run(reach: limits.reachTimeout, single: single) { _ in
            if let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > FolderRules.maxSubtitleBytes {
                throw AppError.decoding(service: "folder", detail: "\(url.lastPathComponent) is larger than \(FolderRules.maxSubtitleBytes / 1_048_576) MB")
            }
            return try Data(contentsOf: url)
        }
    }
}

/// What a folder walk has found so far: filled in by the walk on `FolderIO`'s queue, read by it at the end or by the
/// caller that stopped waiting for it (a partial read).
final class FolderScanProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var videos: [(file: PutioFile, relative: String, size: Int64?)] = []
    private var subtitles: [String: [String]] = [:]
    private var reachedFlag = false
    private var passedOverFlag = false

    /// The top was listed (the folder answered).
    var hasReached: Bool { lock.withLock { reachedFlag } }
    func reached() { lock.withLock { reachedFlag = true } }
    /// Something below the top couldn't be read (a folder, a file's details): skipped.
    func passedOver() { lock.withLock { passedOverFlag = true } }

    func addVideo(_ file: PutioFile, relative: String, size: Int64?) { lock.withLock { videos.append((file, relative, size)) } }
    func addSubtitle(_ relative: String, folder: String) { lock.withLock { subtitles[folder, default: []].append(relative) } }

    /// The videos found so far, each with the subtitle files seen next to it.
    func scan(sourceID: String, stoppedAt: FolderScan.Limit?) -> FolderScan {
        let (videos, subtitles, passedOver) = lock.withLock { (self.videos, self.subtitles, passedOverFlag) }
        let items = videos.map { video in
            let name = (video.relative as NSString).lastPathComponent
            let sidecars = (subtitles[FolderSource.folder(of: video.relative)] ?? [])
                .filter { SidecarSubtitles.tags(of: ($0 as NSString).lastPathComponent, for: name) != nil }
            let ref = FolderRef(sourceID: sourceID, relativePath: video.relative, size: video.size, subtitles: sidecars)
            return SourceItem(entry: LibraryEntry(file: video.file, match: nil,
                                                  folderName: FolderRules.showFolderName(path: video.relative.precomposedStringWithCanonicalMapping),
                                                  source: .folder(ref)))
        }
        return FolderScan(items: items, stoppedAt: stoppedAt, passedOver: passedOver)
    }
}

/// What a folder walk found, and the limit it stopped at (nil: it went through everything).
struct FolderScan: Sendable {
    enum Limit: String, Sendable { case files, visited, time }
    let items: [SourceItem]
    let stoppedAt: Limit?
    /// Something below the top couldn't be read and was skipped.
    var passedOver = false

    /// Every video the folder has: no limit reached, nothing skipped.
    var complete: Bool { stoppedAt == nil && !passedOver }
}
