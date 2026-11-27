import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@MainActor @Suite struct MyListTests {
    @Test func toggleAddsNewestFirstRemovesAndPersists() async {
        let url = FileManager.default.temporaryDirectory.appending(path: "amdb-\(UUID().uuidString)/state.json")
        let list = MyList(store: LocalStore(fileURL: url))
        await list.load()
        await list.toggle(movie(1, "Dune"))
        await list.toggle(show(2, "Severance"))
        #expect(list.items.map(\.title) == ["Severance", "Dune"])
        #expect(list.contains(movie(1, "Dune")))
        #expect(!list.contains(CatalogItem(tmdbID: 1, mediaType: .tv, title: "Other")))
        await list.toggle(movie(1, "Dune"))
        #expect(list.items.map(\.title) == ["Severance"])

        let reloaded = MyList(store: LocalStore(fileURL: url))
        await reloaded.load()
        #expect(reloaded.items.map(\.tmdbID) == [2])
        #expect(reloaded.items.first?.catalogItem.mediaType == .tv)
    }
}

@MainActor @Suite struct SurpriseTests {
    @Test func moodsMapToGenresPerKind() {
        #expect(Mood.laugh.genreIDs(for: .movie) == [35])
        #expect(Mood.mindBending.genreIDs(for: .tv).contains(10765))
        #expect(Mood.anything.genreIDs(for: .movie).isEmpty)
    }

    @Test func aSeenPickIsReplacedAndSeenAlternativesGo() async {
        var catalog = FakeCatalog()
        catalog.discovered = (1...9).map { CatalogItem(tmdbID: $0, mediaType: .movie, title: "M\($0)", backdropPath: $0 == 5 ? nil : "/b\($0).jpg") }
        let surprise = SurpriseModel(catalog: catalog, random: { range in range.lowerBound })
        await surprise.roll(kind: .movie, mood: .anything)
        #expect(surprise.pick?.tmdbID == 1)
        #expect(surprise.alternatives.map(\.tmdbID) == [2, 3, 4, 6, 7, 8])
        surprise.refilter(seen: ["movie-1", "movie-3"])
        // The first unseen alternative takes the pick; the seen one goes; the same results top it up (5 has no picture).
        #expect(surprise.pick?.tmdbID == 2)
        #expect(surprise.alternatives.map(\.tmdbID) == [4, 6, 7, 8, 9])
        surprise.refilter(seen: ["movie-1", "movie-3"])
        #expect(surprise.pick?.tmdbID == 2, "nothing new seen: nothing changes")
    }

    @Test func seenCountsAtTheFirstRollToo() async {
        var catalog = FakeCatalog()
        catalog.discovered = (1...4).map { CatalogItem(tmdbID: $0, mediaType: .movie, title: "M\($0)", backdropPath: "/b\($0).jpg") }
        let surprise = SurpriseModel(catalog: catalog, seen: { ["movie-1", "movie-2"] }, random: { $0.lowerBound })
        await surprise.roll(kind: .movie, mood: .anything)
        #expect(surprise.pick?.tmdbID == 3)
        #expect(surprise.alternatives.map(\.tmdbID) == [4])
    }

    @Test func admitFiltersBeforeThePick() async {
        var catalog = FakeCatalog()
        catalog.discovered = (1...4).map { CatalogItem(tmdbID: $0, mediaType: .movie, title: "M\($0)", backdropPath: "/b\($0).jpg") }
        let surprise = SurpriseModel(catalog: catalog, admit: { items in items.filter { $0.tmdbID.isMultiple(of: 2) } },
                                     random: { $0.lowerBound })
        await surprise.roll(kind: .movie, mood: .anything)
        #expect(surprise.pick?.tmdbID == 2)
        #expect(surprise.alternatives.map(\.tmdbID) == [4])
    }

    @Test func blastIsNeverRefiltered() async {
        let seen = [watched(1, "Heat", rating: 9), watched(2, "Arrival", rating: 9)]
        let blast = SurpriseModel(catalog: FakeCatalog(), mode: .blast, watched: { seen }, random: { $0.lowerBound })
        await blast.roll(kind: .movie, mood: .anything)
        let pick = blast.pick?.tmdbID
        blast.refilter(seen: ["movie-1", "movie-2"])
        #expect(blast.pick?.tmdbID == pick)
    }

    @Test func rollsAPickAndAvoidsImmediateRepeats() async {
        var catalog = FakeCatalog()
        catalog.discovered = [movie(1, "A"), movie(2, "B")]
        let surprise = SurpriseModel(catalog: catalog, random: { range in range.lowerBound })
        await surprise.roll(kind: .movie, mood: .laugh)
        let first = surprise.pick?.tmdbID
        await surprise.roll(kind: .movie, mood: .laugh)
        #expect(first != nil)
        #expect(surprise.pick?.tmdbID != first)
    }

    @Test func offersAlternativesAndSwapsThem() async {
        var catalog = FakeCatalog()
        catalog.discovered = (1...9).map { CatalogItem(tmdbID: $0, mediaType: .movie, title: "M\($0)", backdropPath: $0 == 5 ? nil : "/b\($0).jpg") }
        let surprise = SurpriseModel(catalog: catalog, random: { range in range.lowerBound })
        await surprise.roll(kind: .movie, mood: .anything)
        #expect(surprise.pick?.tmdbID == 1)
        #expect(surprise.alternatives.map(\.tmdbID) == [2, 3, 4, 6, 7, 8])
        surprise.choose(surprise.alternatives[2])
        #expect(surprise.pick?.tmdbID == 4)
        #expect(surprise.alternatives.map(\.tmdbID) == [2, 3, 1, 6, 7, 8])
    }

    @Test func emptyResultsLeaveNoPick() async {
        let surprise = SurpriseModel(catalog: FakeCatalog(), random: { $0.lowerBound })
        await surprise.roll(kind: .tv, mood: .scare)
        #expect(surprise.pick == nil)
        #expect(surprise.isEmpty)
    }

    private func watched(_ id: Int, _ title: String, genres: [Int] = [], rating: Int? = nil, seen: Date? = nil,
                         finished: Bool = true) -> WatchedTitle {
        WatchedTitle(title: FeedTitle(CatalogItem(tmdbID: id, mediaType: .movie, title: title, backdropPath: "/b\(id).jpg", genreIDs: genres)),
                     rating: rating, lastSeen: seen, finished: finished)
    }

    @Test func surpriseNeverPicksWhatWasWatched() async {
        var catalog = FakeCatalog()
        catalog.discovered = (1...5).map { CatalogItem(tmdbID: $0, mediaType: .movie, title: "M\($0)", backdropPath: "/b\($0).jpg") }
        // Only started here counts too: it's in the played list.
        let seen = [watched(1, "M1"), watched(2, "M2"), watched(3, "M3", finished: false)]
        let surprise = SurpriseModel(catalog: catalog, watched: { seen }, random: { $0.lowerBound })
        await surprise.roll(kind: .movie, mood: .anything)
        #expect(surprise.pick?.tmdbID == 4)
        #expect(surprise.alternatives.map(\.tmdbID) == [5])
    }

    @Test func blastPicksWatchedFavoritesForTheMood() async {
        let now = Date()
        let longAgo = now.addingTimeInterval(-3 * 365 * 24 * 3600)
        let seen = [watched(1, "Heat", genres: [80, 53], rating: 9, seen: longAgo),
                    watched(2, "Arrival", genres: [878], rating: 9, seen: longAgo),
                    watched(3, "Se7en", genres: [53], rating: 5, seen: longAgo),
                    watched(4, "Collateral", genres: [53], rating: 8, seen: now),
                    watched(5, "Drive", genres: [53], finished: false)]
        let blast = SurpriseModel(catalog: FakeCatalog(), mode: .blast, watched: { seen }, now: { now }, random: { $0.lowerBound })
        await blast.roll(kind: .movie, mood: .thrill)
        // Rated 7+ and not seen in the last year first; then the rest of the mood; never one only started.
        #expect(blast.pick?.tmdbID == 1)
        #expect(blast.alternatives.map(\.tmdbID) == [3, 4])
        #expect(blast.note(for: blast.pick!) == "You rated it 9 in \(Calendar.current.component(.year, from: longAgo))")
        #expect(!blast.knowsNothing)
    }

    @Test func blastWithNothingWatchedSaysSo() async {
        let blast = SurpriseModel(catalog: FakeCatalog(), mode: .blast, watched: { [] }, random: { $0.lowerBound })
        await blast.roll(kind: .movie, mood: .anything)
        #expect(blast.pick == nil)
        #expect(blast.isEmpty)
        #expect(blast.knowsNothing)
    }

    @Test func blastNotes() {
        let date = DateComponents(calendar: .current, year: 2019, month: 6, day: 1).date
        #expect(SurpriseModel.note(watched(1, "A", rating: 8, seen: date)) == "You rated it 8 in 2019")
        #expect(SurpriseModel.note(watched(1, "A", rating: 8)) == "You rated it 8")
        #expect(SurpriseModel.note(watched(1, "A", seen: date)) == "You watched it in 2019")
        #expect(SurpriseModel.note(watched(1, "A")) == "You've seen it")
    }

    @Test func surprisePicksAreRatedAtLeastSixAndAHalf() async {
        let calls = DiscoverCalls()
        var catalog = FakeCatalog()
        catalog.discovered = [movie(1, "Arrival")]
        catalog.discoverCalls = calls
        await SurpriseModel(catalog: catalog, random: { $0.lowerBound }).roll(kind: .movie, mood: .anything)
        #expect(!calls.all.isEmpty)
        #expect(calls.all.allSatisfy { $0.minRating == 6.5 && $0.minVotes == 500 })
    }
}
