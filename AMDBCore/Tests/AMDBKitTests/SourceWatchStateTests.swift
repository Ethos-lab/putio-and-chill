import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// A Jellyfin server's own watch state (position, played, when) merged with what this device knows: newest wins.
@MainActor @Suite struct SourceWatchStateTests {
    static func index(_ source: FakeSource, putio: FakePutio = MultiSourceTests.putio()) -> LibraryIndex {
        let index = LibraryIndex(store: LocalStore(fileURL: nil))
        index.configure(sources: [PutioSource(putio: putio), source], putio: putio, catalog: MultiSourceTests.catalog())
        return index
    }

    static let sintel = KnownMatch(tmdbID: 1, kind: .movie)

    @Test func aVideoFinishedElsewhereLeavesContinueWatching() async {
        let started = FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel,
                                      progress: SourceProgress(seconds: 600, played: false, lastPlayedAt: Date().addingTimeInterval(-3600)))
        let source = FakeSource(items: [started])
        let index = Self.index(source)
        await index.refresh()
        let id = started.entry.id
        #expect(index.continueWatching.map(\.id) == [id])
        #expect(index.resumeSeconds(fileID: id) == 600)

        // Watched to the end on another client of the server: played, no position.
        source.items = [FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel,
                                        progress: SourceProgress(seconds: 0, played: true, lastPlayedAt: Date().addingTimeInterval(-60)))]
        await index.refresh()
        #expect(index.continueWatching.isEmpty)
        #expect(index.isWatched(fileID: id))
        #expect(index.resumeSeconds(fileID: id) == 0)
    }

    @Test func playedOnTheServerCountsUnlessTheLocalPositionIsNewerThanTheRead() async {
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel)
        let index = Self.index(FakeSource(items: [item]))
        await index.refresh()
        let id = item.entry.id
        let saved = Date()
        index.noteProgress(fileID: id, seconds: 900, now: saved)
        // Marking played on the server doesn't date it (its last play stays what it was): what counts is the read.
        // One that began before this device's save says nothing newer.
        let played = SourceProgress(seconds: 0, played: true, lastPlayedAt: saved.addingTimeInterval(-3600))
        index.noteSourceProgress([id: played], readAt: saved.addingTimeInterval(-5), firstRead: false)
        #expect(index.continueWatching.map(\.id) == [id])
        #expect(!index.isWatched(fileID: id))
        // A read after it: watched elsewhere.
        index.noteSourceProgress([id: played], readAt: saved.addingTimeInterval(5), firstRead: false)
        #expect(index.continueWatching.isEmpty)
        #expect(index.isWatched(fileID: id))
    }

    @Test func playedOnlyOnTheServerShowsWatchedWithoutAnUpNextCard() async {
        let show = 1399
        let e1 = FakeSource.item("e1", name: "S01E01.mkv", known: KnownMatch(tmdbID: show, kind: .tv, season: 1, episode: 1),
                                 progress: SourceProgress(seconds: 0, played: true, lastPlayedAt: Date().addingTimeInterval(-86_400)))
        let e2 = FakeSource.item("e2", name: "S01E02.mkv", known: KnownMatch(tmdbID: show, kind: .tv, season: 1, episode: 2))
        let source = FakeSource(items: [e1, e2])
        let index = Self.index(source)
        await index.refresh()
        // A ✓ on the episode (the server says it's played)...
        #expect(index.isWatched(fileID: e1.entry.id))
        #expect(!index.isWatched(fileID: e2.entry.id))
        // ...but every show ever watched on the server isn't brought to Continue Watching.
        #expect(index.continueWatchingCards.isEmpty)
        #expect(index.upNextToFind().isEmpty)
        // Unmarked on the server: no longer watched.
        source.items = [FakeSource.item("e1", name: "S01E01.mkv", known: KnownMatch(tmdbID: show, kind: .tv, season: 1, episode: 1),
                                        progress: SourceProgress(seconds: 0, played: false)), e2]
        await index.refresh()
        #expect(!index.isWatched(fileID: e1.entry.id))
    }

    @Test func playedOnTheServerIsKeptInTheCachedLibrary() async {
        let cache = LibraryCache(fileURL: nil)
        let putio = MultiSourceTests.putio()
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel,
                                   progress: SourceProgress(seconds: 0, played: true))
        let first = LibraryIndex(store: LocalStore(fileURL: nil), cache: cache)
        first.configure(sources: [PutioSource(putio: putio), FakeSource(items: [item])], putio: putio, catalog: MultiSourceTests.catalog())
        await first.refresh()
        #expect(first.isWatched(fileID: item.entry.id))
        let next = LibraryIndex(store: LocalStore(fileURL: nil), cache: cache)
        next.configure(sources: [PutioSource(putio: putio), FakeSource(items: [item])], putio: putio, catalog: MultiSourceTests.catalog())
        await next.loadCached()
        #expect(next.isWatched(fileID: item.entry.id))
    }

    @Test func aServerPositionNewerThanTheLocalOneIsUsed() async {
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel)
        let source = FakeSource(items: [item])
        let index = Self.index(source)
        await index.refresh()
        let id = item.entry.id
        index.noteProgress(fileID: id, seconds: 300, now: Date().addingTimeInterval(-600))

        // Read in the library: the server played it since.
        source.items = [FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel,
                                        progress: SourceProgress(seconds: 1200, played: false, lastPlayedAt: Date().addingTimeInterval(-120)))]
        await index.refresh()
        #expect(index.resumeSeconds(fileID: id) == 1200)

        // Asked just before playing: newer again.
        source.progress[id] = SourceProgress(seconds: 1500, played: false, lastPlayedAt: Date().addingTimeInterval(-10))
        #expect(await index.freshResumeSeconds(fileID: id) == 1500)

        // An older server value never replaces a newer one.
        source.progress[id] = SourceProgress(seconds: 100, played: false, lastPlayedAt: Date().addingTimeInterval(-7200))
        #expect(await index.freshResumeSeconds(fileID: id) == 1500)
        index.noteProgress(fileID: id, seconds: 1600)
        source.progress[id] = SourceProgress(seconds: 1550, played: false, lastPlayedAt: Date().addingTimeInterval(-60))
        #expect(await index.freshResumeSeconds(fileID: id) == 1600)
    }

    @Test func aResetElsewhereCountsOnlyWhenTheServerPlayedItSince() async {
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel)
        let source = FakeSource(items: [item])
        let index = Self.index(source)
        await index.refresh()
        let id = item.entry.id
        index.noteProgress(fileID: id, seconds: 600, now: Date().addingTimeInterval(-600))
        // The server never got this device's position (its last play is older): kept.
        source.items = [FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel,
                                        progress: SourceProgress(seconds: 0, played: false, lastPlayedAt: Date().addingTimeInterval(-3600)))]
        await index.refresh()
        #expect(index.resumeSeconds(fileID: id) == 600)
        // Never played there at all: kept too.
        source.items = [FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel,
                                        progress: SourceProgress(seconds: 0, played: false))]
        await index.refresh()
        #expect(index.resumeSeconds(fileID: id) == 600)
        // Played there since, and now neither started nor played: reset elsewhere (not watched).
        source.items = [FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel,
                                        progress: SourceProgress(seconds: 0, played: false, lastPlayedAt: Date().addingTimeInterval(-60)))]
        await index.refresh()
        #expect(index.resumeSeconds(fileID: id) == 0)
        #expect(!index.isWatched(fileID: id))
        #expect(index.continueWatching.isEmpty)
    }

    @Test func aServerThatDoesntAnswerInTimeLeavesTheLocalPosition() async {
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel)
        let source = FakeSource(items: [item])
        let index = Self.index(source)
        await index.refresh()
        let id = item.entry.id
        index.noteProgress(fileID: id, seconds: 700)
        source.holdPosition = { try? await Task.sleep(for: .seconds(5)) }
        source.progress[id] = SourceProgress(seconds: 2000, played: false, lastPlayedAt: Date())
        let started = ContinuousClock.now
        #expect(await index.freshResumeSeconds(fileID: id, timeout: .milliseconds(100)) == 700)
        #expect(ContinuousClock.now - started < .seconds(2))
    }
}
