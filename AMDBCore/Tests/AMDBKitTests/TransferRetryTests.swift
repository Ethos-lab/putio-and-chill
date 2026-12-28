import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// Retry and Retry All on failed put.io downloads.
@MainActor @Suite struct TransferRetryTests {
    typealias Rig = TransferMonitorTests.Rig

    func movie(_ id: Int) -> TransferTarget {
        TransferTarget(tmdbID: id, kind: .movie, title: "Film \(id)", posterPath: nil, backdropPath: nil, season: nil, episode: nil)
    }

    /// Sends one and lets put.io report it as failed.
    func failed(_ hash: Character, _ tmdbID: Int, in rig: Rig, error: String = "No peers") async throws -> TrackedTransfer {
        let sent = try await rig.monitor.send(makeRelease(hash, seeders: 10, name: "x"), target: movie(tmdbID))
        rig.monitor.stop()
        rig.putio.setTransfer(PutioTransfer(id: sent.id, status: "ERROR", errorMessage: error))
        await rig.monitor.pollOnce()
        return try #require(rig.monitor.tracked.first { $0.id == sent.id })
    }

    @Test func retriesOneAndFollowsItAgain() async throws {
        let rig = Rig()
        let item = try await failed("a", 1, in: rig)
        #expect(item.canRetry)
        #expect(await rig.monitor.retryFailed([item.id]) == .message("Trying Film 1 again"))
        rig.monitor.stop()
        let again = try #require(rig.monitor.tracked.first)
        #expect(rig.monitor.tracked.count == 1 && !again.isFailed && !again.notified)
        #expect(await rig.store.snapshot.pending.map(\.transferID) == [item.id])
        // Tapped twice: nothing more to do.
        #expect(await rig.monitor.retryFailed([item.id]) == .message("Nothing to try again."))
    }

    @Test func retryAllCarriesOnPastOneThatCant() async throws {
        let rig = Rig()
        let first = try await failed("a", 1, in: rig)
        _ = try await failed("b", 2, in: rig)
        _ = try await failed("c", 3, in: rig)
        #expect(rig.monitor.retryable.count == 3)
        rig.putio.failingTransfers = [first.id]
        #expect(await rig.monitor.retryFailed() == .message("Trying 2 downloads again. 1 couldn't be."))
        rig.monitor.stop()
        #expect(rig.monitor.retryable.map(\.id) == [first.id])
    }

    /// put.io had only stopped answering: it's followed again, not started over.
    @Test func oneThatWasStillGoingIsJustFollowed() async throws {
        let rig = Rig()
        let sent = try await rig.monitor.send(makeRelease("a", seeders: 10, name: "x"), target: movie(1))
        rig.monitor.stop()
        rig.putio.failingTransfers = [sent.id]
        for _ in 0..<TransferMonitor.maxFailures { await rig.monitor.pollOnce() }
        #expect(rig.monitor.retryable.map(\.id) == [sent.id])
        rig.putio.failingTransfers = []
        rig.putio.setTransfer(PutioTransfer(id: sent.id, status: "DOWNLOADING", percentDone: 60))
        _ = await rig.monitor.retryFailed([sent.id])
        rig.monitor.stop()
        #expect(rig.monitor.tracked.first?.phase == .downloading && rig.monitor.tracked.first?.percent == 60)
    }

    /// Cleared on put.io's site since: the same link is sent again.
    @Test func oneThatIsGoneFromPutioIsSentAgain() async throws {
        let rig = Rig()
        let item = try await failed("a", 1, in: rig)
        try await rig.putio.cancelTransfers(ids: [item.id])
        #expect(await rig.monitor.retryFailed() == .message("Trying Film 1 again"))
        rig.monitor.stop()
        #expect(rig.putio.added.count == 2 && rig.putio.added[0].url == rig.putio.added[1].url)
        #expect(rig.monitor.tracked.count == 1 && rig.monitor.tracked.first?.id != item.id)
        #expect(await rig.store.snapshot.pending.map(\.transferID) == rig.monitor.tracked.map(\.id))
    }

    /// A fake would come back as the same fake.
    @Test func aFakeIsntRetried() async throws {
        let rig = Rig()
        let sent = try await rig.monitor.send(makeRelease("a", seeders: 10, name: "x"), target: movie(1))
        rig.monitor.stop()
        rig.putio.add(PutioFile(id: 500, name: "x", fileType: "FOLDER"), to: 0)
        rig.putio.add(PutioFile(id: 501, name: "setup.exe", fileType: "FILE", size: 100, parentId: 500), to: 500)
        rig.putio.setTransfer(PutioTransfer(id: sent.id, status: "COMPLETED", percentDone: 100, fileId: 500))
        await rig.monitor.pollOnce()
        let item = try #require(rig.monitor.tracked.first)
        #expect(item.isFailed && !item.canRetry && rig.monitor.retryable.isEmpty)
    }

    /// Another version was chosen instead: Retry All must not bring the failed one back beside it.
    @Test func gettingAnotherVersionDropsTheFailedOne() async throws {
        let rig = Rig()
        let old = try await failed("a", 1, in: rig)
        let other = try await failed("b", 2, in: rig)
        let new = try await rig.monitor.send(makeRelease("c", seeders: 10, name: "x"), target: movie(1))
        rig.monitor.stop()
        #expect(Set(rig.monitor.tracked.map(\.id)) == [other.id, new.id] && old.id != new.id)
    }
}
