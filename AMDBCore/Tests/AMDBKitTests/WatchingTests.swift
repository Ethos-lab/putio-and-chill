import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@Suite struct SmartPickerTests {
    func rel(_ hash: Character, _ res: Resolution, gb: Double, seeders: Int) -> Release {
        var r = makeRelease(hash, seeders: seeders, name: "X.2024.\(res.label).WEB")
        r.sizeBytes = Int64(gb * 1_000_000_000)
        r.parsed.resolution = res
        return r
    }

    @Test func picksPreferredResolutionUnderSizeWithMostSeeders() {
        let releases = [rel("a", .fhd1080, gb: 12, seeders: 900), rel("b", .fhd1080, gb: 3, seeders: 400),
                        rel("c", .fhd1080, gb: 2, seeders: 600), rel("d", .uhd2160, gb: 8, seeders: 5000)]
        let rule = SmartGetRule(resolution: 1080, maxSizeGB: 10)
        #expect(SmartPicker.pick(releases, rule: rule)?.infoHash == String(repeating: "c", count: 40))
    }

    @Test func fallsBackToNextBestResolutionThenAnything() {
        let only720 = [rel("a", .hd720, gb: 1, seeders: 50), rel("b", .sd480, gb: 0.7, seeders: 80)]
        #expect(SmartPicker.pick(only720, rule: SmartGetRule(resolution: 1080, maxSizeGB: 10))?.parsed.resolution == .hd720)
        let only4K = [rel("a", .uhd2160, gb: 9, seeders: 50)]
        #expect(SmartPicker.pick(only4K, rule: SmartGetRule(resolution: 1080, maxSizeGB: 10))?.parsed.resolution == .uhd2160)
    }

    @Test func ignoresDeadAndOversizedReleases() {
        let releases = [rel("a", .fhd1080, gb: 3, seeders: 0), rel("b", .fhd1080, gb: 30, seeders: 999)]
        #expect(SmartPicker.pick(releases, rule: SmartGetRule(resolution: 1080, maxSizeGB: 10)) == nil)
    }

    @Test func bestQualityRulePrefers4K() {
        let releases = [rel("a", .fhd1080, gb: 3, seeders: 900), rel("b", .uhd2160, gb: 18, seeders: 100)]
        #expect(SmartPicker.pick(releases, rule: SmartGetRule(resolution: 2160, maxSizeGB: nil))?.parsed.resolution == .uhd2160)
    }
}

@Suite struct LanguageMatcherTests {
    @Test func matchesTwoAndThreeLetterCodes() {
        let available: [String?] = ["en", "fas", nil, "spa"]
        #expect(LanguageMatcher.bestIndex(available: available, preferred: "fa") == 1)
        #expect(LanguageMatcher.bestIndex(available: available, preferred: "es") == 3)
        #expect(LanguageMatcher.bestIndex(available: ["en-US", "fr"], preferred: "en") == 0)
        #expect(LanguageMatcher.bestIndex(available: ["per"], preferred: "fa") == 0)
        #expect(LanguageMatcher.bestIndex(available: available, preferred: "de") == nil)
    }

    @Test func makesAPlaylistLanguageCode() {
        #expect(LanguageMatcher.code("eng") == "en")
        #expect(LanguageMatcher.code("pt-BR") == "pt")
        #expect(LanguageMatcher.code("per") == "fa")
        // put.io sometimes gives only the language's name.
        #expect(LanguageMatcher.code("English") == "en")
        #expect(LanguageMatcher.code("Persian") == "fa")
        #expect(LanguageMatcher.code("") == "")
        #expect(LanguageMatcher.code("Elvish") == "")
    }
}

@Suite struct SettingsCompatibilityTests {
    @Test func olderSettingsKeepValuesAndGainNewDefaults() throws {
        let defaults = testDefaults()
        let old = #"{"sources":[{"id":"yts","name":"YTS","enabled":false,"baseURL":"https://x"}],"defaultResolution":720,"autoPlayCountdown":false}"#
        defaults.set(Data(old.utf8), forKey: "amdb.settings")
        let settings = AppSettings.load(from: defaults)
        #expect(settings.source("yts")?.enabled == false)
        #expect(settings.defaultResolution == 720)
        #expect(!settings.autoPlayCountdown)
        #expect(settings.autoPlayNextEpisode)
        #expect(settings.smartGet == SmartGetRule.recommended)
        #expect(settings.oneTapGet)
        #expect(settings.subtitleLanguage == nil)
    }
}

@MainActor @Suite struct SmartGetFlowTests {
    func app(snapshots: [ReleaseSnapshot], putio: FakePutio) -> AppModel {
        let factory = ServiceFactory(makePutio: { _ in putio }, makeCatalog: { _ in FakeCatalog() },
                                     makeProvider: { _ in nil })
        let model = AppModel(tokens: InMemoryTokenStore([.putio: "p", .tmdb: "t"]), defaults: testDefaults(),
                             store: LocalStore(fileURL: nil), factory: factory)
        model.overrideReleaseSearcher(FakeSearcher(snapshots: snapshots))
        return model
    }

    var target: TransferTarget {
        TransferTarget(tmdbID: 1, kind: .movie, title: "X", posterPath: nil, backdropPath: nil, season: nil, episode: nil)
    }

    @Test func sendsTheBestMatch() async {
        var done = ReleaseSnapshot()
        var good = makeRelease("c", seeders: 600, name: "X.2024.1080p.WEB")
        good.sizeBytes = 2_000_000_000
        done.releases = [makeRelease("a", seeders: 5, name: "X.2024.720p.WEB"), good]
        let putio = FakePutio()
        // Room for it on put.io (a release that doesn't fit isn't sent: MakeRoomFlowTests).
        putio.disk = .init(avail: 100_000_000_000, size: 1_000_000_000_000, used: 900_000_000_000)
        let model = app(snapshots: [done], putio: putio)
        let result = await model.smartGet(.movie(imdbID: "tt1", title: "X", year: 2024), target: target)
        model.transfers.stop()
        guard case let .sent(release) = result else { Issue.record("expected sent, got \(result)"); return }
        #expect(release.infoHash == String(repeating: "c", count: 40))
        #expect(putio.added.count == 1)
    }

    @Test func reportsNoMatchWithoutSending() async {
        var done = ReleaseSnapshot()
        done.releases = [makeRelease("a", seeders: 0, name: "X.2024.1080p.WEB")]
        let putio = FakePutio()
        let model = app(snapshots: [done], putio: putio)
        let result = await model.smartGet(.movie(imdbID: "tt1", title: "X", year: 2024), target: target)
        #expect(result == .noMatch(NoMatchReason(subject: "X", found: 1, leftovers: .init(dead: 1), limitGB: 10)))
        #expect(putio.added.isEmpty)
    }
}

@Suite struct NoMatchReasonTests {
    func rel(_ hash: Character, seeders: Int, gb: Double = 2, name: String = "X.2024.1080p.WEB") -> Release {
        var r = makeRelease(hash, seeders: seeders, name: name)
        r.sizeBytes = Int64(gb * 1_000_000_000)
        return r
    }

    @Test func countsWhyReleasesAreLeftOut() {
        let releases = [rel("a", seeders: 0), rel("b", seeders: 0), rel("c", seeders: 40, gb: 30),
                        rel("d", seeders: 9, name: "X.2024.1080p.BluRay.iso"), rel("e", seeders: 9)]
        #expect(SmartPicker.leftovers(releases, rule: .recommended)
            == .init(dead: 2, tooBig: 1, notStreamable: 1, fakes: 0))
    }

    @Test func saysWhy() {
        #expect(NoMatchReason(subject: "S02E05", found: 0).message == "No source has S02E05.")
        #expect(NoMatchReason(subject: "S02E05", found: 0, unanswered: ["knaben", "eztv"]).message
            == "Nothing found for S02E05, and knaben and eztv didn't answer. Check your connection or VPN, then try again.")
        #expect(NoMatchReason(subject: "S02E05", found: 3, leftovers: .init(dead: 2, tooBig: 1), limitGB: 10).message
            == "Found 3 versions of S02E05, but none can be used: 2 have no seeders, 1 is over your 10 GB limit.")
        #expect(NoMatchReason(subject: "X", found: 1, leftovers: .init(fakes: 1), unanswered: ["apibay"]).message
            == "Found 1 version of X, but none can be used: 1 looks fake. apibay didn't answer.")
        #expect(NoMatchReason(subject: "S01E01", found: 0, seasonChecked: true).message
            == "No source has S01E01. No usable season pack either.")
        #expect(NoMatchReason.subject(of: .episode(imdbID: nil, title: "X", season: 2, episode: 5)) == "S02E05")
    }

    @Test func packOnlyWhenClearlyBetter() {
        #expect(SeasonFallback.isWeak(nil))
        #expect(SeasonFallback.isWeak(rel("a", seeders: 4)))
        #expect(!SeasonFallback.isWeak(rel("a", seeders: 5)))
        #expect(SeasonFallback.prefersPack(rel("p", seeders: 1), over: nil))
        #expect(SeasonFallback.prefersPack(rel("p", seeders: 6), over: rel("a", seeders: 2)))
        #expect(!SeasonFallback.prefersPack(rel("p", seeders: 5), over: rel("a", seeders: 2)))
    }

    @Test func packLimitIsPerEpisode() {
        #expect(SeasonFallback.packRule(.recommended, episodes: 8).maxSizeGB == 80)
        #expect(SeasonFallback.packRule(.recommended, episodes: nil).maxSizeGB == nil)
        #expect(SeasonFallback.packRule(SmartGetRule(resolution: 1080, maxSizeGB: nil), episodes: 8).maxSizeGB == nil)
    }

    @Test func offerWordsTheQuestion() {
        var pack = rel("p", seeders: 180, gb: 12.4, name: "X.S01.1080p.WEB")
        pack.sizeBytes = 12_400_000_000
        let missing = SeasonOffer(pack: pack, episode: nil, season: 1, episodeNumber: 1)
        #expect(missing.title == "Episode 1 isn't available. Download all of Season 1 instead?")
        #expect(missing.detail.hasSuffix("180 seeders"))
        let weak = SeasonOffer(pack: pack, episode: rel("a", seeders: 2), season: 1, episodeNumber: 1)
        #expect(weak.title == "Episode 1 has only 2 seeders and may not finish. Download all of Season 1 instead?")
    }
}

@MainActor @Suite struct SeasonFallbackFlowTests {
    let episodeQuery = MediaQuery.episode(imdbID: "tt9", title: "Old Show", season: 1, episode: 1)
    let seasonQuery = MediaQuery.season(imdbID: "tt9", title: "Old Show", season: 1)
    var target: TransferTarget {
        TransferTarget(tmdbID: 9, kind: .tv, title: "Old Show", posterPath: nil, backdropPath: nil, season: 1, episode: 1)
    }

    func snapshot(_ releases: [Release], failures: [String] = []) -> ReleaseSnapshot {
        var s = ReleaseSnapshot()
        s.releases = releases
        s.failures = failures.map { ProviderFailure(providerID: $0, error: .transport("down")) }
        return s
    }

    func release(_ hash: Character, seeders: Int, name: String, gb: Double = 1) -> Release {
        var r = makeRelease(hash, seeders: seeders, name: name)
        r.sizeBytes = Int64(gb * 1_000_000_000)
        return r
    }

    func app(_ searcher: FakeQuerySearcher, putio: FakePutio) -> AppModel {
        let factory = ServiceFactory(makePutio: { _ in putio }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil })
        let model = AppModel(tokens: InMemoryTokenStore([.putio: "p", .tmdb: "t"]), defaults: testDefaults(),
                             store: LocalStore(fileURL: nil), factory: factory)
        model.overrideReleaseSearcher(searcher)
        putio.disk = .init(avail: 900_000_000_000, size: 1_000_000_000_000, used: 100_000_000_000)
        return model
    }

    @Test func missingEpisodeOffersTheSeasonWithoutSending() async {
        let pack = release("p", seeders: 180, name: "Old.Show.S01.1080p.WEB", gb: 12)
        let searcher = FakeQuerySearcher([episodeQuery: snapshot([]), seasonQuery: snapshot([pack])])
        let putio = FakePutio()
        let model = app(searcher, putio: putio)
        let result = await model.smartGet(episodeQuery, target: target, seasonEpisodes: 10)
        model.transfers.stop()
        #expect(result == .seasonOffer(SeasonOffer(pack: pack, episode: nil, season: 1, episodeNumber: 1)))
        #expect(putio.added.isEmpty)
    }

    @Test func weakEpisodeOffersAMuchBetterPack() async {
        let weak = release("a", seeders: 2, name: "Old.Show.S01E01.720p.HDTV")
        let pack = release("p", seeders: 9, name: "Old.Show.S01.720p.HDTV", gb: 8)
        let searcher = FakeQuerySearcher([episodeQuery: snapshot([weak]), seasonQuery: snapshot([pack])])
        let model = app(searcher, putio: FakePutio())
        let result = await model.smartGet(episodeQuery, target: target, seasonEpisodes: 10)
        model.transfers.stop()
        #expect(result == .seasonOffer(SeasonOffer(pack: pack, episode: weak, season: 1, episodeNumber: 1)))
    }

    @Test func weakEpisodeIsSentWhenThePackIsntMuchBetter() async {
        let weak = release("a", seeders: 2, name: "Old.Show.S01E01.720p.HDTV")
        let pack = release("p", seeders: 4, name: "Old.Show.S01.720p.HDTV", gb: 8)
        let searcher = FakeQuerySearcher([episodeQuery: snapshot([weak]), seasonQuery: snapshot([pack])])
        let putio = FakePutio()
        let model = app(searcher, putio: putio)
        let result = await model.smartGet(episodeQuery, target: target, seasonEpisodes: 10)
        model.transfers.stop()
        #expect(result == .sent(weak))
        #expect(putio.added.map(\.url) == [weak.link])
    }

    @Test func healthyEpisodeNeverLooksAtTheSeason() async {
        let good = release("a", seeders: 50, name: "Old.Show.S01E01.1080p.WEB")
        let searcher = FakeQuerySearcher([episodeQuery: snapshot([good])])
        let model = app(searcher, putio: FakePutio())
        let result = await model.smartGet(episodeQuery, target: target)
        model.transfers.stop()
        #expect(result == .sent(good))
        #expect(searcher.asked == [episodeQuery])
    }

    @Test func packOverItsLimitIsntOffered() async {
        let pack = release("p", seeders: 180, name: "Old.Show.S01.2160p.WEB", gb: 120)
        let searcher = FakeQuerySearcher([episodeQuery: snapshot([]), seasonQuery: snapshot([pack])])
        let model = app(searcher, putio: FakePutio())
        let result = await model.smartGet(episodeQuery, target: target, seasonEpisodes: 10)
        model.transfers.stop()
        #expect(result == .noMatch(NoMatchReason(subject: "S01E01", found: 0, limitGB: 10, seasonChecked: true)))
    }

    @Test func noSourcesAnsweringIsSaid() async {
        let searcher = FakeQuerySearcher([episodeQuery: snapshot([], failures: ["knaben", "eztv"])])
        let model = app(searcher, putio: FakePutio())
        guard case let .noMatch(reason) = await model.smartGet(episodeQuery, target: target) else {
            Issue.record("expected noMatch"); return
        }
        model.transfers.stop()
        #expect(reason.message.hasPrefix("Nothing found for S01E01, and knaben and eztv didn't answer."))
        #expect(reason.message.hasSuffix("No usable season pack either."))
    }
}
