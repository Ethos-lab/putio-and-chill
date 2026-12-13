import AMDBCore
import AMDBKit
import AVFoundation

/// Keeps the downloads honest at launch and on coming back to the app: downloads that stopped while the app was
/// closed, files deleted outside the app, duplicate copies of a title, and leftovers no download points to.
/// Deleting is the exception: only what provably belongs to no record and no running download goes, and when in
/// doubt a file stays (a stopped download's partial goes when it's started again, cancelled or replaced).
@MainActor
final class DownloadHousekeeping {
    /// What the downloader is doing right now.
    struct Live {
        /// Stream download tasks (this session's and those re-attached at launch).
        var streamIDs: Set<Int64> = []
        /// Where this session's stream downloads write (from willDownloadTo).
        var streamLocations: [Int64: String] = [:]
        var originalIDs: Set<Int64> = []
        /// Being set up (asking put.io, converting): no task yet.
        var settingUp: Set<Int64> = []
        /// Finished files whose records aren't updated yet.
        var landing: Set<String> = []

        func isLive(_ fileID: Int64) -> Bool {
            streamIDs.contains(fileID) || originalIDs.contains(fileID) || settingUp.contains(fileID)
        }
    }

    private let app: AppModel

    init(app: AppModel) { self.app = app }

    /// At launch, once the download sessions' running tasks are known. `live` is asked again after each wait.
    func tidy(live: () -> Live, size: (Int64) -> Int64?) async {
        await markInterrupted(live())
        await tidyFinished(size: size)
        // The demo's downloads are pretend ones: never sweep a real device's downloads away for them.
        if !DemoMode.isEnabled { sweep(live()) }
    }

    /// Downloads that were waiting or running when the app was closed and didn't carry on. One that finished
    /// meanwhile (its package plays offline, or its original file is in place) is recorded as done; the others show
    /// as stopped (tap to try again), keeping what they wrote until they're started again or removed.
    private func markInterrupted(_ live: Live) async {
        for record in app.downloads.records where !live.isLive(record.fileID) {
            switch record.state {
            case .queued, .downloading, .converting:
                if let landed = Self.landedCopy(of: record) {
                    await app.downloads.update(fileID: record.fileID) {
                        $0.state = .done(relativePath: landed)
                        $0.partialPath = nil
                    }
                } else {
                    await app.downloads.update(fileID: record.fileID) { $0.state = .failed(.other) }
                }
            default:
                break
            }
        }
    }

    /// Where an interrupted download's finished copy is, if it finished: its stream package plays offline, or its
    /// original file is in Originals.
    private static func landedCopy(of record: DownloadRecord) -> String? {
        if let partial = record.partialPath, let url = existing(stored: partial),
           AVURLAsset(url: url).assetCache?.isPlayableOffline == true {
            return partial
        }
        let originals = OriginalFileDownloader.folder
        let names = (try? FileManager.default.contentsOfDirectory(atPath: originals.path)) ?? []
        guard let name = names.first(where: { $0.hasPrefix("\(record.fileID).") && !$0.hasSuffix(".resume") }) else { return nil }
        return DownloadPaths.stored(location: originals.appendingPathComponent(name).path, home: NSHomeDirectory())
    }

    /// Files deleted outside the app first, then duplicate copies of a title (a copy that's gone is never kept over
    /// one still here); the dropped copies' files go.
    private func tidyFinished(size: (Int64) -> Int64?) async {
        var bytes: [Int64: Int64] = [:]
        var played: [Int64: Date] = [:]
        for record in app.downloads.finished {
            bytes[record.fileID] = size(record.fileID) ?? 0
            if let date = app.library.watchedAt(fileID: record.fileID) { played[record.fileID] = date }
        }
        let result = await app.downloads.tidyFinished(isMissing: { !fileExists($0) }, bytes: bytes, lastPlayed: played)
        for id in result.removed { app.removeOfflineSubtitles(fileID: id) }
        for record in result.dropped {
            if case let .done(stored) = record.state { Self.deleteStored(stored) }
        }
    }

    /// Finished downloads whose files were deleted outside the app (iPhone Storage, the system freeing space) become
    /// "Removed from this device" (Download Again), and their offline subtitles go.
    func checkFiles() async {
        let removed = await app.downloads.markRemoved { !fileExists($0) }
        for id in removed { app.removeOfflineSubtitles(fileID: id) }
    }

    private func fileExists(_ record: DownloadRecord) -> Bool {
        guard case let .done(stored) = record.state else { return true }
        // Demo mode's stream "downloads" have no file behind them (`-demoRemovedDownload` pretends the seeded one went).
        if DemoMode.isEnabled, !stored.hasPrefix("Library/Originals/") {
            return !(DemoMode.removesDownload && stored == DemoMode.seededDownloadPath)
        }
        return Self.existing(stored: stored) != nil
    }

    /// Deletes stream packages and original files (or their resume data) that no record and no running download
    /// owns (`DownloadSweep`).
    private func sweep(_ live: Live) {
        let home = NSHomeDirectory()
        let manager = FileManager.default
        let library = URL(fileURLWithPath: home).appendingPathComponent("Library", isDirectory: true)
        var found: [String] = []
        let folders = (try? manager.contentsOfDirectory(at: library, includingPropertiesForKeys: nil)) ?? []
        for folder in folders where folder.lastPathComponent.hasPrefix("com.apple.UserManagedAssets") {
            for item in (try? manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            where item.pathExtension == "movpkg" {
                found.append(DownloadPaths.stored(location: item.path, home: home))
            }
        }
        for item in (try? manager.contentsOfDirectory(at: OriginalFileDownloader.folder, includingPropertiesForKeys: nil)) ?? [] {
            found.append(DownloadPaths.stored(location: item.path, home: home))
        }
        let records = app.downloads.records
        let unknown = live.streamIDs.contains { id in
            live.streamLocations[id] == nil && records.first(where: { $0.fileID == id })?.partialPath == nil
        }
        let orphans = DownloadSweep.orphans(found: found, records: records,
                                            running: Set(live.streamLocations.values).union(live.landing),
                                            liveFileIDs: live.streamIDs.union(live.originalIDs).union(live.settingUp),
                                            unknownLiveStreams: unknown, home: home)
        for path in orphans { Self.deleteStored(path) }
    }

    // MARK: Paths

    /// The file for a saved location, if it's still there.
    static func existing(stored: String) -> URL? {
        let path = DownloadPaths.resolve(stored: stored, home: NSHomeDirectory())
        for candidate in [path, "/private" + path] where FileManager.default.fileExists(atPath: candidate) {
            return URL(fileURLWithPath: candidate)
        }
        return nil
    }

    /// Deletes a saved location, wherever the container is now.
    static func deleteStored(_ stored: String) {
        let path = DownloadPaths.resolve(stored: stored, home: NSHomeDirectory())
        for candidate in [path, "/private" + path] where FileManager.default.fileExists(atPath: candidate) {
            try? FileManager.default.removeItem(atPath: candidate)
        }
    }
}
