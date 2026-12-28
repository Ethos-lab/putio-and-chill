import AMDBCore
import Testing
@testable import AMDBKit

@MainActor @Suite struct VersionsModelTests {
    static let releases = [
        makeRelease("a", seeders: 5, name: "X.2024.2160p.WEB"),
        makeRelease("b", seeders: 50, name: "X.2024.720p.WEB"),
        makeRelease("c", seeders: 20, name: "X.2024.1080p.WEB"),
    ]

    static func searcher() -> FakeSearcher {
        var pending = ReleaseSnapshot()
        pending.pendingProviders = ["yts", "tpb"]
        var done = ReleaseSnapshot()
        done.releases = releases
        done.failures = [ProviderFailure(providerID: "yts", error: .timeout(service: "yts"))]
        return FakeSearcher(snapshots: [pending, done])
    }

    @Test func streamsUntilComplete() async throws {
        let model = VersionsModel(query: .text("x"), searcher: Self.searcher(), playNow: [], completedHashes: [], minimumResolution: nil)
        model.start()
        #expect(model.isLoading)
        try await waitUntil { !model.isLoading }
        #expect(model.rows.map(\.name) == ["X.2024.720p.WEB", "X.2024.1080p.WEB", "X.2024.2160p.WEB"])
        #expect(model.failures.map(\.providerID) == ["yts"])
        #expect(model.availableResolutions == [.uhd2160, .fhd1080, .hd720])
    }

    /// Nothing found for a title without an IMDb id: say it was searched by name, and which sources failed.
    @Test func emptyStateExplainsNameSearchAndFailures() async throws {
        var done = ReleaseSnapshot()
        done.failures = [ProviderFailure(providerID: "knaben", error: .timeout(service: "knaben")),
                         ProviderFailure(providerID: "apibay", error: .timeout(service: "apibay"))]
        let query = MediaQuery.episode(imdbID: nil, title: "Monster: The Ed Gein Story", season: 1, episode: 1)
        let model = VersionsModel(query: query, searcher: FakeSearcher(snapshots: [done]), playNow: [], completedHashes: [],
                                  minimumResolution: nil)
        model.start()
        try await waitUntil { !model.isLoading }
        #expect(model.rows.isEmpty)
        #expect(model.emptyHint.contains("no IMDb id"))
        #expect(model.emptyHint.contains("Monster The Ed Gein Story S01E01"))
        #expect(model.failureSummary == "knaben and apibay didn't answer.")
        let withID = VersionsModel(query: .episode(imdbID: "tt1", title: "X", season: 1, episode: 1), searcher: FakeSearcher(snapshots: []),
                                   playNow: [], completedHashes: [], minimumResolution: nil)
        #expect(!withID.emptyHint.contains("IMDb"))
        #expect(withID.failureSummary == nil)
    }

    @Test func filterAndSort() async throws {
        let model = VersionsModel(query: .text("x"), searcher: Self.searcher(), playNow: [], completedHashes: [], minimumResolution: .fhd1080)
        model.start()
        try await waitUntil { !model.isLoading }
        // 1080p and higher.
        #expect(model.rows.map(\.name) == ["X.2024.1080p.WEB", "X.2024.2160p.WEB"])
        model.toggle(.uhd2160)
        #expect(model.rows.map(\.name) == ["X.2024.1080p.WEB"])
        model.toggle(.hd720)
        #expect(model.rows.map(\.name) == ["X.2024.720p.WEB", "X.2024.1080p.WEB"])
        model.showAll()
        model.sort = .quality
        #expect(model.rows.map(\.name).first == "X.2024.2160p.WEB" && model.rows.count == 3)
        // From All, one tap is just that one; taking it away again is All.
        model.toggle(.fhd1080)
        #expect(model.rows.map(\.name) == ["X.2024.1080p.WEB"])
        model.toggle(.fhd1080)
        #expect(model.rows.count == 3 && model.resolutions.isEmpty)
    }

    /// Nothing in the picked resolutions isn't "nothing found".
    @Test func saysHowManyTheFilterHides() async throws {
        let model = VersionsModel(query: .text("x"), searcher: Self.searcher(), playNow: [], completedHashes: [], minimumResolution: .uhd4320)
        model.start()
        try await waitUntil { !model.isLoading }
        #expect(model.rows.isEmpty && model.hiddenByResolution == 3)
        model.showAll()
        #expect(model.hiddenByResolution == 0)
    }

    @Test func flagsReleasesAlreadyInPutio() {
        let model = VersionsModel(query: .text("x"), searcher: Self.searcher(), playNow: [],
                                  completedHashes: [String(repeating: "c", count: 40)], minimumResolution: nil)
        #expect(model.isInPutio(Self.releases[2]))
        #expect(!model.isInPutio(Self.releases[0]))
    }

    /// An episode also lists its season's packs, under their own heading; a movie has none.
    @Test func episodeAlsoListsTheSeason() async throws {
        let episode = MediaQuery.episode(imdbID: "tt9", title: "Old Show", season: 2, episode: 5)
        let season = MediaQuery.season(imdbID: "tt9", title: "Old Show", season: 2)
        var packs = ReleaseSnapshot()
        packs.releases = [makeRelease("p", seeders: 80, name: "Old.Show.S02.1080p.WEB")]
        let searcher = FakeQuerySearcher([episode: ReleaseSnapshot(), season: packs])
        let model = VersionsModel(query: episode, searcher: searcher, playNow: [], completedHashes: [], minimumResolution: nil)
        model.start()
        try await waitUntil { !model.isLoading }
        #expect(model.rows.isEmpty)
        #expect(model.seasonRows.map(\.name) == ["Old.Show.S02.1080p.WEB"])
        #expect(Set(searcher.asked) == [episode, season])

        let movie = VersionsModel(query: .movie(imdbID: "tt1", title: "X", year: 2024), searcher: Self.searcher(), playNow: [],
                                  completedHashes: [], minimumResolution: nil)
        #expect(movie.seasonQuery == nil)
    }
}
