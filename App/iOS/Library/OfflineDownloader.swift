import AMDBCore
import AMDBKit
import AVFoundation
import Observation

/// Offline copies via Apple's HLS download system (same as the Apple TV app): resumable, keeps subtitles,
/// plays in the same native player. A video Apple's player can't play is downloaded as the original file instead
/// (OriginalFileDownloader) and plays in the built-in player; in the Mac app (no built-in player) put.io converts it
/// to MP4 first. Apple's HLS downloads don't run in the Simulator (demo mode pretends there).
///
/// One download per title (`DownloadKey`): every start goes through `start(_:)`, which says when the title is
/// already on the device or on its way.
@Observable @MainActor
final class OfflineDownloader: NSObject, AVAssetDownloadDelegate {
    static var isSupported: Bool {
        #if targetEnvironment(simulator)
        // Only the demo's original-file download (from a local test server) works here.
        DemoMode.playURL != nil
        #else
        true
        #endif
    }

    /// A downloaded original file (the built-in player plays it), rather than an HLS package (Apple's player).
    static func isOriginalFile(_ url: URL) -> Bool { url.pathExtension.lowercased() != "movpkg" }

    /// What asking for a download did.
    enum StartResult: Equatable {
        case started
        /// The title is already on the device, or on its way (that copy's record).
        case already(DownloadRecord)
        /// Downloads don't run here, or the file isn't put.io's.
        case unavailable
    }

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private var session: AVAssetDownloadURLSession?
    @ObservationIgnored private var tasks: [Int64: AVAssetDownloadTask] = [:]
    /// Where each running download is being written, from willDownloadTo (newer iOS reports it there).
    @ObservationIgnored private var locations: [Int64: String] = [:]
    /// Highest progress reported per download, so the app's own bar never moves backwards.
    @ObservationIgnored private var reported: [Int64: Double] = [:]
    @ObservationIgnored private var progressObservers: [Int64: NSKeyValueObservation] = [:]
    /// Downloads being set up (waiting for put.io's conversion or the stream): not started twice.
    @ObservationIgnored private var starting: Set<Int64> = []
    /// The file each download is of, and whether put.io already converted it (asked once per download).
    @ObservationIgnored private var attempts: [Int64: Attempt] = [:]
    /// Original-file downloads, for videos Apple's player can't play.
    @ObservationIgnored private let originals: OriginalFileDownloader

    private struct Attempt {
        var entry: LibraryEntry
        var converted = false
    }

    init(app: AppModel) {
        self.app = app
        originals = OriginalFileDownloader(app: app, identifier: "app.amdb.downloads.originals")
        super.init()
        originals.onFinished = { [weak self] id, stored in self?.finished(fileID: id, stored: stored) }
        originals.onFailed = { [weak self] id, failure in self?.originalFailed(fileID: id, failure) }
    }

    private func ensureSession() -> AVAssetDownloadURLSession {
        if let session { return session }
        let made = AVAssetDownloadURLSession(configuration: .background(withIdentifier: "app.amdb.downloads"),
                                             assetDownloadDelegate: self, delegateQueue: .main)
        session = made
        return made
    }

    // MARK: Launch

    /// Re-attaches to downloads that continued while the app was closed, then tidies up: downloads that stopped,
    /// duplicate copies of a title, leftovers nothing points to, and files deleted outside the app.
    func restore() {
        guard Self.isSupported else {
            Task { await checkFiles() }
            return
        }
        Task { await originals.restore() }
        ensureSession().getAllTasks { tasks in
            MainActor.assumeIsolated {
                for case let task as AVAssetDownloadTask in tasks {
                    if let id = task.taskDescription.flatMap(Int64.init) {
                        self.tasks[id] = task
                        self.observeProgress(task, fileID: id)
                    }
                }
                Task { await self.tidy() }
            }
        }
    }

    private func tidy() async {
        await markInterrupted()
        await collapseDuplicates()
        // The demo's downloads are pretend ones: never sweep a real device's downloads away for them.
        if !DemoMode.isEnabled { sweep() }
        await checkFiles()
    }

    /// Downloads that were waiting or running when the app was closed and didn't carry on: shown as stopped (tap to
    /// try again) instead of spinning forever; a stream download's partial package goes.
    private func markInterrupted() async {
        await originals.restore()
        for record in app.downloads.records where tasks[record.fileID] == nil && !starting.contains(record.fileID)
            && !originals.isRunning(fileID: record.fileID) {
            switch record.state {
            case .queued, .downloading, .converting:
                discardPartial(fileID: record.fileID)
                await app.downloads.update(fileID: record.fileID) { $0.state = .failed(.other) }
            default:
                break
            }
        }
    }

    /// Two finished copies of one title (from before downloads were per title): one stays, the others' files go.
    private func collapseDuplicates() async {
        var bytes: [Int64: Int64] = [:]
        var played: [Int64: Date] = [:]
        for record in app.downloads.finished {
            bytes[record.fileID] = size(fileID: record.fileID) ?? 0
            if let date = app.library.watchedAt(fileID: record.fileID) { played[record.fileID] = date }
        }
        for record in await app.downloads.collapseDuplicates(bytes: bytes, lastPlayed: played) {
            if case let .done(stored) = record.state { deleteStored(stored) }
        }
    }

    /// Deletes stream packages and original files (or their resume data) no download points to: failed or cancelled
    /// tries that would otherwise sit there, taking space nothing could free.
    private func sweep() {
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
        for path in DownloadSweep.orphans(found: found, records: app.downloads.records, running: Set(locations.values), home: home) {
            deleteStored(path)
        }
    }

    /// Finished downloads whose files were deleted outside the app (iPhone Storage, the system freeing space) become
    /// "Removed from this device" (Download Again), and their offline subtitles go. At launch and on every return to
    /// the foreground.
    func checkFiles() async {
        let removed = await app.downloads.markRemoved { [self] record in !fileExists(record) }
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

    // MARK: Starting

    /// Saves `entry` to this device, unless its title is already here or on its way (any copy of it): every
    /// download starts here.
    @discardableResult
    func start(_ entry: LibraryEntry) async -> StartResult {
        // Offline copies are put.io's only.
        guard Self.isSupported, entry.isPutio, app.putio != nil else { return .unavailable }
        if let holder = app.downloads.holder(for: entry),
           !(holder.fileID == entry.id && holder.state == .waitingForConnection && !isBusy(entry.id)) {
            return .already(holder)
        }
        guard !isBusy(entry.id) else { return app.downloads.record(fileID: entry.id).map { .already($0) } ?? .unavailable }
        // One record per title: earlier failed or removed copies of it go, with whatever they left.
        for stale in await app.downloads.dropStale(of: DownloadKey.of(entry), keeping: entry.id) {
            discardPartial(stale)
            OriginalFileDownloader.removeResumeData(stale.fileID)
        }
        discardPartial(fileID: entry.id)
        let match = entry.match
        await app.downloads.upsert(DownloadRecord(
            fileID: entry.id, title: entry.displayTitle, posterPath: match?.posterPath, tmdbID: match?.tmdbID,
            kind: match?.mediaType, season: match?.season, episode: match?.episode, state: .queued))
        // Subtitles aren't muxed into the copy; put.io's subtitle files are saved next to it so the app's own
        // subtitles menu works offline too.
        let fileID = entry.id
        Task { await app.cachePutioSubtitles(fileID: fileID) }
        await run(entry)
        return .started
    }

    private func isBusy(_ fileID: Int64) -> Bool {
        tasks[fileID] != nil || starting.contains(fileID) || originals.isRunning(fileID: fileID)
    }

    /// Setting up can take a minute (put.io is asked several things); the download can be cancelled meanwhile, which
    /// removes its record. Checked after every wait: a download started for a record that's gone would write
    /// gigabytes nobody could see or delete.
    private func stillWanted(_ fileID: Int64) -> Bool { app.downloads.record(fileID: fileID) != nil }

    /// Downloads a queued record's file, the way the player would play it: Apple's stream, else the original file
    /// (iPhone, iPad) or put.io's MP4 (Mac).
    private func run(_ entry: LibraryEntry) async {
        let fileID = entry.id
        starting.insert(fileID)
        defer { starting.remove(fileID) }
        attempts[fileID] = Attempt(entry: entry)
        let route = await BuiltInPlayer.plan(fileID: fileID, app: app).downloadRoute()
        await go(route, entry)
    }

    /// Tries `first`, then whatever comes after it until something is downloading or nothing is left.
    private func go(_ first: DownloadRoute, _ entry: LibraryEntry) async {
        let fileID = entry.id
        var route: DownloadRoute? = first
        while let step = route {
            guard stillWanted(fileID) else { return }
            switch step {
            case .original:
                await startOriginal(entry)
                return
            case .convert:
                await setState(fileID, .converting)
                let ok = await app.conversions.makePlayable(fileID: fileID)
                guard stillWanted(fileID) else { return }
                attempts[fileID, default: Attempt(entry: entry)].converted = true
                if ok {
                    await setState(fileID, .queued)
                    route = .stream
                } else {
                    route = next(after: .convert, fileID: fileID)
                }
            case .stream:
                switch await startStream(entry) {
                case .started, .stopped: return
                case .unplayable: route = next(after: .stream, fileID: fileID)
                }
            }
        }
        await setState(fileID, .failed(.other))
    }

    /// The step after `failed`. Going to the original file remembers the built-in player for the file, as the
    /// player does once it plays there.
    private func next(after failed: DownloadRoute, fileID: Int64) -> DownloadRoute? {
        let next = DownloadRoute.after(failed: failed, converted: attempts[fileID]?.converted ?? false,
                                       preference: app.settings.unsupportedVideoPlayer, builtInAvailable: BuiltInPlayer.isAvailable)
        if next == .original { app.playbackEngines.remember(.builtIn, fileID: fileID) }
        return next
    }

    private enum StreamStart { case started, stopped, unplayable }

    /// Starts Apple's stream download, once put.io's stream is known to play.
    private func startStream(_ entry: LibraryEntry) async -> StreamStart {
        guard let putio = app.putio else { return .unplayable }
        #if targetEnvironment(simulator)
        if DemoMode.isEnabled {
            startDemoStream(fileID: entry.id)
            return .started
        }
        #endif
        let asset = AVURLAsset(url: putio.hlsURL(fileID: entry.id, subtitles: false))
        let playable = await Self.within(seconds: 20, { try? await asset.load(.isPlayable) }) ?? false
        guard stillWanted(entry.id) else { return .stopped }
        guard playable else { return .unplayable }
        let configuration = AVAssetDownloadConfiguration(asset: asset, title: entry.displayTitle)
        // put.io can be slow to answer for a video it's still preparing: don't wait on it forever.
        if let selections = await Self.within(seconds: 20, { UncheckedBox(try? await asset.load(.allMediaSelections)) })?.value
            ?? nil {
            configuration.primaryContentConfiguration.mediaSelections = selections
        }
        guard stillWanted(entry.id) else { return .stopped }
        if app.settings.downloadDataSaver {
            configuration.primaryContentConfiguration.variantQualifiers = [
                AVAssetVariantQualifier(predicate: NSPredicate(format: "peakBitRate <= 3000000")),
            ]
        }
        let task = ensureSession().makeAssetDownloadTask(downloadConfiguration: configuration)
        task.taskDescription = String(entry.id)
        // A streamed (HLS) download has no fixed size, so iOS's own download Live Activity estimates the total from
        // what it has fetched so far and the number keeps changing. Tell it up front: bitrate × length.
        let dataSaver = app.settings.downloadDataSaver
        if let expected = await Self.within(seconds: 20, { await Self.expectedBytes(asset, dataSaver: dataSaver) }) {
            task.countOfBytesClientExpectsToReceive = expected
        }
        // Cancelled during the last wait: the task was made but never started.
        guard stillWanted(entry.id) else {
            task.cancel()
            return .stopped
        }
        tasks[entry.id] = task
        observeProgress(task, fileID: entry.id)
        task.resume()
        return .started
    }

    #if targetEnvironment(simulator)
    /// The Simulator can't make Apple's stream downloads: demo mode pretends, so the download screens can be tried.
    /// `-demoStreamFails` makes it fail part-way, like a stream put.io can't serve.
    private func startDemoStream(fileID: Int64) {
        Task {
            for progress in [0.2, 0.5, 0.8] {
                try? await Task.sleep(for: .milliseconds(600))
                guard stillWanted(fileID) else { return }
                report(fileID: fileID, progress)
            }
            if DemoMode.streamFails {
                await streamFailed(fileID: fileID, error: URLError(.cannotParseResponse))
            } else {
                finished(fileID: fileID, stored: "Library/demo-\(fileID).movpkg")
            }
        }
    }
    #endif

    /// Downloads the original file from put.io (its download link) in the background.
    private func startOriginal(_ entry: LibraryEntry) async {
        guard let putio = app.putio else { return }
        let url: URL
        do {
            url = try await putio.originalURL(fileID: entry.id)
        } catch {
            guard stillWanted(entry.id) else { return }
            await stopped(fileID: entry.id, DownloadProblemMapper.failure(for: error))
            return
        }
        // Cancelled while it was asked for the link.
        guard stillWanted(entry.id) else { return }
        originals.start(fileID: entry.id, url: url, fileName: entry.file.name, expectedBytes: entry.file.size)
    }

    // MARK: Endings

    private func setState(_ fileID: Int64, _ state: DownloadState) async {
        await app.downloads.update(fileID: fileID) { $0.state = state }
    }

    private func finished(fileID: Int64, stored: String) {
        attempts[fileID] = nil
        // Cancelled just before it arrived: nothing lists it, so it goes.
        guard stillWanted(fileID) else {
            deleteStored(stored)
            return
        }
        _ = Task {
            await app.downloads.update(fileID: fileID) {
                $0.state = .done(relativePath: stored)
                $0.partialPath = nil
            }
        }
    }

    /// A download stopped for a reason that isn't worth another way of downloading: say why (never a raw error).
    private func stopped(fileID: Int64, _ failure: DownloadFailure) async {
        switch failure {
        case .cancelled: return
        case .connectionLost: await setState(fileID, .waitingForConnection)
        case let .problem(problem):
            attempts[fileID] = nil
            await setState(fileID, .failed(problem))
        }
    }

    /// Apple's stream download failed: what it wrote goes, then the next way of downloading the file (the original
    /// file, or put.io's MP4 on the Mac). No space, no connection or a file put.io no longer has: no other way helps.
    private func streamFailed(fileID: Int64, error: Error) async {
        guard let record = app.downloads.record(fileID: fileID) else { return }
        if case .done = record.state { return }
        let failure = DownloadProblemMapper.failure(for: error)
        if failure == .cancelled { return }
        discardPartial(fileID: fileID)
        guard failure == .problem(.other) else {
            await stopped(fileID: fileID, failure)
            return
        }
        guard let route = next(after: .stream, fileID: fileID) else {
            await stopped(fileID: fileID, .problem(.other))
            return
        }
        let entry = await attemptEntry(fileID: fileID, record: record)
        starting.insert(fileID)
        defer { starting.remove(fileID) }
        await setState(fileID, .queued)
        await go(route, entry)
    }

    private func originalFailed(fileID: Int64, _ failure: DownloadFailure) {
        guard stillWanted(fileID) else { return }
        _ = Task { await stopped(fileID: fileID, failure) }
    }

    /// The file a download is of: as it was started, else what the library or put.io knows (after a relaunch).
    private func attemptEntry(fileID: Int64, record: DownloadRecord) async -> LibraryEntry {
        if let attempt = attempts[fileID] { return attempt.entry }
        if let known = app.library.entries.first(where: { $0.id == fileID }) { return known }
        if let file = try? await app.putio?.file(id: fileID) {
            return LibraryEntry(file: file, match: entry(for: record).match, folderName: nil)
        }
        return entry(for: record)
    }

    // MARK: Progress

    /// `work`'s answer, or nil if it takes longer than `seconds` (it's left to finish on its own).
    static func within<T: Sendable>(seconds: Double, _ work: @escaping @Sendable () async -> T?) async -> T? {
        let once = ResumeOnce<T?>()
        return await withCheckedContinuation { continuation in
            once.set(continuation)
            Task { once.resume(await work()) }
            Task {
                try? await Task.sleep(for: .seconds(seconds))
                once.resume(nil)
            }
        }
    }

    /// Size of the variant the download will pick (highest quality, or ≤ 3 Mbps with Data saver) for the whole video.
    static func expectedBytes(_ asset: AVURLAsset, dataSaver: Bool) async -> Int64? {
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0,
              let variants = try? await asset.load(.variants) else { return nil }
        let rates = variants.compactMap { $0.averageBitRate ?? $0.peakBitRate }
        let allowed = dataSaver ? rates.filter { $0 <= 3_000_000 } : rates
        guard let bitRate = (allowed.isEmpty ? rates : allowed).max(), bitRate > 0 else { return nil }
        return Int64(bitRate * duration / 8)
    }

    /// iOS 27 reports download progress on the task's Progress (the time-range callback is deprecated).
    private func observeProgress(_ task: AVAssetDownloadTask, fileID: Int64) {
        progressObservers[fileID] = task.progress.observe(\.fractionCompleted) { [weak self] progress, _ in
            let value = progress.fractionCompleted
            Task { @MainActor in self?.report(fileID: fileID, value) }
        }
    }

    private func report(fileID: Int64, _ value: Double) {
        guard value.isFinite, value > (reported[fileID] ?? 0) + 0.002 || value >= 1 else { return }
        reported[fileID] = min(value, 1)
        Task { await app.downloads.progress(fileID: fileID, min(value, 1)) }
    }

    // MARK: Removing

    func cancel(fileID: Int64) async {
        tasks[fileID]?.cancel()
        tasks[fileID] = nil
        attempts[fileID] = nil
        originals.cancel(fileID: fileID)
        // Taken before the wait, so the task's own completion (which can land meanwhile) doesn't take it first.
        let partial = locations.removeValue(forKey: fileID) ?? app.downloads.record(fileID: fileID)?.partialPath
        await remove(fileID: fileID)
        // A cancelled HLS download leaves what it had written; nothing lists it any more, so it goes now.
        if let partial { deleteStored(partial) }
    }

    /// Deletes the offline copy (the put.io file is untouched).
    func remove(fileID: Int64) async {
        if let url = localURL(fileID: fileID) { try? FileManager.default.removeItem(at: url) }
        await app.downloads.remove(fileID: fileID)
    }

    /// Deletes what an unfinished stream download wrote, and forgets where it was.
    private func discardPartial(fileID: Int64) {
        let partial = locations.removeValue(forKey: fileID) ?? app.downloads.record(fileID: fileID)?.partialPath
        guard let partial else { return }
        deleteStored(partial)
        if app.downloads.record(fileID: fileID)?.partialPath != nil {
            _ = Task { await app.downloads.update(fileID: fileID) { $0.partialPath = nil } }
        }
    }

    /// The same for a record that is already gone from the list.
    private func discardPartial(_ record: DownloadRecord) {
        if let partial = locations.removeValue(forKey: record.fileID) ?? record.partialPath { deleteStored(partial) }
    }

    /// Deletes a saved location, wherever the container is now.
    private func deleteStored(_ stored: String) {
        let path = DownloadPaths.resolve(stored: stored, home: NSHomeDirectory())
        for candidate in [path, "/private" + path] where FileManager.default.fileExists(atPath: candidate) {
            try? FileManager.default.removeItem(atPath: candidate)
        }
    }

    // MARK: Playing

    /// A playable library entry for a download, even when put.io isn't reachable (offline) or the file left put.io.
    func entry(for record: DownloadRecord) -> LibraryEntry {
        if let known = app.library.entries.first(where: { $0.id == record.fileID }) { return known }
        let match = record.tmdbID.map {
            LibraryMatch(tmdbID: $0, mediaType: record.kind ?? .movie, season: record.season, episode: record.episode,
                         confidence: 1, title: record.title, posterPath: record.posterPath)
        }
        return LibraryEntry(file: PutioFile(id: record.fileID, name: record.title, fileType: "VIDEO"), match: match, folderName: nil)
    }

    /// Space the offline copy takes on this device.
    func size(fileID: Int64) -> Int64? {
        guard let url = localURL(fileID: fileID) else { return nil }
        // An original file is one file; an HLS package is a folder.
        if Self.isOriginalFile(url) {
            return (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize.map(Int64.init)
        }
        guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) else { return nil }
        var total: Int64 = 0
        for case let file as URL in files {
            total += Int64((try? file.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    func localURL(fileID: Int64) -> URL? {
        guard case let .done(stored)? = app.downloads.record(fileID: fileID)?.state else { return nil }
        // Demo mode's "downloads" have no file behind them; they play the demo video (an original it downloaded does).
        if DemoMode.isEnabled, !stored.hasPrefix("Library/Originals/") { return app.putio?.hlsURL(fileID: fileID, subtitles: false) }
        return Self.existing(stored: stored)
    }

    /// The file for a saved location, if it's still there.
    private static func existing(stored: String) -> URL? {
        let path = DownloadPaths.resolve(stored: stored, home: NSHomeDirectory())
        for candidate in [path, "/private" + path] where FileManager.default.fileExists(atPath: candidate) {
            return URL(fileURLWithPath: candidate)
        }
        return nil
    }

    // MARK: AVAssetDownloadDelegate (delivered on the main queue)

    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didLoad timeRange: CMTimeRange,
                                totalTimeRangesLoaded loadedTimeRanges: [NSValue], timeRangeExpectedToLoad: CMTimeRange) {
        guard let id = assetDownloadTask.taskDescription.flatMap(Int64.init) else { return }
        let expected = timeRangeExpectedToLoad.duration.seconds
        let loaded = loadedTimeRanges.map { $0.timeRangeValue.duration.seconds }.reduce(0, +)
        let progress = expected > 0 ? min(1, loaded / expected) : 0
        MainActor.assumeIsolated { self.report(fileID: id, progress) }
    }

    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, willDownloadTo location: URL) {
        guard let id = assetDownloadTask.taskDescription.flatMap(Int64.init) else { return }
        let stored = DownloadPaths.stored(location: location.path, home: NSHomeDirectory())
        MainActor.assumeIsolated {
            self.locations[id] = stored
            // Saved too, so what it wrote can be found and deleted after a relaunch.
            _ = Task { await self.app.downloads.update(fileID: id) { $0.partialPath = stored } }
        }
    }

    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = assetDownloadTask.taskDescription.flatMap(Int64.init) else { return }
        let stored = DownloadPaths.stored(location: location.path, home: NSHomeDirectory())
        MainActor.assumeIsolated {
            // Cancelled while it was being set up: the record went before the download could be stopped.
            guard self.app.downloads.record(fileID: id) != nil else {
                self.locations[id] = nil
                self.deleteStored(stored)
                return
            }
            self.locations[id] = stored
            self.finished(fileID: id, stored: stored)
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let id = task.taskDescription.flatMap(Int64.init) else { return }
        MainActor.assumeIsolated {
            self.tasks[id] = nil
            self.progressObservers[id] = nil
            self.reported[id] = nil
            // No record any more (cancelled while it was being set up): whatever it wrote goes.
            guard let record = self.app.downloads.record(fileID: id) else {
                if let location = self.locations.removeValue(forKey: id) { self.deleteStored(location) }
                return
            }
            if let error {
                _ = Task { await self.streamFailed(fileID: id, error: error) }
                return
            }
            let location = self.locations.removeValue(forKey: id)
            // Make sure it's marked done even if didFinishDownloadingTo never came.
            if case .done = record.state { return }
            if let location { self.finished(fileID: id, stored: location) }
        }
    }
}

/// Carries a value that isn't Sendable (AVMediaSelection) out of the time-limited task that loaded it.
private struct UncheckedBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

/// Resumes a continuation once, whichever answer comes first.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?
    private var pending: T?
    private var done = false

    func set(_ continuation: CheckedContinuation<T, Never>) {
        lock.withLock {
            if done, let pending { continuation.resume(returning: pending); self.pending = nil } else { self.continuation = continuation }
        }
    }

    func resume(_ value: T) {
        lock.withLock {
            guard !done else { return }
            done = true
            if let continuation { continuation.resume(returning: value); self.continuation = nil } else { pending = value }
        }
    }
}
