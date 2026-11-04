import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@MainActor @Suite struct SourcesFileLoaderTests {
    final class Download: HTTPTransport, @unchecked Sendable {
        var body = Data()
        var status = 200
        private(set) var count = 0
        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            count += 1
            return (body, HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    static let good = Data(#"{"version": 1, "sources": [{"id": "a", "name": "A", "type": "json", "request": {"url": "https://a.example/s?q={query}"}, "fields": {"name": "title"}}]}"#.utf8)

    func rig() -> (SourcesFileLoader, FakePutio, Download, UserDefaults) {
        let defaults = UserDefaults(suiteName: "sources-\(UUID().uuidString)")!
        let download = Download()
        return (SourcesFileLoader(defaults: defaults, transport: download), FakePutio(), download, defaults)
    }

    func addFile(_ putio: FakePutio, name: String = "search-sources.json") {
        putio.add(PutioFile(id: 77, name: name, fileType: "TEXT", size: 400), to: 0)
    }

    @Test func noFileSaysSo() async {
        let (loader, putio, download, _) = rig()
        #expect(await loader.load(putio: putio) == false)
        #expect(loader.status == .noFile)
        #expect(loader.file == nil)
        #expect(download.count == 0)
    }

    @Test func readsAndKeepsTheFile() async {
        let (loader, putio, download, defaults) = rig()
        addFile(putio)
        download.body = Self.good
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(await loader.load(putio: putio, now: now))
        #expect(loader.status == .loaded(count: 1, readAt: now))
        #expect(loader.file?.sources.map(\.id) == ["a"])

        // The copy kept on the device is used at the next launch.
        let next = SourcesFileLoader(defaults: defaults, transport: download)
        #expect(next.file?.sources.map(\.id) == ["a"])
        #expect(next.status == .loaded(count: 1, readAt: now))
    }

    @Test func brokenFileKeepsTheLastGoodCopy() async {
        let (loader, putio, download, _) = rig()
        addFile(putio, name: "Search-Sources.JSON")
        download.body = Self.good
        await loader.load(putio: putio)
        download.body = Data("{ not json".utf8)
        #expect(await loader.load(putio: putio, force: true) == false)
        #expect(loader.file?.sources.map(\.id) == ["a"])
        guard case let .failed(message) = loader.status else { Issue.record("expected failed, got \(loader.status)"); return }
        #expect(message.contains("isn't valid JSON"))
    }

    @Test func downloadFailureSaysWhy() async {
        let (loader, putio, download, _) = rig()
        addFile(putio)
        download.status = 500
        await loader.load(putio: putio)
        guard case let .failed(message) = loader.status else { Issue.record("expected failed"); return }
        #expect(message.contains("Couldn't download"))
    }

    @Test func removedFileRemovesTheSources() async {
        let (loader, putio, download, defaults) = rig()
        addFile(putio)
        download.body = Self.good
        await loader.load(putio: putio)
        let empty = FakePutio()
        #expect(await loader.load(putio: empty, force: true))
        #expect(loader.status == .noFile)
        #expect(loader.file == nil)
        #expect(SourcesFileLoader(defaults: defaults).file == nil)
    }

    @Test func readsAtMostOnceAnHourUnlessAsked() async {
        let (loader, putio, download, _) = rig()
        addFile(putio)
        download.body = Self.good
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        await loader.load(putio: putio, now: start)
        await loader.load(putio: putio, now: start.addingTimeInterval(600))
        #expect(download.count == 1)
        await loader.load(putio: putio, force: true, now: start.addingTimeInterval(700))
        #expect(download.count == 2)
        await loader.load(putio: putio, now: start.addingTimeInterval(700 + 3601))
        #expect(download.count == 3)
    }

    @Test func signedOutForgetsTheSources() async {
        let (loader, putio, download, _) = rig()
        addFile(putio)
        download.body = Self.good
        await loader.load(putio: putio)
        #expect(await loader.load(putio: nil))
        #expect(loader.file == nil)
        #expect(loader.status == .notLoaded)
    }
}
