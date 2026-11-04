import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// put.io: Movies (10) / Dune.1080p (11) / old.mkv (111), the copy there is; a new version arrives as Dune.2160p (500).
@MainActor @Suite struct KeepOneVersionTests {
    @MainActor struct Rig {
        let putio = FakePutio()
        let store = LocalStore(fileURL: nil)
        let clock = TestClock()
        let library: LibraryIndex
        let monitor: TransferMonitor
        var events: [TransferEvent] { box.events }
        let box = Box()

        final class Box { var events: [TransferEvent] = [] }

        @MainActor init(keep: Bool = true) async {
            putio.add(PutioFile(id: 10, name: "Movies", fileType: "FOLDER", parentId: 0), to: 0)
            putio.add(PutioFile(id: 11, name: "Dune.1080p", fileType: "FOLDER", parentId: 10), to: 10)
            putio.add(PutioFile(id: 111, name: "old.mkv", fileType: "VIDEO", size: 100, parentId: 11), to: 11)
            let cache = LibraryCache(fileURL: nil)
            let old = LibraryEntry(file: PutioFile(id: 111, name: "old.mkv", fileType: "VIDEO", size: 100, parentId: 11),
                                   match: LibraryMatch(tmdbID: 693134, mediaType: .movie, season: nil, episode: nil, confidence: 1,
                                                       title: "Dune: Part Two", posterPath: nil, backdropPath: nil), folderName: nil)
            await cache.save(LibrarySnapshot(entries: [old], updatedAt: Date(), folders: [
                PutioFile(id: 10, name: "Movies", fileType: "FOLDER", parentId: 0),
                PutioFile(id: 11, name: "Dune.1080p", fileType: "FOLDER", parentId: 10)]))
            library = LibraryIndex(store: store, cache: cache)
            library.configure(putio: putio, catalog: FakeCatalog())
            await library.loadCached()
            let clock = clock
            monitor = TransferMonitor(store: store, pollInterval: .seconds(3600), now: { clock.now })
            monitor.configure(putio: putio, library: library)
            monitor.keepOneVersion = keep
            let box = box
            monitor.onEvent = { box.events.append($0) }
        }

        func finishNew(_ id: Int64) async {
            putio.add(PutioFile(id: 500, name: "Dune.2160p", fileType: "FOLDER", parentId: 10), to: 10)
            putio.add(PutioFile(id: 501, name: "Dune.2160p.mkv", fileType: "VIDEO", size: 100, parentId: 500), to: 500)
            putio.setTransfer(PutioTransfer(id: id, status: "COMPLETED", percentDone: 100, fileId: 500))
            await monitor.pollOnce()
        }
    }

    let dune = TransferTarget(tmdbID: 693134, kind: .movie, title: "Dune: Part Two", posterPath: nil, backdropPath: nil,
                              season: nil, episode: nil)

    @Test func theOldCopyGoesOnceTheNewOneIsReadyWithItsPosition() async throws {
        let rig = await Rig()
        rig.library.noteOtherDevices([WatchLogEntry(fileID: 111, seconds: 600, at: rig.clock.now.addingTimeInterval(-86_400))])
        let new = try await rig.monitor.send(makeRelease("n", seeders: 5, name: "Dune.Part.Two.2160p"), target: dune)
        rig.monitor.stop()
        #expect(rig.putio.deleted.isEmpty)   // nothing goes before the new one is ready
        await rig.finishNew(new.id)
        #expect(rig.putio.deleted == [11])
        #expect(!rig.library.entries.contains { $0.id == 111 })
        #expect(rig.library.entries.contains { $0.id == 501 })
        #expect(rig.library.resumeSeconds(fileID: 501) == 600)
        #expect(rig.events.contains(.replaced(count: 1)))
    }

    @Test func turnedOffNothingIsReplaced() async throws {
        let rig = await Rig(keep: false)
        let new = try await rig.monitor.send(makeRelease("n", seeders: 5, name: "Dune.Part.Two.2160p"), target: dune)
        rig.monitor.stop()
        await rig.finishNew(new.id)
        #expect(rig.putio.deleted.isEmpty)
        #expect(rig.library.entries.contains { $0.id == 111 })
        #expect(!rig.events.contains(.replaced(count: 1)))
    }

    @Test func theCopyPlayingNowIsKept() async throws {
        let rig = await Rig()
        let new = try await rig.monitor.send(makeRelease("n", seeders: 5, name: "Dune.Part.Two.2160p"), target: dune)
        rig.monitor.stop()
        rig.library.noteProgress(fileID: 111, seconds: 1200, now: rig.clock.now)
        await rig.finishNew(new.id)
        #expect(rig.putio.deleted.isEmpty)
        #expect(rig.library.entries.contains { $0.id == 111 })
    }

    @Test func anotherVersionCancelsTheOneStillDownloading() async throws {
        let rig = await Rig()
        let first = try await rig.monitor.send(makeRelease("a", seeders: 5, name: "Dune.Part.Two.1080p"), target: dune)
        rig.monitor.stop()
        let second = try await rig.monitor.send(makeRelease("b", seeders: 5, name: "Dune.Part.Two.2160p"), target: dune)
        rig.monitor.stop()
        #expect(rig.monitor.tracked.map(\.id) == [second.id])
        #expect((try? await rig.putio.transfer(id: first.id)) == nil)
        #expect(await rig.store.snapshot.pending.map(\.transferID) == [second.id])
        // Another title's download is left alone.
        let other = TransferTarget(tmdbID: 1, kind: .movie, title: "Other", posterPath: nil, backdropPath: nil, season: nil, episode: nil)
        _ = try await rig.monitor.send(makeRelease("c", seeders: 5, name: "Other.1080p"), target: other)
        rig.monitor.stop()
        #expect(rig.monitor.tracked.count == 2)
    }

    @Test func aRefusedGetCancelsNothing() async throws {
        let rig = await Rig()
        let release = makeRelease("a", seeders: 5, name: "Dune.Part.Two.1080p")
        let first = try await rig.monitor.send(release, target: dune)
        rig.monitor.stop()
        await #expect(throws: AlreadyAdded.self) { try await rig.monitor.send(release, target: dune) }
        #expect(rig.monitor.tracked.map(\.id) == [first.id])
    }

    @Test func keepingOneVersionOffKeepsBothDownloads() async throws {
        let rig = await Rig(keep: false)
        _ = try await rig.monitor.send(makeRelease("a", seeders: 5, name: "Dune.Part.Two.1080p"), target: dune)
        _ = try await rig.monitor.send(makeRelease("b", seeders: 5, name: "Dune.Part.Two.2160p"), target: dune)
        rig.monitor.stop()
        #expect(rig.monitor.tracked.count == 2)
    }
}
