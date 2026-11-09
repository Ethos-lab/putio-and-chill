import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// put.io (and Plex, Jellyfin) keep one watch state per account: only the main profile reads and writes it. Another
/// profile keeps its own positions here and sends nothing.
@MainActor @Suite struct ProfileWatchStateTests {
    @Test func anotherProfileIgnoresPutioPositionsAndSendsNothing() async throws {
        let store = LocalStore(fileURL: nil)
        let putio = FakePutio()
        let library = LibraryIndex(store: store)
        library.configure(putio: putio, catalog: nil)
        let file = PutioFile(id: 5, name: "Heat.1995.mkv", fileType: "VIDEO", startFrom: 1200)
        await library.record(file: file, match: LibraryMatch(tmdbID: 949, mediaType: .movie, season: nil, episode: nil,
                                                             confidence: 1))
        let entry = try #require(library.entries.first { $0.id == 5 })
        #expect(library.followsSharedWatchState)
        #expect(library.resumeSeconds(for: entry) == 1200)
        let mine = library.exportWatchState()

        library.adoptWatchState(ProfileWatchState(), followsShared: false)
        #expect(!library.followsSharedWatchState)
        #expect(library.resumeSeconds(for: entry) == 0)
        #expect(library.resumeSeconds(fileID: 5) == 0)
        library.notePutioPositions([5: 3000], readAt: Date())
        #expect(library.resumeSeconds(for: entry) == 0)
        library.noteProgress(fileID: 5, seconds: 400)
        #expect(library.resumeSeconds(for: entry) == 400)
        #expect(library.pendingPositions.isEmpty)
        #expect(await library.checkPositions([5]).isEmpty)
        #expect(await library.freshResumeSeconds(fileID: 5) == 400)
        await library.sendPending()
        #expect(putio.startFromReads.isEmpty, "put.io's position is never asked for")
        #expect(putio.startFromSets.isEmpty)

        let theirs = library.exportWatchState()
        library.adoptWatchState(mine, followsShared: true)
        #expect(library.followsSharedWatchState)
        #expect(library.resumeSeconds(for: entry) == 1200)
        #expect(theirs.positions[5]?.seconds == 400)
        #expect(theirs.positions[5]?.pending == false, "never waits for put.io")
        #expect(theirs.log.isEmpty)
    }

    @Test func hiddenCardsBelongToTheProfile() {
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.adoptWatchState(ProfileWatchState(hiddenCards: [5: 400]), followsShared: false)
        #expect(library.exportWatchState().hiddenCards == [5: 400])
        library.adoptWatchState(ProfileWatchState(), followsShared: true)
        #expect(library.exportWatchState().hiddenCards.isEmpty)
    }

    @Test func anUpdateLeavesAnotherProfilesPositionsAlone() async {
        let putio = LibraryIndexTests.tree()
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.configure(putio: putio, catalog: LibraryIndexTests.catalog)
        library.adoptWatchState(ProfileWatchState(), followsShared: false)
        await library.refresh()
        // Dune (120 s) and the Severance episode (900 s) have put.io positions: the main profile's, not this one's.
        #expect(library.resumeSeconds(fileID: 10) == 0)
        #expect(library.resumeSeconds(fileID: 12) == 0)
        #expect(library.exportWatchState().positions.isEmpty)
    }

    @Test func anotherSourcesPlayedStateIsTheMainProfiles() async {
        let source = FakeSource(items: [FakeSource.item("a", name: "Heat.1995.mkv", progress: SourceProgress(seconds: 600, played: false)),
                                        FakeSource.item("b", name: "Dune.2021.mkv", progress: SourceProgress(seconds: 0, played: true))])
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.configure(sources: [source], putio: nil, catalog: LibraryIndexTests.catalog)
        library.adoptWatchState(ProfileWatchState(), followsShared: false)
        await library.refresh()
        for item in source.items {
            #expect(library.resumeSeconds(fileID: item.entry.id) == 0)
            #expect(!library.isWatched(fileID: item.entry.id))
            #expect(await library.freshResumeSeconds(fileID: item.entry.id) == 0)
        }
    }

    @Test func aVersionCarriedForAnotherProfileDoesntWaitForPutio() {
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.adoptWatchState(ProfileWatchState(), followsShared: false)
        library.noteProgress(fileID: 5, seconds: 400)
        library.carryWatchState(from: 5, to: 6)
        #expect(library.resumeSeconds(fileID: 6) == 400)
        #expect(library.exportWatchState().positions[6]?.pending == false)
    }

    // MARK: Playback

    @Test func playbackForAnotherProfileIsKeptHereOnly() async {
        let putio = FakePutio()
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.configure(putio: putio, catalog: nil)
        library.adoptWatchState(ProfileWatchState(), followsShared: false)
        let session = PlaybackSession(fileID: 5, resumeFrom: 0, putio: putio, library: library, retryDelay: .zero,
                                      sharesWatchState: false)
        await session.begin(seconds: 0)
        await session.tick(seconds: 20, duration: 1000)
        await session.close(seconds: 512, duration: 1000)
        #expect(library.resumeSeconds(fileID: 5) == 512)
        #expect(putio.startFromSets.isEmpty)
        #expect(putio.startFromResets.isEmpty)

        let end = PlaybackSession(fileID: 5, resumeFrom: 512, putio: putio, library: library, sharesWatchState: false)
        await end.close(seconds: 990, duration: 1000)
        #expect(library.isWatched(fileID: 5))
        #expect(putio.startFromResets.isEmpty)
    }

    @Test func anotherSourceHearsNothingOfAnotherProfilesPlayback() async {
        let source = FakeSource()
        let item = FakeSource.item("bbb", name: "Big Buck Bunny.mp4")
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.adoptWatchState(ProfileWatchState(), followsShared: false)
        let session = PlaybackSession(fileID: item.entry.id, resumeFrom: 0, source: source, entry: item.entry,
                                      library: library, sharesWatchState: false)
        await session.begin(seconds: 0)
        await session.tick(seconds: 20, duration: 600)
        await session.finish(seconds: 25, duration: 600)
        await session.resumed(seconds: 25, duration: 600)
        await session.close(seconds: 590, duration: 600)
        #expect(source.reports.isEmpty)
        #expect(library.isWatched(fileID: item.entry.id))
    }
}
