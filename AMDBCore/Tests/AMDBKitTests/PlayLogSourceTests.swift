import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// The shared play log stays put.io's; an entry with no source is never offered.
@MainActor @Suite struct PlayLogSourceTests {
    static func index(_ source: FakeSource, putio: FakePutio = MultiSourceTests.putio()) -> LibraryIndex {
        let index = LibraryIndex(store: LocalStore(fileURL: nil))
        index.configure(sources: [PutioSource(putio: putio), source], putio: putio, catalog: MultiSourceTests.catalog())
        return index
    }

    static let sintel = KnownMatch(tmdbID: 1, kind: .movie)

    @Test func aServersPlaysArentWrittenToThePlayLog() async {
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel)
        let source = FakeSource(items: [item])
        let log = WatchLogSync(store: InMemoryWatchLogStore(), deviceName: "iPhone")
        let session = PlaybackSession(fileID: item.entry.id, resumeFrom: 0, source: source, entry: item.entry, library: nil,
                                      watchLog: log)
        await session.tick(seconds: 120, duration: 3000)
        await session.finish(seconds: 130, duration: 3000)
        await session.close(seconds: 2990, duration: 3000)
        #expect(log.entries.isEmpty)
        // put.io's still are.
        let putio = PlaybackSession(fileID: 10, resumeFrom: 0, putio: MultiSourceTests.putio(), library: nil, watchLog: log)
        await putio.finish(seconds: 130, duration: 3000)
        #expect(log.entries.map(\.fileID) == [10])
    }

    @Test func aSourcelessEntryIsNeitherAChoiceNorACard() async {
        let index = Self.index(FakeSource())
        await index.refresh()
        // Another device's play of a server this one doesn't have: not added from the log.
        let orphan = MultiSourceTests.orphan()
        index.noteOtherDevices([WatchLogEntry(fileID: orphan.id, name: "Elsewhere.mkv", tmdbID: 5, kind: .movie,
                                              title: "Elsewhere", seconds: 600, at: Date())])
        #expect(!index.entries.contains { $0.id == orphan.id })
        // Even if one were in the library, it isn't offered.
        index.notePlayed(orphan)
        index.noteProgress(fileID: orphan.id, seconds: 600)
        #expect(index.entries.contains { $0.id == orphan.id })
        #expect(!index.continueWatching.contains { $0.id == orphan.id })
        let model = TitleModel(item: movie(5, "Elsewhere"), catalog: MultiSourceTests.catalog(), library: index,
                               transfers: TransferMonitor(store: index.store, pollInterval: .seconds(3600)))
        #expect(model.playChoices().isEmpty)
        #expect(model.defaultChoice() == nil)
        #expect(model.action() == .get)
    }
}
