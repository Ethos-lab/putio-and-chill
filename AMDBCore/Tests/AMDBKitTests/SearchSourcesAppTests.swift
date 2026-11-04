import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// The app's searches use the sources from search-sources.json in put.io, minus the ones switched off.
@MainActor @Suite struct SearchSourcesAppTests {
    final class Download: HTTPTransport, @unchecked Sendable {
        let body: Data
        init(_ body: String) { self.body = Data(body.utf8) }
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            (body, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
    }

    final class Made: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String] = []
        func add(_ id: String) { lock.withLock { ids.append(id) } }
        var all: [String] { lock.withLock { ids } }
    }

    static let file = #"""
    {"version": 1, "sources": [
      {"id": "a", "name": "A", "type": "json", "request": {"url": "https://a.example/s?q={query}"}, "fields": {"name": "title"}},
      {"id": "b", "name": "B", "type": "json", "request": {"url": "https://b.example/s?q={query}"}, "fields": {"name": "title"}}
    ]}
    """#

    func model(withFile: Bool, made: Made = Made()) -> (AppModel, FakePutio) {
        let putio = FakePutio()
        if withFile { putio.add(PutioFile(id: 5, name: "search-sources.json", fileType: "TEXT", size: 300), to: 0) }
        let factory = ServiceFactory(makePutio: { _ in putio }, makeCatalog: { _ in FakeCatalog() },
                                     makeProvider: { recipe in made.add(recipe.id); return FakeProvider(id: recipe.id) })
        let model = AppModel(tokens: InMemoryTokenStore([.putio: "p", .tmdb: "t"]), defaults: testDefaults(),
                             store: LocalStore(fileURL: nil), factory: factory, searchSourcesTransport: Download(Self.file))
        return (model, putio)
    }

    /// Get shows only with put.io, its search-sources.json, and at least one of its sources switched on.
    @Test func getNeedsPutioTheFileAndASourceOn() async {
        let (model, _) = model(withFile: true)
        #expect(!model.canGet)                       // not read yet
        await model.reloadSearchSources(force: true)
        #expect(model.canGet)
        var settings = model.settings
        settings.setSource("a", name: "A", enabled: false)
        settings.setSource("b", name: "B", enabled: false)
        model.updateSettings(settings)
        #expect(!model.canGet)
        settings.setSource("b", name: "B", enabled: true)
        model.updateSettings(settings)
        #expect(model.canGet)
        // Signing out of put.io takes Get away.
        model.setToken(nil, for: .putio)
        #expect(!model.canGet)
    }

    @Test func noGetWithoutTheFile() async {
        let (model, _) = model(withFile: false)
        await model.reloadSearchSources(force: true)
        #expect(!model.canGet)
    }

    @Test func noFileMeansNoSourcesAndGetSaysSo() async {
        let (model, _) = model(withFile: false)
        await model.reloadSearchSources(force: true)
        #expect(model.searchSources.status == .noFile)
        let result = await model.smartGet(.movie(imdbID: "tt1", title: "X", year: 2020), target: TransferTarget(tmdbID: 1, kind: .movie, title: "X", posterPath: nil, backdropPath: nil, season: nil, episode: nil))
        guard case let .noMatch(reason) = result else { Issue.record("expected noMatch, got \(result)"); return }
        #expect(reason.noSources)
        #expect(reason.message.contains("search-sources.json"))
    }

    @Test func sourcesFromTheFileAreSearchedUnlessSwitchedOff() async {
        let made = Made()
        let (model, _) = model(withFile: true, made: made)
        await model.reloadSearchSources(force: true)
        #expect(model.enabledSearchSources.map(\.id) == ["a", "b"])
        #expect(made.all.suffix(2) == ["a", "b"])

        var settings = model.settings
        settings.setSource("a", name: "A", enabled: false)
        model.updateSettings(settings)
        #expect(model.enabledSearchSources.map(\.id) == ["b"])
        #expect(made.all.last == "b")

        // With every source off, Get says no source is set up instead of "nothing found".
        settings.setSource("b", name: "B", enabled: false)
        model.updateSettings(settings)
        let result = await model.smartGet(.text("x"), target: TransferTarget(tmdbID: 1, kind: .movie, title: "x", posterPath: nil, backdropPath: nil, season: nil, episode: nil))
        guard case let .noMatch(reason) = result else { Issue.record("expected noMatch"); return }
        #expect(reason.noSources)
    }

    @Test func oldSavedSourcesStillDecode() throws {
        let defaults = testDefaults()
        let old = #"{"sources":[{"id":"yts","name":"YTS","enabled":false,"baseURL":"https://movies-api.accel.li"},{"id":"knaben","name":"Knaben","enabled":true,"baseURL":"https://api.knaben.org"}],"autoPlayCountdown":true}"#
        defaults.set(Data(old.utf8), forKey: "amdb.settings")
        let settings = AppSettings.load(from: defaults)
        #expect(settings.isSourceEnabled("yts") == false)
        #expect(settings.isSourceEnabled("knaben"))
        #expect(settings.isSourceEnabled("torrentgalaxy"))
    }
}
