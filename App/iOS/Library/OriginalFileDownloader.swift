import AMDBCore
import AMDBKit
import Foundation

/// Offline copies of the ORIGINAL file, for videos Apple's player can't play: they play in the built-in player, so
/// put.io doesn't have to convert them first. A background download (it carries on while the app is closed) with
/// progress, and when it stops it resumes from where it got to.
@MainActor
final class OriginalFileDownloader: NSObject, URLSessionDownloadDelegate {
    private let app: AppModel
    private let identifier: String
    private var session: URLSession?
    private var tasks: [Int64: URLSessionDownloadTask] = [:]
    /// Highest progress reported per download, so the bar never moves backwards.
    private var reported: [Int64: Double] = [:]
    /// Downloads that arrived but couldn't be kept (no space to move them): reported when their task completes.
    private var keepFailures: [Int64: DownloadProblem] = [:]
    /// Tasks being paused (by `taskIdentifier`): their cancel, which produces the resume data, isn't a failure.
    private var pausing: Set<Int> = []
    /// Pauses still writing their resume data, so a quick Resume carries on from it.
    private var pauses: [Int64: Task<Void, Never>] = [:]
    /// A download finished: where it is now (`DownloadPaths.stored`).
    var onFinished: ((Int64, String) -> Void)?
    /// A download stopped (never for a cancel or pause the app asked for).
    var onFailed: ((Int64, DownloadFailure) -> Void)?
    /// The system stopped a download (the app was closed), keeping what came: it can carry on from there.
    var onInterrupted: ((Int64) -> Void)?

    init(app: AppModel, identifier: String) {
        self.app = app
        self.identifier = identifier
        super.init()
    }

    /// Where finished originals (and the resume data of stopped ones) are kept.
    nonisolated static var folder: URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Originals", isDirectory: true)
    }

    func isRunning(fileID: Int64) -> Bool { tasks[fileID] != nil }
    var runningIDs: Set<Int64> { Set(tasks.keys) }

    private func ensureSession() -> URLSession {
        if let session { return session }
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.sessionSendsLaunchEvents = true
        let made = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
        session = made
        return made
    }

    /// The system woke the app for this session's events: the session has to exist for them to be delivered.
    func wake() { _ = ensureSession() }

    /// Re-attaches to downloads that continued while the app was closed.
    func restore() async {
        let running = await ensureSession().allTasks
        for case let task as URLSessionDownloadTask in running {
            if let id = Self.fileID(of: task) { tasks[id] = task }
        }
    }

    /// Downloads `url` (put.io's link to the original file) for `fileID`. Picks up a stopped download where it was.
    func start(fileID: Int64, url: URL, fileName: String, expectedBytes: Int64?) {
        guard tasks[fileID] == nil else { return }
        let ext = (fileName as NSString).pathExtension.lowercased()
        let resumeURL = Self.resumeDataURL(fileID)
        let task: URLSessionDownloadTask
        if let data = try? Data(contentsOf: resumeURL) {
            task = ensureSession().downloadTask(withResumeData: data)
            // Used once: if it no longer works (the link expired), the next try starts over with a fresh link.
            try? FileManager.default.removeItem(at: resumeURL)
        } else {
            task = ensureSession().downloadTask(with: url)
        }
        task.taskDescription = "\(fileID)|\(ext.isEmpty ? "video" : ext)"
        if let expectedBytes, expectedBytes > 0 { task.countOfBytesClientExpectsToReceive = expectedBytes }
        tasks[fileID] = task
        task.resume()
    }

    func cancel(fileID: Int64) {
        tasks[fileID]?.cancel()
        tasks[fileID] = nil
        reported[fileID] = nil
        try? FileManager.default.removeItem(at: Self.resumeDataURL(fileID))
    }

    /// Stops a download, keeping what came (its resume data) so `start` carries on from there.
    func pause(fileID: Int64) {
        guard let task = tasks.removeValue(forKey: fileID) else { return }
        pausing.insert(task.taskIdentifier)
        let earlier = pauses[fileID]
        pauses[fileID] = Task {
            await earlier?.value
            if let data = await task.cancelByProducingResumeData() { Self.writeResumeData(data, fileID: fileID) }
        }
    }

    /// Waits for a pause of `fileID` to finish writing its resume data.
    func settle(fileID: Int64) async {
        await pauses[fileID]?.value
        pauses[fileID] = nil
    }

    /// A paused or stopped download that can carry on where it got to.
    nonisolated static func hasResumeData(_ fileID: Int64) -> Bool {
        FileManager.default.fileExists(atPath: resumeDataURL(fileID).path)
    }

    nonisolated private static func writeResumeData(_ data: Data, fileID: Int64) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: resumeDataURL(fileID))
    }

    nonisolated static func resumeDataURL(_ fileID: Int64) -> URL { folder.appendingPathComponent("\(fileID).resume") }

    /// What a stopped download kept to carry on from (nothing to carry on any more).
    static func removeResumeData(_ fileID: Int64) { try? FileManager.default.removeItem(at: resumeDataURL(fileID)) }

    nonisolated static func fileID(of task: URLSessionTask) -> Int64? {
        task.taskDescription?.split(separator: "|").first.flatMap { Int64($0) }
    }

    // MARK: URLSessionDownloadDelegate (delivered on the main queue)

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                                totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let id = Self.fileID(of: downloadTask) else { return }
        let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : downloadTask.countOfBytesClientExpectsToReceive
        guard expected > 0 else { return }
        let value = min(1, Double(totalBytesWritten) / Double(expected))
        MainActor.assumeIsolated { self.report(fileID: id, value) }
    }

    /// The file has to be moved before this returns (the system deletes it right after).
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = Self.fileID(of: downloadTask) else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { return }
        let ext = downloadTask.taskDescription?.split(separator: "|").dropFirst().first.map(String.init) ?? "video"
        var destination = Self.folder.appendingPathComponent("\(id).\(ext)")
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: Self.folder, withIntermediateDirectories: true)
            if manager.fileExists(atPath: destination.path) { try manager.removeItem(at: destination) }
            try manager.moveItem(at: location, to: destination)
            // A copy of what's in put.io: not worth backing up.
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? destination.setResourceValues(values)
        } catch {
            let problem: DownloadProblem = if case let .problem(problem) = DownloadProblemMapper.failure(for: error) { problem } else { .other }
            MainActor.assumeIsolated { self.keepFailures[id] = problem }
            return
        }
        let stored = DownloadPaths.stored(location: destination.path, home: NSHomeDirectory())
        MainActor.assumeIsolated { self.onFinished?(id, stored) }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let id = Self.fileID(of: task) else { return }
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 200
        let nsError = error.map { $0 as NSError }
        let resumeData = nsError?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        // Cancelled with something to carry on from, and not by the app: the system stopped it (the app was closed).
        let interrupted = nsError?.code == NSURLErrorCancelled && resumeData != nil
        let failure: DownloadFailure? = if let error {
            DownloadProblemMapper.failure(for: error)
        } else if !(200..<300).contains(status) {
            // put.io's link didn't work: 404 / 410 for a file it no longer has.
            DownloadProblemMapper.failure(for: AppError.http(service: "putio", status: status))
        } else {
            nil
        }
        MainActor.assumeIsolated {
            // An older task of this file ending late (a newer one carries on): nothing of it counts.
            if let current = self.tasks[id], current !== task { return }
            // Stopped part-way (network gone, paused, app closed by the system): keep what came, to carry on from there.
            if let resumeData { Self.writeResumeData(resumeData, fileID: id) }
            self.tasks[id] = nil
            let kept = self.keepFailures.removeValue(forKey: id)
            if self.pausing.remove(task.taskIdentifier) != nil, kept == nil { return }
            self.reported[id] = nil
            if interrupted, kept == nil {
                self.onInterrupted?(id)
                return
            }
            guard let failure = kept.map(DownloadFailure.problem) ?? failure, failure != .cancelled else { return }
            // Nothing to carry on from for a file put.io no longer has, or that doesn't fit.
            if case let .problem(problem) = failure, problem != .other { Self.removeResumeData(id) }
            self.onFailed?(id, failure)
        }
    }

    /// Every event of a background wake-up is in: the system can suspend the app again.
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let identifier = session.configuration.identifier
        MainActor.assumeIsolated {
            Task {
                await self.app.downloads.flush()
                BackgroundSessionEvents.finish(identifier)
            }
        }
    }

    private func report(fileID: Int64, _ value: Double) {
        guard value.isFinite, value > (reported[fileID] ?? 0) + 0.002 || value >= 1 else { return }
        reported[fileID] = min(value, 1)
        Task { await app.downloads.progress(fileID: fileID, min(value, 1)) }
    }
}
