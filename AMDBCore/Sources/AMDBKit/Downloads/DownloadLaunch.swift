import Foundation

/// At launch, the saved queue against what the system kept: which re-attached download tasks carry on, which stop
/// where they got to, which belong to no download any more, and what each download's record should say.
public enum DownloadLaunch {
    public struct Plan: Equatable, Sendable {
        /// Stream tasks to resume (kept running: some were suspended when the app closed).
        public var resume: Set<Int64> = []
        /// Tasks to stop, keeping what they downloaded (paused, past the limit, offline).
        public var halt: Set<Int64> = []
        /// Tasks of downloads that are gone: cancelled.
        public var cancel: Set<Int64> = []
        /// Records whose state changes.
        public var states: [Int64: DownloadState] = [:]
    }

    /// Reconciles `queue` with `records` (`DownloadQueue.reconcile`), puts what was running back in line
    /// (`restore(online:)`), keeps re-attached tasks running while there's room (`adoptRunning`), and says what to do.
    /// - Parameters:
    ///   - streamTasks / originalTasks: files with a download task the system still has.
    ///   - reported: the highest progress reported per file this session.
    public static func plan(queue: inout DownloadQueue, records: [DownloadRecord], streamTasks: Set<Int64>,
                            originalTasks: Set<Int64>, online: Bool, reported: [Int64: Double]) -> Plan {
        queue.reconcile(with: records)
        queue.restore(online: online)
        let stop = queue.adoptRunning(streamTasks.union(originalTasks))
        let byFile = Dictionary(records.map { ($0.fileID, $0) }, uniquingKeysWith: { first, _ in first })
        var plan = Plan()
        plan.cancel = stop.filter { byFile[$0] == nil }
        plan.halt = stop.subtracting(plan.cancel)
        for item in queue.items {
            guard let record = byFile[item.fileID] else { continue }
            let progress = max(record.state.progressSoFar, reported[item.fileID] ?? 0)
            let state: DownloadState?
            if item.status == .running {
                // Adopted: it downloads now, whatever it said when the app closed ("Waiting for a connection").
                state = .downloading(progress: progress)
            } else {
                state = Self.state(for: item.status, record: record, reported: reported[item.fileID] ?? 0)
            }
            if let state, state != record.state { plan.states[item.fileID] = state }
        }
        plan.resume = streamTasks.filter { queue.status(fileID: $0) == .running }
        return plan
    }

    /// What a download's record says for its place in the queue (nil: it says it itself, or already says it).
    /// Running downloads report their own progress.
    public static func state(for status: DownloadQueue.Status, record: DownloadRecord, reported: Double = 0) -> DownloadState? {
        let state: DownloadState? = switch status {
        case .waiting: .queued
        case .waitingForConnection: .waitingForConnection
        case .paused: .paused(progress: max(record.state.progressSoFar, reported))
        case .running, .done: nil
        }
        return state == record.state ? nil : state
    }
}

extension DownloadState {
    /// How far it got (0 when it hadn't started).
    public var progressSoFar: Double {
        switch self {
        case let .downloading(progress), let .paused(progress): progress
        default: 0
        }
    }
}
