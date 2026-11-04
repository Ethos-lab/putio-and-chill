import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// The library merges put.io with other sources (Jellyfin servers in the app); put.io-only work never touches them.
@MainActor @Suite struct MultiSourceTests {
    static let fake = SourceKey.jellyfin(serverID: "s1")

    static func putio() -> FakePutio {
        let putio = FakePutio()
        putio.add(PutioFile(id: 10, name: "Dune.Part.Two.2024.1080p.mkv", fileType: "VIDEO", size: 3_000_000_000,
                            createdAt: "2026-10-02T00:00:00"), to: 0)
        return putio
    }

    static func catalog(_ calls: CatalogCalls? = nil) -> FakeCatalog {
        var catalog = FakeCatalog(movieSearch: ["dune part two": [movie(693134, "Dune: Part Two", year: 2024)],
                                                "big buck bunny": [movie(10378, "Big Buck Bunny", year: 2008)]])
        catalog.calls = calls
        return catalog
    }

    func makeIndex(putio: FakePutio, source: FakeSource, catalog: FakeCatalog = MultiSourceTests.catalog(),
                   store: LocalStore = LocalStore(fileURL: nil)) -> LibraryIndex {
        let index = LibraryIndex(store: store)
        index.configure(sources: [PutioSource(putio: putio), source], putio: putio, catalog: catalog)
        return index
    }

    @Test func mergesPutioAndAnotherSource() async {
        let calls = CatalogCalls()
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: KnownMatch(tmdbID: 1, kind: .movie))
        let index = makeIndex(putio: Self.putio(), source: FakeSource(items: [item]), catalog: Self.catalog(calls))
        await index.refresh()
        #expect(Set(index.entries.map(\.id)) == [10, item.entry.id])
        let entry = index.entries.first { $0.id == item.entry.id }
        #expect(entry?.match?.tmdbID == 1)
        #expect(entry?.match?.mediaType == .movie)
        #expect(entry?.match?.confidence == 1)
        // Title and artwork from TMDB, looked up by the id the source knows.
        #expect(entry?.match?.title == "Title 1")
        #expect(entry?.match?.posterPath == "/p1.jpg")
        #expect(entry?.source != nil)
        #expect(index.entries.first { $0.id == 10 }?.match?.tmdbID == 693134)
        // Only put.io's file was searched for by name.
        #expect(calls.searches.count == 1)
        #expect(!calls.searches.contains { $0.localizedCaseInsensitiveContains("sintel") })
        #expect(calls.items == [1])
        // The lookup is kept: the next update doesn't ask again.
        await index.refresh()
        #expect(calls.items == [1])
        #expect(index.entries.first { $0.id == item.entry.id }?.match?.title == "Title 1")
        #expect(index.sourceErrors.isEmpty)
    }

    @Test func unknownItemsUseNameMatching() async {
        let item = FakeSource.item("bbb", name: "Big Buck Bunny (2008).mp4")
        let index = makeIndex(putio: Self.putio(), source: FakeSource(items: [item]))
        await index.refresh()
        let entry = index.entries.first { $0.id == item.entry.id }
        #expect(entry?.match?.tmdbID == 10378)
        #expect(entry?.match?.title == "Big Buck Bunny")
    }

    @Test func aFailingSourceKeepsItsLastEntries() async {
        let putio = Self.putio()
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: KnownMatch(tmdbID: 1, kind: .movie))
        let source = FakeSource(items: [item])
        let index = makeIndex(putio: putio, source: source)
        await index.refresh()
        #expect(index.entries.count == 2)
        source.fails = true
        putio.add(PutioFile(id: 11, name: "Heat.1995.mkv", fileType: "VIDEO", size: 2_000_000_000,
                            createdAt: "2026-10-01T00:00:00"), to: 0)
        await index.refresh()
        #expect(Set(index.entries.map(\.id)) == [10, 11, item.entry.id])
        #expect(index.entries.first { $0.id == item.entry.id }?.match?.tmdbID == 1)
        #expect(index.sourceErrors[Self.fake] != nil)
        #expect(index.sourceErrors[.putio] == nil)
        // put.io was fine, so nothing is wrong with the library as a whole.
        #expect(index.lastError == nil)
        source.fails = false
        await index.refresh()
        #expect(index.sourceErrors.isEmpty)
    }

    @Test func everySourceFailingChangesNothing() async {
        let putio = Self.putio()
        let source = FakeSource(items: [FakeSource.item("sintel", name: "Sintel.mkv")])
        let index = makeIndex(putio: putio, source: source)
        await index.refresh()
        let before = index.entries
        let updated = index.lastUpdated
        source.fails = true
        putio.failsListing = true
        await index.refresh()
        #expect(index.entries.map(\.id) == before.map(\.id))
        #expect(index.lastUpdated == updated)
        #expect(index.lastError != nil)
        #expect(index.sourceErrors[.putio] != nil)
        #expect(index.sourceErrors[Self.fake] != nil)
    }

    @Test func removingASourceDropsItsEntriesAndState() async {
        let store = LocalStore(fileURL: nil)
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: KnownMatch(tmdbID: 1, kind: .movie))
        let index = makeIndex(putio: Self.putio(), source: FakeSource(items: [item]), store: store)
        await index.refresh()
        let id = item.entry.id
        index.noteProgress(fileID: id, seconds: 600)
        index.noteProgress(fileID: 10, seconds: 300)
        index.noteDuration(fileID: id, seconds: 3000)
        index.noteDuration(fileID: 10, seconds: 6000)
        await store.update { $0.subtitleChoices[id] = SubtitleChoice(subtitleFileID: 7, language: "en", release: "Sintel") }
        #expect(await store.snapshot.matches[id] != nil)
        #expect(index.resumeSeconds(fileID: id) == 600)

        await index.removeSource(Self.fake)
        #expect(index.entries.map(\.id) == [10])
        #expect(index.resumeSeconds(fileID: id) == 0)
        #expect(index.duration(fileID: id) == nil)
        #expect(await store.snapshot.matches[id] == nil)
        #expect(await store.snapshot.subtitleChoices[id] == nil)
        // put.io's are untouched.
        #expect(index.resumeSeconds(fileID: 10) == 300)
        #expect(index.duration(fileID: 10) == 6000)
        #expect(await store.snapshot.matches[10] != nil)
        // The next update doesn't bring it back.
        await index.refresh()
        #expect(index.entries.map(\.id) == [10])
    }

    @Test func putioOnlyOperationsSkipOtherSources() async throws {
        let putio = Self.putio()
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: KnownMatch(tmdbID: 1, kind: .movie))
        let index = makeIndex(putio: putio, source: FakeSource(items: [item]))
        await index.refresh()
        let id = item.entry.id
        index.noteProgress(fileID: id, seconds: 600)
        index.noteProgress(fileID: 10, seconds: 300)
        // Only put.io's position waits to be sent to put.io.
        #expect(index.pendingPositions.map(\.fileID) == [10])
        await index.sendPending()
        await index.checkPositions([10, id])
        _ = await index.freshResumeSeconds(fileID: id)
        let fakeEntry = try #require(index.entries.first { $0.id == id })
        let putioEntry = try #require(index.entries.first { $0.id == 10 })
        try await index.delete([fakeEntry, putioEntry])
        #expect(putio.startFromSets.map(\.fileID) == [10])
        #expect(putio.startFromReads == [10])
        #expect(putio.startFromResets.isEmpty)
        #expect(putio.deleted == [10])
        // The other source's entry stays (deleting from it isn't something the app does).
        #expect(index.entries.map(\.id) == [id])
        // Auto-clean never picks another source's movie.
        let finished = [FinishedFile(fileID: id, at: .distantPast)]
        #expect(AutoCleaner.candidates(entries: [fakeEntry], finished: finished, olderThanDays: 1, now: Date()).isEmpty)
    }

    @Test func playbackReportsThroughTheEntrysSource() async {
        let putio = Self.putio()
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: KnownMatch(tmdbID: 1, kind: .movie))
        let source = FakeSource(items: [item])
        let index = makeIndex(putio: putio, source: source)
        await index.refresh()
        let entry = index.entries.first { $0.id == item.entry.id }!
        let session = PlaybackSession(fileID: entry.id, resumeFrom: 0, source: source, entry: entry, library: index)
        await session.tick(seconds: 120, duration: 3000)
        await session.finish(seconds: 125, duration: 3000)
        await session.finish(seconds: 2990, duration: 3000)
        #expect(source.reports.map(\.event) == [.started(seconds: 0), .progress(seconds: 120, paused: false),
                                                 .progress(seconds: 125, paused: true), .played])
        #expect(source.reports.allSatisfy { $0.id == entry.id })
        #expect(putio.startFromSets.isEmpty && putio.startFromResets.isEmpty)
        // Nothing waits to be sent to put.io, and the library knows it was watched.
        #expect(index.pendingPositions.isEmpty)
        #expect(index.isWatched(fileID: entry.id))
    }

    @Test func putioSourceWrapsPutio() async throws {
        let putio = Self.putio()
        let source = PutioSource(putio: putio)
        #expect(source.key == .putio)
        let items = try await source.library()
        #expect(items.map(\.entry.id) == [10])
        #expect(items.first?.known == nil)
        #expect(items.first?.entry.isPutio == true)
        let entry = items[0].entry
        let hls = try await source.playback(for: entry, prefer: .hls)
        #expect(hls.url == putio.hlsURL(fileID: 10, subtitles: false))
        #expect(hls.kind == .hls)
        let original = try await source.playback(for: entry, prefer: .original)
        #expect(original.url.absoluteString == "https://file.test/10")
        #expect(original.kind == .original)
        #expect(original.fileSize == 3_000_000_000)
        putio.setPosition(420, fileID: 10)
        #expect(try await source.position(for: entry).seconds == 420)
        await source.report(.started(seconds: 0), for: entry)
        await source.report(.progress(seconds: 500, paused: false), for: entry)
        await source.report(.stopped(seconds: 510), for: entry)
        await source.report(.played, for: entry)
        #expect(putio.startFromSets.map(\.seconds) == [500, 510])
        #expect(putio.startFromResets == [10])
        // put.io's subtitles keep their own path (the subtitle finder's put.io source), not this one.
        #expect(try await source.subtitles(for: entry).isEmpty)
    }

    @Test func fixMatchWinsOverWhatTheSourceKnows() async {
        let calls = CatalogCalls()
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: KnownMatch(tmdbID: 1, kind: .movie))
        let index = makeIndex(putio: Self.putio(), source: FakeSource(items: [item]), catalog: Self.catalog(calls))
        await index.refresh()
        let entry = index.entries.first { $0.id == item.entry.id }!
        await index.fixMatch(.files([entry.file]), as: MatchOverride(item: movie(45745, "Sintel", year: 2010)))
        await index.refresh()
        #expect(index.entries.first { $0.id == item.entry.id }?.match?.tmdbID == 45745)
    }

    @Test func aChangedKnownMatchIsLookedUpAgain() async {
        let calls = CatalogCalls()
        let source = FakeSource(items: [FakeSource.item("sintel", name: "Sintel.mkv", known: KnownMatch(tmdbID: 1, kind: .movie))])
        let index = makeIndex(putio: Self.putio(), source: source, catalog: Self.catalog(calls))
        await index.refresh()
        source.items = [FakeSource.item("sintel", name: "Sintel.mkv", known: KnownMatch(tmdbID: 2, kind: .movie))]
        await index.refresh()
        #expect(calls.items == [1, 2])
        #expect(index.entries.first { $0.id == source.items[0].entry.id }?.match?.title == "Title 2")
    }

    @Test func aSourceLeftOutOfConfigureIsForgotten() async throws {
        let store = LocalStore(fileURL: nil)
        let putio = Self.putio()
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: KnownMatch(tmdbID: 1, kind: .movie))
        let index = makeIndex(putio: putio, source: FakeSource(items: [item]), store: store)
        await index.refresh()
        index.noteProgress(fileID: item.entry.id, seconds: 600)
        index.configure(sources: [PutioSource(putio: putio)], putio: putio, catalog: Self.catalog())
        #expect(index.entries.map(\.id) == [10])
        #expect(index.resumeSeconds(fileID: item.entry.id) == 0)
        // Its saved match goes too (in the background).
        for _ in 0..<200 where await store.snapshot.matches[item.entry.id] != nil { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await store.snapshot.matches[item.entry.id] == nil)
        await index.refresh()
        #expect(index.entries.map(\.id) == [10])
    }

    @Test func theCachedLibraryShowsConnectedSourcesOnly() async {
        let cache = LibraryCache(fileURL: nil)
        let putio = Self.putio()
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: KnownMatch(tmdbID: 1, kind: .movie))
        let first = LibraryIndex(store: LocalStore(fileURL: nil), cache: cache)
        first.configure(sources: [PutioSource(putio: putio), FakeSource(items: [item])], putio: putio, catalog: Self.catalog())
        await first.refresh()
        let both = LibraryIndex(store: LocalStore(fileURL: nil), cache: cache)
        both.configure(sources: [PutioSource(putio: putio), FakeSource(items: [item])], putio: putio, catalog: Self.catalog())
        await both.loadCached()
        #expect(Set(both.entries.map(\.id)) == [10, item.entry.id])
        let putioOnly = LibraryIndex(store: LocalStore(fileURL: nil), cache: cache)
        putioOnly.configure(putio: putio, catalog: Self.catalog())
        await putioOnly.loadCached()
        #expect(putioOnly.entries.map(\.id) == [10])
    }

    @Test func entriesKnowTheirSource() {
        #expect(LibraryEntry(file: PutioFile(id: 1, name: "a.mkv"), match: nil, folderName: nil).sourceKey == .putio)
        #expect(FakeSource.item("x", name: "x.mkv").entry.sourceKey == Self.fake)
    }

    /// A title another device watched, as the play log makes it: no source, but another source's (negative) id.
    static func orphan() -> LibraryEntry {
        let id = SourceID.stable("jf:s1:elsewhere")
        return LibraryEntry(file: PutioFile(id: id, name: "Elsewhere.mkv", fileType: "VIDEO"),
                            match: LibraryMatch(tmdbID: 5, mediaType: .movie, season: nil, episode: nil, confidence: 1,
                                                title: "Elsewhere", posterPath: nil),
                            folderName: nil)
    }

    @Test func aSourcelessNegativeIdEntryIsNeverPutios() async throws {
        let orphan = Self.orphan()
        #expect(orphan.id < 0)
        #expect(!orphan.isPutio)
        #expect(orphan.sourceKey == nil)
        let putio = Self.putio()
        let index = makeIndex(putio: putio, source: FakeSource(items: [FakeSource.item("sintel", name: "Sintel.mkv")]))
        await index.refresh()
        // Another device's play log (an older build's) doesn't bring it in.
        index.noteOtherDevices([WatchLogEntry(fileID: orphan.id, name: "Elsewhere.mkv", tmdbID: 5, kind: .movie,
                                              title: "Elsewhere", seconds: 600, at: Date(), watched: true)])
        #expect(!index.entries.contains { $0.id == orphan.id })
        // Were it in the library anyway, nothing put.io's is done with it.
        index.notePlayed(orphan)
        let shown = try #require(index.entries.first { $0.id == orphan.id })
        #expect(!shown.isPutio)
        try await index.delete([shown])
        #expect(putio.deleted.isEmpty)
        #expect(AutoCleaner.candidates(entries: [shown], finished: [FinishedFile(fileID: orphan.id, at: .distantPast)],
                                       olderThanDays: 1, now: Date()).isEmpty)
        let plan = try await LibraryOrganizer.plan(entries: [shown], layout: .standard, putio: putio, store: LocalStore(fileURL: nil))
        #expect(plan.moves.isEmpty)
        // Its position is never sent to, or read from, put.io.
        index.noteProgress(fileID: orphan.id, seconds: 700)
        #expect(!index.pendingPositions.contains { $0.fileID == orphan.id })
        await index.sendPending()
        await index.checkPositions([orphan.id])
        _ = await index.freshResumeSeconds(fileID: orphan.id)
        #expect(putio.startFromSets.isEmpty)
        #expect(putio.startFromReads.isEmpty)
        #expect(putio.deleted.isEmpty)
        // Signing out of put.io doesn't claim it, and a cached copy isn't filed under put.io.
        let snapshot = LibrarySnapshot(entries: [orphan], updatedAt: Date())
        let cache = LibraryCache(fileURL: nil)
        await cache.save(snapshot)
        let cached = LibraryIndex(store: LocalStore(fileURL: nil), cache: cache)
        cached.configure(sources: [PutioSource(putio: putio)], putio: putio, catalog: Self.catalog())
        await cached.loadCached()
        #expect(cached.entries.isEmpty)
    }

    @Test func putioRetriesWhenOnlyAnotherSourceAnswered() async {
        let putio = Self.putio()
        let source = FakeSource(items: [FakeSource.item("sintel", name: "Sintel.mkv", known: KnownMatch(tmdbID: 1, kind: .movie))])
        let index = makeIndex(putio: putio, source: source)
        putio.failsListing = true
        await index.refresh()
        #expect(index.sourceErrors[.putio] != nil)
        #expect(index.isStale(maxAge: 3600), "put.io hasn't been read: the next due check retries it")
        putio.failsListing = false
        await index.refresh()
        #expect(!index.isStale(maxAge: 3600))
    }

    @Test func aKnownMatchBeatsAnOldMiss() async {
        let putio = Self.putio()
        let source = FakeSource(items: [FakeSource.item("odd", name: "Zzzz.Qqqq.mkv")])
        let index = makeIndex(putio: putio, source: source)
        await index.refresh()
        let id = source.items[0].entry.id
        #expect(index.entries.first { $0.id == id }?.match == nil)
        source.items = [FakeSource.item("odd", name: "Zzzz.Qqqq.mkv", known: KnownMatch(tmdbID: 7, kind: .movie))]
        await index.refresh()
        #expect(index.entries.first { $0.id == id }?.match?.tmdbID == 7)
    }

    @Test func playedIsReportedOncePerPlayback() async {
        let source = FakeSource()
        let item = FakeSource.item("sintel", name: "Sintel.mkv")
        let session = PlaybackSession(fileID: item.entry.id, resumeFrom: 0, source: source, entry: item.entry, library: nil)
        await session.finish(seconds: 2990, duration: 3000)
        await session.tick(seconds: 3, duration: 3000)
        await session.finish(seconds: 2995, duration: 3000)
        await session.markWatched(seconds: 2996, duration: 3000)
        #expect(source.reports.map(\.event).filter { $0 == .played }.count == 1)
    }

    // MARK: Which source Play uses

    @Test func playsTheFirstSourceInSettingsOrderThenTheMostRecentlyPlayed() async {
        let item = FakeSource.item("dune", name: "Dune.mkv", known: KnownMatch(tmdbID: 693134, kind: .movie))
        let index = makeIndex(putio: Self.putio(), source: FakeSource(items: [item]))
        await index.refresh()
        let model = TitleModel(item: TitleModelTests.dune, catalog: Self.catalog(), library: index,
                               transfers: TransferMonitor(store: index.store, pollInterval: .seconds(3600)))

        let choices = model.playChoices()
        #expect(choices.map(\.sourceName) == ["put.io", "Fake server"])
        #expect(choices.map(\.entry.id) == [10, item.entry.id])
        // Nothing played yet: put.io first.
        #expect(model.action() == .play(choices[0].entry))

        index.noteProgress(fileID: item.entry.id, seconds: 10, now: Date())
        #expect(model.defaultChoice()?.entry.id == item.entry.id)

        index.noteProgress(fileID: 10, seconds: 600, now: Date().addingTimeInterval(60))
        #expect(model.defaultChoice()?.entry.id == 10)
        guard case let .resume(entry, seconds) = model.action() else { Issue.record("expected resume"); return }
        #expect(entry.id == 10 && seconds == 600)
    }

    @Test func aTitleInOneSourceHasOneChoiceAndNoneIsNotInLibrary() async {
        let index = makeIndex(putio: Self.putio(), source: FakeSource())
        await index.refresh()
        let model = TitleModel(item: TitleModelTests.dune, catalog: Self.catalog(), library: index,
                               transfers: TransferMonitor(store: index.store, pollInterval: .seconds(3600)))
        #expect(model.playChoices().count == 1)
        let other = TitleModel(item: movie(1, "Nothing"), catalog: Self.catalog(), library: index,
                               transfers: TransferMonitor(store: index.store, pollInterval: .seconds(3600)))
        #expect(other.action() == .get)
        #expect(other.defaultChoice() == nil)
    }
}
