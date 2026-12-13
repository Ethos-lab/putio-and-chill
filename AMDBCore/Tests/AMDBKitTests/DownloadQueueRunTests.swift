import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

// Build 61, Task 3: the queue drives the downloader (3 at a time, pause / resume, the connection, relaunch).

private func record(_ id: Int64, tmdb: Int? = nil, _ state: DownloadState, partial: String? = nil) -> DownloadRecord {
    DownloadRecord(fileID: id, title: "T\(id)", posterPath: nil, tmdbID: tmdb ?? Int(id), kind: .movie, season: nil,
                   episode: nil, state: state, partialPath: partial)
}

private func key(_ id: Int64) -> DownloadKey { .movie(tmdb: Int(id)) }

@Suite struct DownloadQueueConnectionTests {
    private func running(_ n: Int) -> DownloadQueue {
        var q = DownloadQueue()
        for id in 1...Int64(n) { q.enqueue(key(id), fileID: id) }
        for k in q.toStart() { q.started(k) }
        return q
    }

    /// Offline: it waits for the connection monitor, no timer.
    @Test func offlineWaitsForTheConnection() {
        var q = running(1)
        q.connectionChanged(online: false)
        #expect(q.connectionLost(key(1)) == .waitForConnection)
        #expect(q.status(of: key(1)) == .waitingForConnection)
    }

    /// Online but put.io refused or timed out: "Waiting for a connection", tried again after a short wait, a few
    /// times, then it gives up (the caller says "Couldn't download").
    @Test func onlineRefusalIsRetriedThenGivesUp() {
        var q = running(2)
        var delays: [Double] = []
        for _ in DownloadQueue.connectionRetryDelays {
            guard case let .retry(after) = q.connectionLost(key(1)) else {
                Issue.record("expected a retry")
                return
            }
            delays.append(after)
            #expect(q.status(of: key(1)) == .waitingForConnection)
            q.retry(key(1))
            #expect(q.status(of: key(1)) == .waiting)
            #expect(q.toStart() == [key(1)])
            q.started(key(1))
        }
        #expect(delays == DownloadQueue.connectionRetryDelays)
        #expect(delays == delays.sorted())
        #expect(q.connectionLost(key(1)) == .giveUp)
        #expect(q.status(of: key(1)) == nil)
        #expect(q.status(of: key(2)) == .running)
    }

    @Test func retryDoesNothingOfflineOrForOthers() {
        var q = running(2)
        _ = q.connectionLost(key(1))
        q.connectionChanged(online: false)
        q.retry(key(1))
        #expect(q.status(of: key(1)) == .waitingForConnection)
        q.retry(key(2))
        #expect(q.status(of: key(2)) == .waitingForConnection)   // went waiting with the connection
        q.pause(key(2))
        q.retry(key(2))
        #expect(q.status(of: key(2)) == .paused)
    }

    /// The connection really went and came back: the count of tries starts over.
    @Test func aRealReconnectStartsTheTriesOver() {
        var q = running(1)
        _ = q.connectionLost(key(1))
        _ = q.connectionLost(key(1))
        q.connectionChanged(online: false)
        q.connectionChanged(online: true)
        #expect(q.status(of: key(1)) == .waiting)
        q.started(key(1))
        #expect(q.connectionLost(key(1)) == .retry(after: DownloadQueue.connectionRetryDelays[0]))
    }

    @Test func triesSurviveSaving() throws {
        var q = running(1)
        _ = q.connectionLost(key(1))
        let back = try JSONDecoder().decode(DownloadQueue.self, from: JSONEncoder().encode(q))
        #expect(back == q)
    }
}

@Suite struct DownloadQueueRelaunchTests {
    /// The saved queue against the records: items whose record went (or finished, failed, was removed) go; downloads
    /// on their way that the queue doesn't have (saved by build 60, before there was a queue) join, oldest first.
    @Test func reconcileWithTheRecords() {
        var q = DownloadQueue()
        q.enqueue(key(1), fileID: 1)
        q.enqueue(key(2), fileID: 2)
        q.enqueue(key(3), fileID: 3)
        q.enqueue(key(4), fileID: 4)
        // Records are newest first.
        let records = [
            record(9, .paused(progress: 0.3)),
            record(8, .downloading(progress: 0.1)),
            record(4, .failed(.other)),
            record(3, .done(relativePath: "x")),
            record(2, .queued),
            record(1, .waitingForConnection),
            record(7, .removed),
        ]
        q.reconcile(with: records)
        #expect(q.items.map(\.fileID) == [1, 2, 8, 9])
        #expect(q.status(of: key(9)) == .paused)
        #expect(q.status(of: key(8)) == .waiting)
    }

    @Test func aPausedRecordIsPausedInTheQueue() {
        var q = DownloadQueue()
        q.enqueue(key(1), fileID: 1)
        q.reconcile(with: [record(1, .paused(progress: 0.5))])
        #expect(q.status(of: key(1)) == .paused)
    }

    /// At launch the system may still be running some downloads (background session): they keep running, first in line
    /// first, while there's room; paused ones and those past the limit are stopped.
    @Test func adoptRunningKeepsWhatFitsAndStopsTheRest() {
        var q = DownloadQueue()
        for id in Int64(1)...5 { q.enqueue(key(id), fileID: id) }
        q.pause(key(2))
        q.restore(online: true)
        let stop = q.adoptRunning([2, 3, 4, 5])
        #expect(q.status(of: key(3)) == .running)
        #expect(q.status(of: key(4)) == .running)
        #expect(q.status(of: key(5)) == .running)
        #expect(stop == [2])
        // Item 1 is first in line but its task is gone: it waits for the next free place.
        #expect(q.toStart().isEmpty)
        q.finished(key(3), phase: .done)
        q.remove(key(3))
        #expect(q.toStart() == [key(1)])
    }

    @Test func adoptRunningOverTheLimitStopsTheLaterOnes() {
        var q = DownloadQueue()
        for id in Int64(1)...5 { q.enqueue(key(id), fileID: id) }
        q.restore(online: true)
        #expect(q.adoptRunning([1, 2, 3, 4, 5]) == [4, 5])
        #expect(q.items.filter { $0.status == .running }.map(\.fileID) == [1, 2, 3])
    }

    @Test func adoptRunningOfflineStopsAll() {
        var q = DownloadQueue()
        q.enqueue(key(1), fileID: 1)
        q.restore(online: false)
        #expect(q.adoptRunning([1, 6]) == [1, 6])
        // Never started: it waits its turn (nothing starts while offline).
        #expect(q.status(of: key(1)) == .waiting)
        #expect(q.toStart().isEmpty)
    }

    @Test func lookupsAndRemovalByFile() {
        var q = DownloadQueue()
        q.enqueue(key(1), fileID: 10)
        #expect(q.key(of: 10) == key(1))
        #expect(q.status(fileID: 10) == .waiting)
        #expect(q.key(of: 11) == nil)
        q.remove(fileID: 10)
        #expect(q.items.isEmpty)
    }
}

@Suite struct DownloadStatePauseTests {
    @Test func newStatesRoundTripAndSay() throws {
        for state in [DownloadState.preparing, .paused(progress: 0.4)] {
            #expect(try JSONDecoder().decode(DownloadState.self, from: JSONEncoder().encode(state)) == state)
        }
        #expect(DownloadState.preparing.phase.label == "Preparing…")
        #expect(DownloadState.paused(progress: 0.4).phase.label == "Paused")
        #expect(DownloadState.queued.phase.label == "Waiting")
        #expect(DownloadState.paused(progress: 0).holdsTitle)
        #expect(DownloadState.paused(progress: 0).isActive)
        #expect(DownloadState.preparing.isActive)
    }
}

@MainActor
@Suite struct DownloadsIndexQueueTests {
    @Test func theQueueIsSavedWithTheRecords() async {
        let store = LocalStore(fileURL: nil)
        let downloads = DownloadsIndex(store: store)
        await downloads.load()
        await downloads.upsert(record(1, .queued))
        await downloads.upsert(record(2, .queued))
        downloads.changeQueue { q in
            q.enqueue(key(1), fileID: 1)
            q.enqueue(key(2), fileID: 2)
            q.pause(key(2))
        }
        await downloads.flush()
        let reloaded = DownloadsIndex(store: store)
        await reloaded.load()
        #expect(reloaded.queue.items.map(\.fileID) == [1, 2])
        #expect(reloaded.queue.status(of: key(2)) == .paused)
    }

    /// Records from build 60 (no queue saved): the downloads on their way join the queue, oldest first.
    @Test func olderSavesGetAQueue() async {
        let store = LocalStore(fileURL: nil)
        await store.update {
            $0.downloads = [record(5, .downloading(progress: 0.2)), record(4, .queued), record(3, .done(relativePath: "x"))]
        }
        let downloads = DownloadsIndex(store: store)
        await downloads.load()
        #expect(downloads.queue.items.map(\.fileID) == [4, 5])
    }

    @Test func removingADownloadTakesItOutOfTheQueue() async {
        let downloads = DownloadsIndex(store: LocalStore(fileURL: nil))
        await downloads.upsert(record(1, .queued))
        downloads.changeQueue { $0.enqueue(key(1), fileID: 1) }
        await downloads.remove(fileID: 1)
        #expect(downloads.queue.items.isEmpty)
    }

    /// A late progress report never turns a paused download (or one waiting for the connection) back into a running one.
    @Test func lateProgressLeavesPausedAlone() async {
        let downloads = DownloadsIndex(store: LocalStore(fileURL: nil))
        await downloads.upsert(record(1, .paused(progress: 0.3)))
        await downloads.upsert(record(2, .waitingForConnection))
        await downloads.upsert(record(3, .preparing))
        await downloads.progress(fileID: 1, 0.35)
        await downloads.progress(fileID: 2, 0.35)
        await downloads.progress(fileID: 3, 0.1)
        #expect(downloads.record(fileID: 1)?.state == .paused(progress: 0.3))
        #expect(downloads.record(fileID: 2)?.state == .waitingForConnection)
        #expect(downloads.record(fileID: 3)?.state == .downloading(progress: 0.1))
    }

    @Test func loadingTwiceKeepsWhatChangedMeanwhile() async {
        let downloads = DownloadsIndex(store: LocalStore(fileURL: nil))
        await downloads.load()
        #expect(downloads.isLoaded)
        await downloads.upsert(record(1, .queued))
        await downloads.load()
        #expect(downloads.records.map(\.fileID) == [1])
    }
}

@Suite struct DownloadSweepDoubtTests {
    /// (Task 2 review) A download started by build 60 that finished while the app was closed reports only after the
    /// launch sweep, and nothing says where it wrote: while any download on its way has no running task and no known
    /// place, no stream package can be told apart from its, so none goes.
    @Test func anInterruptedDownloadWithoutAPlaceKeepsEveryPackage() {
        let interrupted = record(1, .downloading(progress: 0.6))
        #expect(DownloadSweep.streamPlaceUnknown(records: [interrupted], liveStreamIDs: [], streamLocations: [:], liveIDs: []))
        let found = ["Library/com.apple.UserManagedAssets.X1/Old_1.movpkg"]
        let unknown = DownloadSweep.streamPlaceUnknown(records: [interrupted], liveStreamIDs: [], streamLocations: [:], liveIDs: [])
        #expect(DownloadSweep.orphans(found: found, records: [interrupted], running: [], liveFileIDs: [],
                                      unknownLiveStreams: unknown, home: "/h").isEmpty)
    }

    @Test func knownPlacesAndFinishedOnesDoNotCount() {
        // It knows where it writes.
        #expect(!DownloadSweep.streamPlaceUnknown(records: [record(1, .downloading(progress: 0.6), partial: "Library/a.movpkg")],
                                                  liveStreamIDs: [], streamLocations: [:], liveIDs: []))
        // Finished, failed or removed: not on its way.
        #expect(!DownloadSweep.streamPlaceUnknown(records: [record(1, .done(relativePath: "x")), record(2, .failed(.other)),
                                                            record(3, .removed)],
                                                  liveStreamIDs: [], streamLocations: [:], liveIDs: []))
        // An original file downloading now (its task is live, it writes in Originals).
        #expect(!DownloadSweep.streamPlaceUnknown(records: [record(1, .downloading(progress: 0.2))],
                                                  liveStreamIDs: [], streamLocations: [:], liveIDs: [1]))
        // A stream task running now whose place came this session.
        #expect(!DownloadSweep.streamPlaceUnknown(records: [record(1, .downloading(progress: 0.2))],
                                                  liveStreamIDs: [1], streamLocations: [1: "Library/b.movpkg"], liveIDs: [1]))
    }

    @Test func aRunningStreamWithoutAPlaceStillCounts() {
        #expect(DownloadSweep.streamPlaceUnknown(records: [], liveStreamIDs: [5], streamLocations: [:], liveIDs: [5]))
        #expect(DownloadSweep.streamPlaceUnknown(records: [record(5, .downloading(progress: 0.2))], liveStreamIDs: [5],
                                                 streamLocations: [:], liveIDs: [5]))
    }
}

// MARK: Review fixes

@Suite struct DownloadLaunchPlanTests {
    /// (Review, Important 1) Closed while offline: the record says "Waiting for a connection" and the task was
    /// suspended. Relaunched online, the task is adopted and resumed, so its record says it's downloading again
    /// (progress reports never move a waiting-for-connection record).
    @Test func anAdoptedDownloadSaysItsDownloadingAgain() {
        var queue = DownloadQueue()
        queue.enqueue(key(1), fileID: 1)
        queue.started(key(1))
        queue.connectionChanged(online: false)
        let records = [record(1, .waitingForConnection)]
        let plan = DownloadLaunch.plan(queue: &queue, records: records, streamTasks: [1], originalTasks: [], online: true,
                                       reported: [1: 0.4])
        #expect(queue.status(of: key(1)) == .running)
        #expect(plan.resume == [1])
        #expect(plan.halt.isEmpty)
        #expect(plan.states == [1: .downloading(progress: 0.4)])
    }

    /// Kept running, paused, past the limit, and a task whose download is gone.
    @Test func whatEachReattachedTaskDoes() {
        var queue = DownloadQueue()
        for id in Int64(1)...5 { queue.enqueue(key(id), fileID: id) }
        queue.pause(key(2))
        let records = [
            record(5, .downloading(progress: 0.5)), record(4, .downloading(progress: 0.2)), record(3, .queued),
            record(2, .paused(progress: 0.3)), record(1, .downloading(progress: 0.1)),
        ]
        let plan = DownloadLaunch.plan(queue: &queue, records: records, streamTasks: [1, 2, 4, 5, 9], originalTasks: [3],
                                       online: true, reported: [:])
        // First in line first: 1, 3 (original) and 4 run; 5 is past the limit; 2 is paused.
        #expect(queue.items.filter { $0.status == .running }.map(\.fileID) == [1, 3, 4])
        #expect(plan.resume == [1, 4])
        #expect(plan.halt == [2, 5])
        #expect(plan.cancel == [9])
        // 5 waits ("Waiting"), 3 is downloading again (it said Waiting); 1, 2 and 4 already say the right thing.
        #expect(plan.states == [5: .queued, 3: .downloading(progress: 0)])
    }

    @Test func offlineEverythingStopsAndSaysSo() {
        var queue = DownloadQueue()
        queue.enqueue(key(1), fileID: 1)
        queue.enqueue(key(2), fileID: 2)
        queue.started(key(1))
        let records = [record(2, .queued), record(1, .downloading(progress: 0.7))]
        let plan = DownloadLaunch.plan(queue: &queue, records: records, streamTasks: [1], originalTasks: [], online: false,
                                       reported: [:])
        #expect(plan.halt == [1])
        #expect(plan.resume.isEmpty)
        #expect(plan.states == [1: .waitingForConnection])
    }

    /// Downloads build 60 left (no queue saved) join it, and nothing that finished or failed does.
    @Test func olderDownloadsJoinWithoutTasks() {
        var queue = DownloadQueue()
        let records = [record(3, .done(relativePath: "x")), record(2, .downloading(progress: 0.2)), record(1, .failed(.other))]
        let plan = DownloadLaunch.plan(queue: &queue, records: records, streamTasks: [], originalTasks: [], online: true,
                                       reported: [:])
        #expect(queue.items.map(\.fileID) == [2])
        #expect(plan.states == [2: .queued])
    }

    @Test func whatAStatusSays() {
        let r = record(1, .downloading(progress: 0.3))
        #expect(DownloadLaunch.state(for: .waiting, record: r) == .queued)
        #expect(DownloadLaunch.state(for: .paused, record: r, reported: 0.35) == .paused(progress: 0.35))
        #expect(DownloadLaunch.state(for: .waitingForConnection, record: r) == .waitingForConnection)
        #expect(DownloadLaunch.state(for: .running, record: r) == nil)
        #expect(DownloadLaunch.state(for: .waiting, record: record(1, .queued)) == nil)
    }
}

@Suite struct DownloadQueueProgressTests {
    /// (Review, Minor 2) A retried download that downloads again starts its count of refusals over.
    @Test func progressAfterARetryForgetsTheRefusals() {
        var q = DownloadQueue()
        q.enqueue(key(1), fileID: 1)
        q.started(key(1))
        _ = q.connectionLost(key(1))
        q.retry(key(1))
        q.started(key(1))
        let first = q.madeProgress(fileID: 1)
        let again = q.madeProgress(fileID: 1)
        #expect(first)
        #expect(!again)
        #expect(q.items[0].connectionTries == 0)
        #expect(q.connectionLost(key(1)) == .retry(after: DownloadQueue.connectionRetryDelays[0]))
    }
}

@MainActor
@Suite struct DownloadsIndexLoadTests {
    /// (Review, Minor 9) A download changed while the saved list is being read keeps the change, and the other saved
    /// downloads stay (also in the store).
    @Test func aChangeMadeWhileLoadingIsKept() async {
        let store = LocalStore(fileURL: nil)
        await store.update { $0.downloads = [record(2, .done(relativePath: "y")), record(1, .queued)] }
        let downloads = DownloadsIndex(store: store)
        let loading = Task { await downloads.load() }
        await Task.yield()
        await downloads.upsert(record(1, .downloading(progress: 0.5)))
        await loading.value
        #expect(downloads.record(fileID: 1)?.state == .downloading(progress: 0.5))
        #expect(downloads.record(fileID: 2) != nil)
        await downloads.flush()
        let reloaded = DownloadsIndex(store: store)
        await reloaded.load()
        #expect(reloaded.record(fileID: 1)?.state == .downloading(progress: 0.5))
        #expect(reloaded.record(fileID: 2) != nil)
    }

    /// Progress of a download, wherever it's reported from, resets its count of refusals (Minor 2).
    @Test func progressResetsTheRefusals() async {
        let downloads = DownloadsIndex(store: LocalStore(fileURL: nil))
        await downloads.upsert(record(1, .downloading(progress: 0.1)))
        downloads.changeQueue { q in
            q.enqueue(key(1), fileID: 1)
            q.started(key(1))
            _ = q.connectionLost(key(1))
            q.retry(key(1))
            q.started(key(1))
        }
        #expect(downloads.queue.items[0].connectionTries == 1)
        await downloads.progress(fileID: 1, 0.2)
        #expect(downloads.queue.items[0].connectionTries == 0)
    }

    /// The same without the explicit flush: the merge is saved by the load itself.
    @Test func theMergeIsSaved() async {
        let store = LocalStore(fileURL: nil)
        await store.update { $0.downloads = [record(2, .done(relativePath: "y"))] }
        let downloads = DownloadsIndex(store: store)
        let loading = Task { await downloads.load() }
        await Task.yield()
        await downloads.upsert(record(1, .queued))
        await loading.value
        #expect(Set(await store.snapshot.downloads.map(\.fileID)) == [1, 2])
    }
}
