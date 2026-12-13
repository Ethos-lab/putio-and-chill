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
    /// Stream download tasks, running or paused (suspended), this session's and those re-attached at launch.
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
    /// The way to carry on after Apple's stream failed, for when the download's turn comes (`streamFailed`).
    @ObservationIgnored private var nextRoutes: [Int64: DownloadRoute] = [:]
    /// Asked for since launch: not downloads the app was closed on.
    @ObservationIgnored private var fresh: Set<Int64> = []
    /// The queue starts downloads once the launch restore knows what the system kept running.
    @ObservationIgnored private var ready = false
    /// Original-file downloads, for videos Apple's player can't play.
    @ObservationIgnored private let originals: OriginalFileDownloader
    @ObservationIgnored private let housekeeping: DownloadHousekeeping
    @ObservationIgnored private let connection = ConnectionMonitor()
    /// Finished files whose records aren't updated yet (the launch sweep keeps them).
    @ObservationIgnored private var landing: Set<String> = []
    #if targetEnvironment(simulator)
    /// The demo's pretend stream downloads: how far each got, and which run of it is current (one at a time).
    @ObservationIgnored private var demoProgress: [Int64: Double] = [:]
    @ObservationIgnored private var demoRuns: [Int64: UUID] = [:]
    #endif

    private struct Attempt {
        var entry: LibraryEntry
        var converted = false
    }

    init(app: AppModel) {
        self.app = app
        originals = OriginalFileDownloader(app: app, identifier: Self.originalsIdentifier)
        housekeeping = DownloadHousekeeping(app: app)
        super.init()
        originals.onFinished = { [weak self] id, stored in self?.finished(fileID: id, stored: stored) }
        originals.onFailed = { [weak self] id, failure in self?.originalFailed(fileID: id, failure) }
        originals.onInterrupted = { [weak self] id in self?.originalInterrupted(fileID: id) }
        connection.onChange = { [weak self] online in self?.connectionChanged(online: online) }
    }

    private static let streamsIdentifier = "app.amdb.downloads"
    private static let originalsIdentifier = "app.amdb.downloads.originals"

    private func ensureSession() -> AVAssetDownloadURLSession {
        if let session { return session }
        let made = AVAssetDownloadURLSession(configuration: .background(withIdentifier: Self.streamsIdentifier),
                                             assetDownloadDelegate: self, delegateQueue: .main)
        session = made
        return made
    }

    // MARK: Launch

    /// Re-attaches to downloads that continued (or were paused) while the app was closed, tidies up
    /// (`DownloadHousekeeping`), then runs the saved queue: paused downloads stay paused, the rest carry on in order.
    func restore() {
        connection.start()
        guard Self.isSupported else {
            Task { await checkFiles() }
            return
        }
        ensureSession().getAllTasks { tasks in
            MainActor.assumeIsolated {
                for case let task as AVAssetDownloadTask in tasks {
                    if let id = task.taskDescription.flatMap(Int64.init) {
                        self.tasks[id] = task
                        self.observeProgress(task, fileID: id)
                    }
                }
                Task {
                    await self.originals.restore()
                    await self.housekeeping.tidy(live: { self.live }, size: { self.size(fileID: $0) })
                    await self.startQueue()
                    // Languages still missing from finished downloads (once a day each).
                    await self.app.retryOfflineSubtitles()
                }
            }
        }
    }

    /// The system woke the app for a background session's events (`BackgroundSessionEvents`): once the downloads
    /// list is read, the session is made so they're delivered, and downloads that finished meanwhile are recorded.
    func wake(sessionIdentifier: String) {
        guard Self.isSupported else { return }
        Task {
            await app.downloads.load()
            switch sessionIdentifier {
            case Self.streamsIdentifier: _ = ensureSession()
            case Self.originalsIdentifier: originals.wake()
            default: break
            }
        }
    }

    /// The saved queue, now that the running tasks are known: the ones the system kept running carry on (while
    /// there's room), the others stop where they got to; then whatever's next starts.
    private func startQueue() async {
        let streams = Set(tasks.keys)
        let originalIDs = originals.runningIDs
        let online = connection.isOnline
        let records = app.downloads.records
        let reported = reported
        let plan = app.downloads.changeQueue { queue in
            DownloadLaunch.plan(queue: &queue, records: records, streamTasks: streams, originalTasks: originalIDs,
                                online: online, reported: reported)
        }
        for id in plan.cancel {
            tasks.removeValue(forKey: id)?.cancel()
            originals.cancel(fileID: id)
        }
        for id in plan.halt { halt(id) }
        // Kept running: a stream download re-attached suspended (paused before the app closed) carries on.
        for id in plan.resume { tasks[id]?.resume() }
        ready = true
        for (id, state) in plan.states { await setState(id, state) }
        pump()
    }

    /// Finished downloads deleted outside the app become "Removed from this device". At launch, on every return to
    /// the foreground, and when a download that should be here isn't.
    func checkFiles() async { await housekeeping.checkFiles() }

    /// What's running now, for the housekeeping.
    private var live: DownloadHousekeeping.Live {
        DownloadHousekeeping.Live(streamIDs: Set(tasks.keys), streamLocations: locations,
                                  originalIDs: originals.runningIDs, settingUp: starting.union(fresh), landing: landing)
    }

    // MARK: Starting

    /// Saves `entry` to this device, unless its title is already here or on its way (any copy of it): every
    /// download starts here. It joins the queue and returns at once; the queue starts it when its turn comes.
    @discardableResult
    func start(_ entry: LibraryEntry) async -> StartResult {
        // Offline copies are put.io's only.
        guard Self.isSupported, entry.isPutio, app.putio != nil else { return .unavailable }
        // Its own download, paused or waiting for a connection: carry on now.
        if let own = app.downloads.record(fileID: entry.id), app.downloads.queue.status(fileID: entry.id) != nil {
            switch own.state {
            case .paused:
                await resume(fileID: entry.id)
                return .started
            case .waitingForConnection:
                await retryNow(fileID: entry.id)
                return .started
            default:
                break
            }
        }
        if let holder = app.downloads.holder(for: entry) { return .already(holder) }
        guard !isBusy(entry.id) else { return app.downloads.record(fileID: entry.id).map { .already($0) } ?? .unavailable }
        let key = DownloadKey.of(entry)
        // One record per title: earlier failed or removed copies of it go, with whatever they left.
        for stale in await app.downloads.dropStale(of: key, keeping: entry.id) {
            discardPartial(stale)
            OriginalFileDownloader.removeResumeData(stale.fileID)
        }
        discardPartial(fileID: entry.id)
        nextRoutes[entry.id] = nil
        let match = entry.match
        await app.downloads.upsert(DownloadRecord(
            fileID: entry.id, title: entry.displayTitle, posterPath: match?.posterPath, tmdbID: match?.tmdbID,
            kind: match?.mediaType, season: match?.season, episode: match?.episode, state: .queued,
            // The subtitles to save when it finishes: the profile that started it (`OfflineSubtitlePlan`).
            subtitles: app.offlineSubtitleState(fileName: entry.file.name, fileSize: entry.file.size)))
        fresh.insert(entry.id)
        attempts[entry.id] = Attempt(entry: entry)
        let fileID = entry.id
        app.downloads.changeQueue { queue in
            queue.remove(fileID: fileID)
            queue.remove(key)
            queue.enqueue(key, fileID: fileID)
        }
        pump()
        return .started
    }

    private func isBusy(_ fileID: Int64) -> Bool {
        tasks[fileID] != nil || starting.contains(fileID) || originals.isRunning(fileID: fileID)
    }

    /// Setting up can take a minute (put.io is asked several things); the download can be cancelled meanwhile, which
    /// removes its record. Checked after every wait: a download started for a record that's gone would write
    /// gigabytes nobody could see or delete.
    private func stillWanted(_ fileID: Int64) -> Bool { app.downloads.record(fileID: fileID) != nil }

    /// Still wanted and still its turn: not paused, cancelled or waiting for the connection meanwhile.
    private func mayGo(_ fileID: Int64) -> Bool {
        stillWanted(fileID) && app.downloads.queue.status(fileID: fileID) == .running
    }

    // MARK: Queue

    /// Starts what the queue says is next (never more than 3 running), and stops anything running out of turn.
    private func pump() {
        guard ready else { return }
        let next = app.downloads.changeQueue { queue in
            let keys = queue.toStart()
            for key in keys { queue.started(key) }
            return keys.compactMap { queue.fileID(of: $0) }
        }
        for id in next { launch(id) }
        // Only running downloads transfer: paused ones, and those waiting for the connection, stay where they got to.
        let queue = app.downloads.queue
        for (id, task) in tasks where task.state == .running {
            if let status = queue.status(fileID: id), status != .running { task.suspend() }
        }
        for id in originals.runningIDs {
            if let status = queue.status(fileID: id), status != .running { originals.pause(fileID: id) }
        }
    }

    /// Its turn came: carry on with what the system kept (a paused stream download), else set it up.
    private func launch(_ fileID: Int64) {
        guard let record = app.downloads.record(fileID: fileID) else {
            app.downloads.changeQueue { $0.remove(fileID: fileID) }
            pump()
            return
        }
        if let task = tasks[fileID] {
            task.resume()
            let progress = max(record.state.progressSoFar, reported[fileID] ?? 0)
            Task { await setState(fileID, .downloading(progress: progress)) }
            return
        }
        guard !starting.contains(fileID) else { return }
        starting.insert(fileID)
        Task {
            defer { starting.remove(fileID) }
            // Paused or cancelled before this ran: it keeps saying so.
            guard mayGo(fileID) else { return }
            await setState(fileID, .preparing)
            let entry = await attemptEntry(fileID: fileID, record: record)
            guard mayGo(fileID) else { return }
            await run(entry)
        }
    }

    /// Stops what's running for a download, keeping what it downloaded: a stream download is suspended (resumed
    /// later where it was), an original file keeps its resume data; one being set up stops at its next check.
    private func halt(_ fileID: Int64) {
        guard stillWanted(fileID) else {
            // Running for a download nobody has any more (cancelled while the app was closed).
            tasks.removeValue(forKey: fileID)?.cancel()
            originals.cancel(fileID: fileID)
            return
        }
        tasks[fileID]?.suspend()
        if originals.isRunning(fileID: fileID) { originals.pause(fileID: fileID) }
    }

    /// The record says what the queue says (Waiting, Paused, Waiting for a connection); a running one says it itself.
    private func showStatus(_ fileID: Int64) async {
        guard let record = app.downloads.record(fileID: fileID),
              let status = app.downloads.queue.status(fileID: fileID),
              let state = DownloadLaunch.state(for: status, record: record, reported: reported[fileID] ?? 0) else { return }
        await setState(fileID, state)
    }

    /// Pauses a download (running or waiting): it keeps what it downloaded and its place in line.
    func pause(fileID: Int64) async {
        let paused = app.downloads.changeQueue { queue -> Bool in
            guard let key = queue.key(of: fileID), let status = queue.status(of: key),
                  [.waiting, .running, .waitingForConnection].contains(status) else { return false }
            queue.pause(key)
            return true
        }
        guard paused else { return }
        halt(fileID)
        await showStatus(fileID)
        pump()
    }

    /// Back in line, in its place; it carries on where it stopped when its turn comes.
    func resume(fileID: Int64) async {
        app.downloads.changeQueue { queue in queue.key(of: fileID).map { queue.resume($0) } }
        await showStatus(fileID)
        pump()
    }

    /// Something to pause / resume on the Downloads page ("Pause All" / "Resume All").
    var canPauseAll: Bool {
        app.downloads.queue.items.contains { [.waiting, .running, .waitingForConnection].contains($0.status) }
    }

    var canResumeAll: Bool { app.downloads.queue.items.contains { $0.status == .paused } }

    func pauseAll() async {
        let ids = app.downloads.changeQueue { queue in
            let ids = queue.items.filter { [.waiting, .running, .waitingForConnection].contains($0.status) }.map(\.fileID)
            queue.pauseAll()
            return ids
        }
        for id in ids {
            halt(id)
            await showStatus(id)
        }
        pump()
    }

    func resumeAll() async {
        let ids = app.downloads.changeQueue { queue in
            let ids = queue.items.filter { $0.status == .paused }.map(\.fileID)
            queue.resumeAll()
            return ids
        }
        for id in ids { await showStatus(id) }
        pump()
    }

    /// Waiting for a connection, tapped: try again now (when the device is online).
    private func retryNow(fileID: Int64) async {
        app.downloads.changeQueue { queue in queue.key(of: fileID).map { queue.retry($0) } }
        await showStatus(fileID)
        pump()
    }

    /// Running downloads wait for the connection when it goes (stopped where they got to), and carry on by themselves
    /// when it's back.
    private func connectionChanged(online: Bool) {
        let affected = app.downloads.queue.items.map(\.fileID)
        app.downloads.changeQueue { $0.connectionChanged(online: online) }
        pump()
        Task { for id in affected { await showStatus(id) } }
    }

    // MARK: Setting up

    /// Downloads a record's file, the way the player would play it: Apple's stream, else the original file
    /// (iPhone, iPad) or put.io's MP4 (Mac). A paused original file carries on from what it kept.
    private func run(_ entry: LibraryEntry) async {
        let fileID = entry.id
        if attempts[fileID] == nil { attempts[fileID] = Attempt(entry: entry) }
        if let next = nextRoutes.removeValue(forKey: fileID) {
            // A way after a failed one: if it's paused (or offline) before it starts, it stays the way to go.
            await go(next, entry, keeping: true)
            return
        }
        let route: DownloadRoute = if OriginalFileDownloader.hasResumeData(fileID) {
            .original
        } else {
            await BuiltInPlayer.plan(fileID: fileID, app: app).downloadRoute()
        }
        await go(route, entry)
    }

    /// Tries `first`, then whatever comes after it until something is downloading or nothing is left. Stopped on
    /// the way (paused, offline) after a failed way (`keeping`, or any step past the first), the way it got to is
    /// kept for when it carries on, so a failed way isn't tried again.
    private func go(_ first: DownloadRoute, _ entry: LibraryEntry, keeping: Bool = false) async {
        let fileID = entry.id
        var route: DownloadRoute? = first
        var keep = keeping
        /// Stopped before `step` started: it's where to carry on.
        func stop(at step: DownloadRoute) {
            if keep, stillWanted(fileID) { nextRoutes[fileID] = step }
        }
        while let step = route {
            guard mayGo(fileID) else { return stop(at: step) }
            switch step {
            case .original:
                await startOriginal(entry)
                if !mayGo(fileID), !originals.isRunning(fileID: fileID) { stop(at: .original) }
                return
            case .convert:
                // put.io converts it to MP4 (as the Mac player has it do), then its stream, now from the MP4, downloads
                // like any other. put.io's client has no download link for the MP4 itself.
                await setState(fileID, .converting)
                let ok = await app.conversions.makePlayable(fileID: fileID)
                attempts[fileID, default: Attempt(entry: entry)].converted = true
                route = ok ? .stream : next(after: .convert, fileID: fileID)
                keep = true
                if ok, mayGo(fileID) { await setState(fileID, .preparing) }
            case .stream:
                switch await startStream(entry) {
                case .started: return
                case .stopped: return stop(at: .stream)
                case .unplayable:
                    route = next(after: .stream, fileID: fileID)
                    keep = true
                }
            }
        }
        await fail(fileID, .other)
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
        // A new download from the start: what an earlier try of it wrote goes.
        discardPartial(fileID: entry.id)
        reported[entry.id] = nil
        let asset = AVURLAsset(url: putio.hlsURL(fileID: entry.id, subtitles: false))
        let playable = await Self.within(seconds: 20, { try? await asset.load(.isPlayable) }) ?? false
        guard mayGo(entry.id) else { return .stopped }
        guard playable else { return .unplayable }
        let configuration = AVAssetDownloadConfiguration(asset: asset, title: entry.displayTitle)
        // put.io can be slow to answer for a video it's still preparing: don't wait on it forever.
        if let selections = await Self.within(seconds: 20, { UncheckedBox(try? await asset.load(.allMediaSelections)) })?.value
            ?? nil {
            configuration.primaryContentConfiguration.mediaSelections = selections
        }
        guard mayGo(entry.id) else { return .stopped }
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
        // Cancelled, paused or offline during the last wait: the task was made but never started.
        guard mayGo(entry.id) else {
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
    /// It stops where it got to when paused (or offline) and carries on from there. `-demoStreamFails` makes it fail
    /// part-way, like a stream put.io can't serve; `-demoSlowDownloads` makes it take about a minute.
    private func startDemoStream(fileID: Int64) {
        let run = UUID()
        demoRuns[fileID] = run
        let (step, delay) = DemoMode.slowDownloads ? (0.02, Duration.seconds(1)) : (0.3, Duration.milliseconds(600))
        Task {
            while true {
                try? await Task.sleep(for: delay)
                guard demoRuns[fileID] == run, mayGo(fileID) else { return }
                let progress = (demoProgress[fileID] ?? 0) + step
                if DemoMode.streamFails, progress >= 0.8 {
                    demoRuns[fileID] = nil
                    demoProgress[fileID] = nil
                    await streamFailed(fileID: fileID, error: URLError(.cannotParseResponse))
                    return
                }
                guard progress < 1 else { break }
                demoProgress[fileID] = progress
                report(fileID: fileID, progress)
            }
            demoRuns[fileID] = nil
            demoProgress[fileID] = nil
            finished(fileID: fileID, stored: "Library/demo-\(fileID).movpkg")
        }
    }
    #endif

    /// Downloads the original file from put.io (its download link) in the background, from where a pause left it.
    private func startOriginal(_ entry: LibraryEntry) async {
        // Signed out of put.io meanwhile: nothing to download from (it mustn't keep its place running).
        guard let putio = app.putio else { return await fail(entry.id, .other) }
        let url: URL
        do {
            url = try await putio.originalURL(fileID: entry.id)
        } catch {
            guard mayGo(entry.id) else { return }
            await stopped(fileID: entry.id, DownloadProblemMapper.failure(for: error))
            return
        }
        // A pause of it may still be writing what it kept.
        await originals.settle(fileID: entry.id)
        // Cancelled, paused or offline while it was asked for the link.
        guard mayGo(entry.id) else { return }
        originals.start(fileID: entry.id, url: url, fileName: entry.file.name, expectedBytes: entry.file.size)
    }

    // MARK: Endings

    private func setState(_ fileID: Int64, _ state: DownloadState) async {
        await app.downloads.update(fileID: fileID) { $0.state = state }
    }

    private func finished(fileID: Int64, stored: String) {
        attempts[fileID] = nil
        nextRoutes[fileID] = nil
        // Cancelled just before it arrived: nothing lists it, so it goes.
        guard stillWanted(fileID) else {
            deleteStored(stored)
            return
        }
        landing.insert(stored)
        app.downloads.changeQueue { $0.remove(fileID: fileID) }
        _ = Task {
            await app.downloads.update(fileID: fileID) {
                $0.state = .done(relativePath: stored)
                $0.partialPath = nil
            }
            landing.remove(stored)
            // Subtitles aren't muxed into the copy: the profile's languages are saved next to it so the app's own
            // subtitles menu works offline too.
            await app.saveOfflineSubtitles(fileID: fileID)
        }
        pump()
    }

    /// A download stopped for a reason that isn't worth another way of downloading: say why (never a raw error).
    /// A paused download isn't stopped by anything but Resume or Cancel.
    private func stopped(fileID: Int64, _ failure: DownloadFailure) async {
        guard app.downloads.queue.status(fileID: fileID) != .paused else { return }
        switch failure {
        case .cancelled:
            // Not a pause (above) nor the app's cancel (the record is gone): put.io's request was stopped. Holding its
            // running place with nothing running would stall the queue.
            if app.downloads.queue.status(fileID: fileID) == .running { await fail(fileID, .other) }
        case .connectionLost:
            let after = app.downloads.changeQueue { queue in queue.key(of: fileID).map { queue.connectionLost($0) } }
            switch after ?? .waitForConnection {
            case .waitForConnection:
                await setState(fileID, .waitingForConnection)
            case let .retry(seconds):
                await setState(fileID, .waitingForConnection)
                // Online all along (put.io refused or timed out): try again in a little while.
                Task {
                    try? await Task.sleep(for: .seconds(seconds))
                    await self.retryNow(fileID: fileID)
                }
            case .giveUp:
                attempts[fileID] = nil
                nextRoutes[fileID] = nil
                await setState(fileID, .failed(.other))
            }
            pump()
        case let .problem(problem):
            await fail(fileID, problem)
        }
    }

    /// It can't be downloaded: it leaves the queue (tap to try again) and the next one starts.
    private func fail(_ fileID: Int64, _ problem: DownloadProblem) async {
        attempts[fileID] = nil
        nextRoutes[fileID] = nil
        app.downloads.changeQueue { $0.remove(fileID: fileID) }
        await setState(fileID, .failed(problem))
        pump()
    }

    /// Apple's stream download failed: what it wrote goes, then the next way of downloading the file (the original
    /// file, or put.io's MP4 on the Mac), in the download's place in the queue: at once if it's running, else when
    /// its turn comes. No space, no connection or a file put.io no longer has: no other way helps.
    private func streamFailed(fileID: Int64, error: Error) async {
        guard let record = app.downloads.record(fileID: fileID) else { return }
        if case .done = record.state { return }
        let failure = DownloadProblemMapper.failure(for: error)
        if failure == .cancelled {
            // Not the app's cancel (that removes the record) nor a pause (that suspends): the system stopped it, as
            // when the app is closed from the app switcher. It starts again if it's still its turn.
            if ready, mayGo(fileID), !isBusy(fileID) { launch(fileID) }
            return
        }
        discardPartial(fileID: fileID)
        guard failure == .problem(.other) else {
            await stopped(fileID: fileID, failure)
            return
        }
        guard let route = next(after: .stream, fileID: fileID) else {
            await fail(fileID, .other)
            return
        }
        nextRoutes[fileID] = route
        switch app.downloads.queue.status(fileID: fileID) {
        case .running?:
            // Before the launch restore, the saved queue starts it in its turn.
            if ready { launch(fileID) }
        case nil:
            // Not in the queue (a task from before there was one): it joins it.
            app.downloads.changeQueue { $0.enqueue(record.key, fileID: fileID) }
            await setState(fileID, .queued)
            pump()
        default:
            break
        }
    }

    private func originalFailed(fileID: Int64, _ failure: DownloadFailure) {
        guard stillWanted(fileID) else { return }
        _ = Task { await stopped(fileID: fileID, failure) }
    }

    /// The system stopped an original-file download (the app was closed), keeping what came: it carries on from
    /// there if it's still its turn (else when its turn comes).
    private func originalInterrupted(fileID: Int64) {
        guard ready, mayGo(fileID), !isBusy(fileID) else { return }
        launch(fileID)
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
        nextRoutes[fileID] = nil
        fresh.remove(fileID)
        originals.cancel(fileID: fileID)
        #if targetEnvironment(simulator)
        demoRuns[fileID] = nil
        demoProgress[fileID] = nil
        #endif
        // Taken before the wait, so the task's own completion (which can land meanwhile) doesn't take it first.
        let partial = locations.removeValue(forKey: fileID) ?? app.downloads.record(fileID: fileID)?.partialPath
        await remove(fileID: fileID)
        // A cancelled HLS download leaves what it had written; nothing lists it any more, so it goes now.
        if let partial { deleteStored(partial) }
        pump()
    }

    /// Deletes the offline copy (the put.io file is untouched).
    func remove(fileID: Int64) async {
        if let url = localURL(fileID: fileID) { try? FileManager.default.removeItem(at: url) }
        app.removeOfflineSubtitles(fileID: fileID)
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

    private func deleteStored(_ stored: String) { DownloadHousekeeping.deleteStored(stored) }

    /// What to say when a download didn't start because the title is already here or on its way.
    static func alreadyMessage(_ holder: DownloadRecord) -> String {
        if case .done = holder.state { return "Already on this device" }
        return "Already downloading"
    }

    /// What a download's status line says. put.io's conversion is "for Mac" only on the Mac.
    static func label(_ state: DownloadState) -> String {
        #if targetEnvironment(macCatalyst)
        state.phase.label(onMac: true)
        #else
        state.phase.label(onMac: false)
        #endif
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
        // Demo downloads have no file: a made-up size, so the screens show one.
        if DemoMode.isEnabled, case let .done(stored)? = app.downloads.record(fileID: fileID)?.state, !stored.hasPrefix("Library/Originals/") {
            return DemoMode.seededDownloadSize
        }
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
        return DownloadHousekeeping.existing(stored: stored)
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
            // An older task of this file ending late (a newer one carries on): nothing of it counts.
            if let current = self.tasks[id], current !== task { return }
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

    /// Every event of a background wake-up is in (finished downloads recorded): the system can suspend the app again.
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let identifier = session.configuration.identifier
        MainActor.assumeIsolated {
            Task {
                await self.app.downloads.flush()
                BackgroundSessionEvents.finish(identifier)
            }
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
