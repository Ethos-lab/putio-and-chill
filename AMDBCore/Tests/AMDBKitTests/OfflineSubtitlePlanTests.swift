import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@MainActor @Suite struct OfflineSubtitlePlanTests {
    static let tracks = [PutioSubtitle(key: "fa1", language: "Persian", languageCode: "per", source: "folder"),
                         PutioSubtitle(key: "en1", language: "English", languageCode: "eng", source: "mkv")]

    @Test func putioIsUsedForALanguageItHasOthersGoToOpenSubtitles() {
        let plan = OfflineSubtitlePlan.languages(profile: ["fa", "de", "en"], saved: [], putioTracks: Self.tracks)
        #expect(plan.fromPutio.map(\.key) == ["fa1", "en1"])
        #expect(plan.fromOpenSubtitles == ["de"])
    }

    @Test func savedLanguagesAreLeftOut() {
        let plan = OfflineSubtitlePlan.languages(profile: ["fa", "de", "en"], saved: ["eng", "de"], putioTracks: Self.tracks)
        #expect(plan.fromPutio.map(\.key) == ["fa1"])
        #expect(plan.fromOpenSubtitles.isEmpty)
    }

    @Test func eachLanguageOnceInTheProfilesOrder() {
        let plan = OfflineSubtitlePlan.languages(profile: ["fr", "pt-BR", "fr", "pt"], saved: [], putioTracks: [])
        #expect(plan.fromOpenSubtitles == ["fr", "pt"])
    }

    @Test func noLanguagesMeansOff() {
        #expect(OfflineSubtitleState.languages(profile: []).isEmpty)
        #expect(OfflineSubtitleState.languages(profile: [" "]).isEmpty)
        #expect(OfflineSubtitleState.languages(profile: ["fa", " "]) == ["fa"])
    }

    @Test func aLanguageIsTriedSevenDaysThenLeftAlone() {
        #expect(OfflineSubtitlePlan.stillTried(["de", "fr"], tries: ["de": 7, "fr": 6]) == ["fr"])
        #expect(OfflineSubtitlePlan.stillTried(["de"], tries: [:]) == ["de"])
    }

    @Test func missingLanguagesAreTriedOncePerDay() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let morning = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(OfflineSubtitlePlan.mayRetry(triedAt: nil, now: morning, calendar: calendar))
        #expect(!OfflineSubtitlePlan.mayRetry(triedAt: morning, now: morning.addingTimeInterval(60), calendar: calendar))
        #expect(OfflineSubtitlePlan.mayRetry(triedAt: morning, now: morning.addingTimeInterval(30 * 3600), calendar: calendar))
    }

    @Test func openSubtitlesIsNotAskedOnTheDayItSaidTheDownloadsWereUsedUp() {
        let reached = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(OfflineSubtitlePlan.mayAskOpenSubtitles(quotaReachedAt: nil, now: reached))
        #expect(!OfflineSubtitlePlan.mayAskOpenSubtitles(quotaReachedAt: reached, now: reached.addingTimeInterval(60)))
        #expect(OfflineSubtitlePlan.mayAskOpenSubtitles(quotaReachedAt: reached, now: reached.addingTimeInterval(25 * 3600)))
    }

    @Test func bestResultIsMadeForTheFileThenTrustedThenPopular() {
        let plain = SubtitleResult(fileID: 1, language: "en", release: "a", downloads: 900)
        let trusted = SubtitleResult(fileID: 2, language: "en", release: "b", downloads: 5, trusted: true)
        let exact = SubtitleResult(fileID: 3, language: "en", release: "c", downloads: 1, hashMatch: true)
        let machine = SubtitleResult(fileID: 4, language: "en", release: "d", downloads: 9000, machineTranslated: true)
        #expect(OfflineSubtitlePlan.best([plain, trusted, exact, machine])?.fileID == 3)
        #expect(OfflineSubtitlePlan.best([plain, trusted, machine])?.fileID == 2)
        #expect(OfflineSubtitlePlan.best([plain, machine])?.fileID == 1)
        #expect(OfflineSubtitlePlan.best([]) == nil)
    }
}

private final class FakeOpenSubtitles: SubtitleService, @unchecked Sendable {
    private let lock = NSLock()
    private var searchesStore: [SubtitleSearch] = []
    private var downloadsStore: [Int] = []
    var quotaReached = false
    /// Searches fail as when the device is offline.
    var offline = false
    /// Runs inside a download, to change things while it is in flight.
    var duringDownload: (@MainActor () async -> Void)?
    private var attemptsStore = 0
    var downloadAttempts: Int { lock.withLock { attemptsStore } }
    var searches: [SubtitleSearch] { lock.withLock { searchesStore } }
    var downloads: [Int] { lock.withLock { downloadsStore } }
    /// Language → file id.
    static let ids = ["de": 11, "fr": 12, "es": 13]

    func search(_ search: SubtitleSearch) async throws -> [SubtitleResult] {
        lock.withLock { searchesStore.append(search) }
        if offline { throw URLError(.notConnectedToInternet) }
        guard let language = search.languages.first, let id = Self.ids[language] else { return [] }
        return [SubtitleResult(fileID: id, language: language, release: "Release.\(language)", downloads: 10)]
    }
    func download(fileID: Int, login: OpenSubtitlesLogin?) async throws -> SubtitleDownload {
        lock.withLock { attemptsStore += 1 }
        await duringDownload?()
        if quotaReached { throw OpenSubtitlesError.quotaReached }
        lock.withLock { downloadsStore.append(fileID) }
        return SubtitleDownload(link: URL(string: "https://dl.test/\(fileID).srt")!, remaining: 4)
    }
    func text(at link: URL) async throws -> String { "1\n00:00:01,000 --> 00:00:03,000\nHello \(link.lastPathComponent)\n" }
    func login(username: String, password: String) async throws -> OpenSubtitlesLogin {
        OpenSubtitlesLogin(token: "JWT", allowedDownloads: 20)
    }
}

@MainActor @Suite struct OfflineSubtitleSavingTests {
    static let day = Date(timeIntervalSince1970: 1_800_000_000)

    fileprivate func makeApp(_ putio: FakePutio, _ service: FakeOpenSubtitles, store: LocalStore = LocalStore(fileURL: nil),
                 cache: SubtitleFileCache = SubtitleFileCache(directory: nil)) -> AppModel {
        let factory = ServiceFactory(makePutio: { _ in putio }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil },
                                     makeSubtitles: { _ in service })
        return AppModel(tokens: InMemoryTokenStore([.putio: "p", .tmdb: "t", .opensubtitles: "k"]), defaults: testDefaults(),
                        store: store, factory: factory, subtitleCache: cache)
    }

    func finish(_ app: AppModel, languages: [String], fileID: Int64 = 7) async {
        await app.downloads.upsert(DownloadRecord(
            fileID: fileID, title: "Heat", posterPath: nil, tmdbID: 949, kind: .movie, season: nil, episode: nil,
            state: .done(relativePath: "Library/Originals/\(fileID).mkv"),
            subtitles: OfflineSubtitleState(languages: languages, fileName: "Heat.1995.mkv", fileSize: 1_000_000)))
    }

    static let tracks = [PutioSubtitle(key: "fa1", language: "Persian", languageCode: "per", source: "folder"),
                         PutioSubtitle(key: "en1", language: "English", languageCode: "eng", source: "mkv")]

    @Test func putioTracksInTheProfilesLanguagesOnly() async {
        let putio = FakePutio()
        putio.subtitleTracks = Self.tracks + [PutioSubtitle(key: "ja1", language: "Japanese", languageCode: "jpn", source: "mkv")]
        let cache = SubtitleFileCache(directory: nil)
        let service = FakeOpenSubtitles()
        let app = makeApp(putio, service, cache: cache)
        await finish(app, languages: ["en", "fa"])
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        #expect(cache.readPutio(fileID: 7, key: "en1") != nil)
        #expect(cache.readPutio(fileID: 7, key: "fa1") != nil)
        #expect(cache.readPutio(fileID: 7, key: "ja1") == nil)
        #expect(service.searches.isEmpty)
        #expect(service.downloads.isEmpty)
    }

    @Test func putioIsPreferredOverOpenSubtitles() async {
        let putio = FakePutio()
        putio.subtitleTracks = [PutioSubtitle(key: "de1", language: "German", languageCode: "ger", source: "opensubtitles")]
        let service = FakeOpenSubtitles()
        let app = makeApp(putio, service)
        await finish(app, languages: ["de"])
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        #expect(service.searches.isEmpty)
        #expect(service.downloads.isEmpty)
    }

    @Test func missingLanguagesComeFromOpenSubtitlesByHashThenSavedBesideTheOthers() async {
        let putio = FakePutio()
        putio.subtitleTracks = Self.tracks
        let cache = SubtitleFileCache(directory: nil)
        let service = FakeOpenSubtitles()
        let store = LocalStore(fileURL: nil)
        let app = makeApp(putio, service, store: store, cache: cache)
        await finish(app, languages: ["en", "de"])
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        #expect(service.downloads == [11])
        #expect(service.searches.first?.tmdbID == 949)
        #expect(service.searches.first?.languages == ["de"])
        let saved = OfflineSubtitleSaver.savedTracks(fileID: 7, cache: cache)
        #expect(Set(saved.map(\.key)) == ["en1", "ost-11"])
        // The first of the profile's languages that is saved is switched on.
        #expect(await store.snapshot.subtitleChoices[7]?.putioKey == "en1")
        #expect(await app.downloads.record(fileID: 7)?.subtitles?.triedAt == nil)
    }

    @Test func theSearchCarriesTheFilesHash() async {
        let service = FakeOpenSubtitles()
        let saver = OfflineSubtitleSaver(putio: nil, service: service, hasher: { "abc123" }, cache: SubtitleFileCache(directory: nil),
                                         store: LocalStore(fileURL: nil), gate: OpenSubtitlesGate())
        let context = SubtitleContext(fileID: 9, fileName: "Severance.S02E03.mkv", title: "Severance", tmdbID: 95396, kind: .tv,
                                      season: 2, episode: 3)
        let outcome = await saver.save(context, languages: ["de"], mayAskOpenSubtitles: { true })
        #expect(service.searches.first == SubtitleSearch(tmdbID: 95396, kind: .tv, season: 2, episode: 3, query: nil,
                                                         languages: ["de"], movieHash: "abc123"))
        #expect(outcome.missing.isEmpty)
    }

    @Test func theOfflinePlayerListsEverythingSaved() async {
        let putio = FakePutio()
        putio.subtitleTracks = Self.tracks
        let cache = SubtitleFileCache(directory: nil)
        let app = makeApp(putio, FakeOpenSubtitles(), cache: cache)
        await finish(app, languages: ["en", "de"])
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        // put.io can't be reached: the list comes from the device.
        let offline = SubtitleFinder(context: SubtitleContext(fileID: 7, fileName: "Heat.mkv", title: "Heat", tmdbID: 949, kind: .movie,
                                                              season: nil, episode: nil),
                                     service: nil, putio: PutioSubtitleSource(list: { throw URLError(.notConnectedToInternet) }, text: { _ in throw URLError(.notConnectedToInternet) }),
                                     store: LocalStore(fileURL: nil), cache: cache, language: "en")
        await offline.restore()
        #expect(Set(offline.putioTracks.map(\.key)) == ["en1", "ost-11"])
    }

    @Test func deletingTheDownloadsSubtitlesTakesTheOpenSubtitlesOnesToo() async {
        let cache = SubtitleFileCache(directory: nil)
        let app = makeApp(FakePutio(), FakeOpenSubtitles(), cache: cache)
        await finish(app, languages: ["de"])
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        #expect(!OfflineSubtitleSaver.savedTracks(fileID: 7, cache: cache).isEmpty)
        app.removeOfflineSubtitles(fileID: 7)
        #expect(OfflineSubtitleSaver.savedTracks(fileID: 7, cache: cache).isEmpty)
    }

    @Test func quotaStopsOpenSubtitlesForTheDayButPutioStillSaves() async {
        let putio = FakePutio()
        putio.subtitleTracks = Self.tracks
        let cache = SubtitleFileCache(directory: nil)
        let service = FakeOpenSubtitles()
        service.quotaReached = true
        let app = makeApp(putio, service, cache: cache)
        await finish(app, languages: ["de", "fr", "en"])
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        // Stopped at the first refusal: fr wasn't searched or downloaded.
        #expect(service.searches.map { $0.languages.first } == ["de"])
        #expect(OfflineSubtitleSaver.savedTracks(fileID: 7, cache: cache).map(\.key) == ["en1"])
        #expect(app.downloads.record(fileID: 7)?.subtitles?.triedAt == Self.day)
        // Later the same (UTC) day, even a first run doesn't ask OpenSubtitles.
        service.quotaReached = false
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day.addingTimeInterval(3600))
        #expect(service.searches.count == 1)
        #expect(service.downloads.isEmpty)
    }

    @Test func retriesAtMostOncePerDayAndTheNextDayCompletesIt() async {
        let putio = FakePutio()
        putio.subtitleTracks = Self.tracks
        let cache = SubtitleFileCache(directory: nil)
        let service = FakeOpenSubtitles()
        service.quotaReached = true
        let app = makeApp(putio, service, cache: cache)
        await finish(app, languages: ["de", "en"])
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        service.quotaReached = false
        // Same day, next launch: tried today already.
        await app.retryOfflineSubtitles(now: Self.day.addingTimeInterval(60))
        #expect(service.downloads.isEmpty)
        // The day after: tried again, and now it's complete.
        await app.retryOfflineSubtitles(now: Self.day.addingTimeInterval(30 * 3600))
        #expect(service.downloads == [11])
        // Nothing missing any more: later launches ask nobody.
        let searches = service.searches.count
        await app.retryOfflineSubtitles(now: Self.day.addingTimeInterval(80 * 3600))
        #expect(service.searches.count == searches)
    }

    @Test func downloadsWithoutSubtitleSettingsSaveNothing() async {
        let putio = FakePutio()
        putio.subtitleTracks = Self.tracks
        let cache = SubtitleFileCache(directory: nil)
        let app = makeApp(putio, FakeOpenSubtitles(), cache: cache)
        await app.downloads.upsert(DownloadRecord(fileID: 7, title: "Heat", posterPath: nil, tmdbID: 949, kind: .movie, season: nil,
                                                  episode: nil, state: .done(relativePath: "Library/Originals/7.mkv")))
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        #expect(cache.readPutioList(fileID: 7) == nil)
    }

    @Test func offSavesNothingAndSpendsNoQuota() async {
        let putio = FakePutio()
        putio.subtitleTracks = Self.tracks
        let cache = SubtitleFileCache(directory: nil)
        let service = FakeOpenSubtitles()
        let app = makeApp(putio, service, cache: cache)
        await finish(app, languages: [])
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        #expect(cache.readPutioList(fileID: 7) == nil)
        #expect(service.searches.isEmpty)
        #expect(service.downloadAttempts == 0)
        // A profile set to Off at start records no languages.
        var settings = app.settings
        settings.subtitleLanguages = []
        app.updateSettings(settings)
        #expect(app.offlineSubtitleState(fileName: nil, fileSize: nil).languages.isEmpty)
    }

    @Test func aDownloadRemovedWhileItsSubtitlesAreComingLeavesNothingBehind() async {
        let putio = FakePutio()
        putio.subtitleTracks = Self.tracks
        let cache = SubtitleFileCache(directory: nil)
        let service = FakeOpenSubtitles()
        let app = makeApp(putio, service, cache: cache)
        service.duringDownload = {
            // What OfflineDownloader.remove does.
            app.removeOfflineSubtitles(fileID: 7)
            await app.downloads.remove(fileID: 7)
        }
        await finish(app, languages: ["en", "de"])
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        #expect(cache.readPutioList(fileID: 7) == nil)
        #expect(OfflineSubtitleSaver.savedTracks(fileID: 7, cache: cache).isEmpty)
        #expect(cache.readSavedExtras(fileID: 7).isEmpty)
        #expect(cache.readPutio(fileID: 7, key: "ost-11") == nil)
    }

    @Test func nothingIsWrittenOnceTheDownloadIsNoLongerWanted() async {
        final class Box: @unchecked Sendable { var wanted = true }
        let box = Box()
        let cache = SubtitleFileCache(directory: nil)
        let listed = Self.tracks
        let source = PutioSubtitleSource(list: { listed }, text: { _ in box.wanted = false; return "1\n00:00:01,000 --> 00:00:02,000\nHi\n" })
        let saver = OfflineSubtitleSaver(putio: source, service: nil, cache: cache, store: LocalStore(fileURL: nil), gate: OpenSubtitlesGate())
        let context = SubtitleContext(fileID: 7, fileName: "a.mkv", title: "A", tmdbID: nil, kind: nil, season: nil, episode: nil)
        _ = await saver.save(context, languages: ["en", "fa"], mayAskOpenSubtitles: { false }, isWanted: { box.wanted })
        #expect(cache.readPutio(fileID: 7, key: "en1") == nil)
        #expect(cache.readPutio(fileID: 7, key: "fa1") == nil)
    }

    @Test func aSecondRunSeesTheQuotaTheFirstHit() async {
        let putio = FakePutio()
        let service = FakeOpenSubtitles()
        service.quotaReached = true
        let app = makeApp(putio, service)
        await finish(app, languages: ["de"], fileID: 7)
        await finish(app, languages: ["fr"], fileID: 8)
        async let first: Void = app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        async let second: Void = app.saveOfflineSubtitles(fileID: 8, now: Self.day)
        _ = await (first, second)
        #expect(service.downloadAttempts == 1)
    }

    @Test func openSubtitlesIsOfferedTheLanguageWhenPutiosTrackIsEmpty() async {
        let putio = FakePutio()
        putio.subtitleTracks = [PutioSubtitle(key: "de1", language: "German", languageCode: "ger", source: "mkv")]
        let cache = SubtitleFileCache(directory: nil)
        let service = FakeOpenSubtitles()
        let source = PutioSubtitleSource(list: { putio.subtitleTracks }, text: { _ in "" })
        let saver = OfflineSubtitleSaver(putio: source, service: service, cache: cache, store: LocalStore(fileURL: nil),
                                         gate: OpenSubtitlesGate())
        let context = SubtitleContext(fileID: 7, fileName: "a.mkv", title: "A", tmdbID: 1, kind: .movie, season: nil, episode: nil)
        let outcome = await saver.save(context, languages: ["de"], mayAskOpenSubtitles: { true })
        #expect(service.downloads == [11])
        #expect(outcome.missing.isEmpty)
    }

    @Test func theTryIsRecordedBeforeTheRunStarts() async {
        let putio = FakePutio()
        let service = FakeOpenSubtitles()
        let app = makeApp(putio, service)
        await finish(app, languages: ["de"])
        service.duringDownload = { #expect(app.downloads.record(fileID: 7)?.subtitles?.triedAt == Self.day) }
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        #expect(service.downloadAttempts == 1)
    }

    @Test func aLanguageNobodyHasIsGivenUpAfterSevenDays() async {
        let service = FakeOpenSubtitles()
        let app = makeApp(FakePutio(), service)
        await finish(app, languages: ["ja"])
        for day in 0..<10 { await app.retryOfflineSubtitles(now: Self.day.addingTimeInterval(Double(day) * 30 * 3600)) }
        #expect(service.searches.filter { $0.languages == ["ja"] }.count == 7 * 2)  // id search, then title search
    }

    @Test func noServiceMeansNoTryIsCounted() async {
        let cache = SubtitleFileCache(directory: nil)
        let saver = OfflineSubtitleSaver(putio: nil, service: nil, cache: cache, store: LocalStore(fileURL: nil), gate: OpenSubtitlesGate())
        let context = SubtitleContext(fileID: 7, fileName: "a.mkv", title: "A", tmdbID: 1, kind: .movie, season: nil, episode: nil)
        let outcome = await saver.save(context, languages: ["de"], mayAskOpenSubtitles: { true })
        #expect(outcome.answered.isEmpty)
        // Through the app: no OpenSubtitles key at all.
        let factory = ServiceFactory(makePutio: { _ in FakePutio() }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil })
        let app = AppModel(tokens: InMemoryTokenStore([.putio: "p", .tmdb: "t"]), defaults: testDefaults(), store: LocalStore(fileURL: nil),
                           factory: factory)
        await finish(app, languages: ["de"])
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        #expect(app.downloads.record(fileID: 7)?.subtitles?.tries.isEmpty == true)
        // Nor is the day: OpenSubtitles couldn't be asked.
        #expect(app.downloads.record(fileID: 7)?.subtitles?.triedAt == nil)
    }

    /// The launch retry can run before settings.json brought the OpenSubtitles key: that run doesn't spend the day,
    /// so once the key is here the same day's retry asks.
    @Test func aRunBeforeTheKeyArrivedDoesntSpendTheDay() async {
        let service = FakeOpenSubtitles()
        let tokens = InMemoryTokenStore([.putio: "p", .tmdb: "t"])
        let factory = ServiceFactory(makePutio: { _ in FakePutio() }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil },
                                     makeSubtitles: { _ in service })
        let app = AppModel(tokens: tokens, defaults: testDefaults(), store: LocalStore(fileURL: nil), factory: factory,
                           subtitleCache: SubtitleFileCache(directory: nil))
        await finish(app, languages: ["de"])
        await app.retryOfflineSubtitles(now: Self.day)
        #expect(service.searches.isEmpty)
        #expect(app.downloads.record(fileID: 7)?.subtitles?.triedAt == nil)
        // settings.json brings the key.
        tokens.write("k", for: .opensubtitles)
        app.rebuildSubtitles()
        await app.retryOfflineSubtitles(now: Self.day.addingTimeInterval(60))
        #expect(service.downloads == [11])
    }

    /// An OpenSubtitles subtitle saved with a download is kept on this device only: it isn't made the profile's pick
    /// for the file (which every device shares), but the offline player still turns it on.
    @Test func anOpenSubtitlesSubtitleIsntThePicksButStillPlaysOffline() async throws {
        let cache = SubtitleFileCache(directory: nil)
        let store = LocalStore(fileURL: nil)
        let app = makeApp(FakePutio(), FakeOpenSubtitles(), store: store, cache: cache)
        await finish(app, languages: ["de"])
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        #expect(cache.readPutio(fileID: 7, key: "ost-11") != nil)
        #expect(await store.snapshot.subtitleChoices[7] == nil)
        let offline = SubtitleFinder(context: SubtitleContext(fileID: 7, fileName: "Heat.mkv", title: "Heat", tmdbID: 949, kind: .movie,
                                                              season: nil, episode: nil),
                                     service: nil, putio: PutioSubtitleSource(list: { throw URLError(.notConnectedToInternet) },
                                                                              text: { _ in throw URLError(.notConnectedToInternet) }),
                                     store: store, cache: cache, language: "en", preferredLanguages: ["de"])
        await offline.restore()
        #expect(offline.choice?.putioKey == "ost-11")
        #expect(offline.text(at: 2) != nil)
    }

    /// The download's subtitle is switched on for the profile that started it: not for another profile active when it
    /// finishes, and not at all when Guest started it.
    @Test func theDefaultGoesToTheProfileThatStartedTheDownload() async {
        let putio = FakePutio()
        putio.subtitleTracks = Self.tracks
        let store = LocalStore(fileURL: nil)
        let app = makeApp(putio, FakeOpenSubtitles(), store: store)
        app.appliedProfileID = "sara"
        var settings = app.settings
        settings.subtitleLanguages = ["en"]
        app.updateSettings(settings)
        let state = app.offlineSubtitleState(fileName: "Heat.1995.mkv", fileSize: 1_000_000)
        #expect(state.profileID == "sara")
        // Another profile is the app's when it finishes.
        await app.downloads.upsert(DownloadRecord(fileID: 7, title: "Heat", posterPath: nil, tmdbID: 949, kind: .movie, season: nil,
                                                  episode: nil, state: .done(relativePath: "Library/Originals/7.mkv"), subtitles: state))
        app.appliedProfileID = "omid"
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        #expect(await store.snapshot.subtitleChoices[7] == nil)
        // The one that started it.
        await app.downloads.upsert(DownloadRecord(fileID: 8, title: "Heat", posterPath: nil, tmdbID: 949, kind: .movie, season: nil,
                                                  episode: nil, state: .done(relativePath: "Library/Originals/8.mkv"), subtitles: state))
        app.appliedProfileID = "sara"
        await app.saveOfflineSubtitles(fileID: 8, now: Self.day)
        #expect(await store.snapshot.subtitleChoices[8]?.putioKey == "en1")
        // Started by Guest: no pick for anyone.
        var guest = state
        guest.profileID = Profile.guestID
        await app.downloads.upsert(DownloadRecord(fileID: 9, title: "Heat", posterPath: nil, tmdbID: 949, kind: .movie, season: nil,
                                                  episode: nil, state: .done(relativePath: "Library/Originals/9.mkv"), subtitles: guest))
        app.appliedProfileID = Profile.guestID
        await app.saveOfflineSubtitles(fileID: 9, now: Self.day)
        #expect(await store.snapshot.subtitleChoices[9] == nil)
    }

    @Test func theStartingProfileIsKeptOnTheRecord() throws {
        var state = OfflineSubtitleState(languages: ["en"], fileName: "a.mkv", fileSize: 5)
        state.profileID = "sara"
        let decoded = try JSONDecoder().decode(OfflineSubtitleState.self, from: JSONEncoder().encode(state))
        #expect(decoded.profileID == "sara")
        // A record written before it was kept.
        let older = try JSONDecoder().decode(OfflineSubtitleState.self, from: Data(#"{"languages":["en"]}"#.utf8))
        #expect(older.profileID == nil)
    }

    @Test func anOfflineFailureMeansNoTryIsCounted() async {
        let service = FakeOpenSubtitles()
        service.offline = true
        let app = makeApp(FakePutio(), service)
        await finish(app, languages: ["ja"])
        await app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        #expect(!service.searches.isEmpty)
        #expect(app.downloads.record(fileID: 7)?.subtitles?.tries.isEmpty == true)
        // Online again the next day: a real "not found" counts.
        service.offline = false
        await app.retryOfflineSubtitles(now: Self.day.addingTimeInterval(30 * 3600))
        #expect(app.downloads.record(fileID: 7)?.subtitles?.tries["ja"] == 1)
    }

    @Test func aRunThatWaitedForAnotherDownloadsQuotaCountsNoTry() async {
        let service = FakeOpenSubtitles()
        service.quotaReached = true
        let app = makeApp(FakePutio(), service)
        await finish(app, languages: ["de"], fileID: 7)
        await finish(app, languages: ["fr"], fileID: 8)
        async let first: Void = app.saveOfflineSubtitles(fileID: 7, now: Self.day)
        async let second: Void = app.saveOfflineSubtitles(fileID: 8, now: Self.day)
        _ = await (first, second)
        let tries = [7, 8].compactMap { app.downloads.record(fileID: Int64($0))?.subtitles?.tries.values.reduce(0, +) }
        // One run asked OpenSubtitles (an answer to its search); the other never did.
        #expect(tries.reduce(0, +) == 1)
    }

    @Test func aBuild60DownloadListsEveryTrackItSaved() async {
        let cache = SubtitleFileCache(directory: nil)
        cache.writePutioList(Self.tracks, fileID: 7)
        for track in Self.tracks { cache.writePutio("1\n00:00:01,000 --> 00:00:02,000\nHi\n", fileID: 7, key: track.key) }
        let offline = SubtitleFinder(context: SubtitleContext(fileID: 7, fileName: "a.mkv", title: "A", tmdbID: nil, kind: nil,
                                                              season: nil, episode: nil),
                                     service: nil, putio: PutioSubtitleSource(list: { throw URLError(.notConnectedToInternet) },
                                                                              text: { _ in throw URLError(.notConnectedToInternet) }),
                                     store: LocalStore(fileURL: nil), cache: cache, language: "en")
        await offline.restore()
        #expect(Set(offline.putioTracks.map(\.key)) == ["fa1", "en1"])
    }

    @Test func aStartedDownloadRemembersTheProfilesLanguages() {
        let app = makeApp(FakePutio(), FakeOpenSubtitles())
        var settings = app.settings
        settings.subtitleLanguages = ["fa", "en"]
        app.updateSettings(settings)
        let state = app.offlineSubtitleState(fileName: "Heat.mkv", fileSize: 5)
        #expect(state.languages == ["fa", "en"])
        #expect(state.fileSize == 5)
    }
}
