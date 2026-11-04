import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// Updates while servers come and go or don't answer, and put.io account changes with a server connected.
@MainActor @Suite struct SourceUpdateTests {
    static func index(_ source: FakeSource, putio: FakePutio = MultiSourceTests.putio()) -> LibraryIndex {
        let index = LibraryIndex(store: LocalStore(fileURL: nil))
        index.configure(sources: [PutioSource(putio: putio), source], putio: putio, catalog: MultiSourceTests.catalog())
        return index
    }

    static let sintel = KnownMatch(tmdbID: 1, kind: .movie)

    @Test func aSlowServerDoesntHoldUpPutio() async throws {
        let gate = Gate()
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel)
        let source = FakeSource(items: [item])
        source.holdLibrary = { await gate.wait() }
        let index = Self.index(source)
        let update = Task { await index.refresh() }
        // put.io's file shows (matched) while the server is still being read.
        try await waitUntil { index.entries.contains { $0.id == 10 && $0.match != nil } }
        #expect(!index.entries.contains { $0.id == item.entry.id })
        #expect(index.isRefreshing)
        await gate.open()
        await update.value
        #expect(Set(index.entries.map(\.id)) == [10, item.entry.id])
        #expect(index.lastUpdated != nil)
        #expect(!index.isRefreshing)
    }

    @Test func aSlowServerKeepsItsLastEntriesUntilItAnswers() async throws {
        let item = FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel)
        let source = FakeSource(items: [item])
        let putio = MultiSourceTests.putio()
        let index = Self.index(source, putio: putio)
        await index.refresh()
        let gate = Gate()
        source.holdLibrary = { await gate.wait() }
        putio.add(PutioFile(id: 11, name: "Heat.1995.mkv", fileType: "VIDEO", size: 2_000_000_000,
                            createdAt: "2026-10-01T00:00:00"), to: 0)
        let update = Task { await index.refresh() }
        try await waitUntil { index.entries.contains { $0.id == 11 } }
        // The server's entry stays on screen meanwhile, and nothing says it failed.
        #expect(index.entries.contains { $0.id == item.entry.id })
        #expect(index.sourceErrors.isEmpty)
        await gate.open()
        await update.value
        #expect(Set(index.entries.map(\.id)) == [10, 11, item.entry.id])
    }

    @Test func eachFileIsLookedUpOnceAcrossShowings() async throws {
        let calls = CatalogCalls()
        let gate = Gate()
        let source = FakeSource(items: [FakeSource.item("bbb", name: "Big Buck Bunny (2008).mp4")])
        source.holdLibrary = { await gate.wait() }
        let putio = MultiSourceTests.putio()
        // No match on TMDB: looked up again on a pull to refresh, but once per update, not at every showing.
        putio.add(PutioFile(id: 12, name: "Qqqq.Zzzz.2001.mkv", fileType: "VIDEO", size: 2_000_000_000,
                            createdAt: "2026-10-01T00:00:00"), to: 0)
        let index = LibraryIndex(store: LocalStore(fileURL: nil))
        index.configure(sources: [PutioSource(putio: putio), source], putio: putio, catalog: MultiSourceTests.catalog(calls))
        let update = Task { await index.refresh(retryUnmatched: true) }
        try await waitUntil { index.entries.contains { $0.id == 10 && $0.match != nil } && index.entries.contains { $0.id == 12 } }
        let looked = calls.searches.filter { $0.localizedCaseInsensitiveContains("qqqq") }.count
        #expect(looked > 0)
        await gate.open()
        await update.value
        #expect(calls.searches.filter { $0.localizedCaseInsensitiveContains("qqqq") }.count == looked)
        #expect(calls.searches.filter { $0.localizedCaseInsensitiveContains("dune") }.count == 1)
        #expect(index.entries.count == 3)
    }

    @Test func anUnreachableJellyfinServerFailsWithinItsTimeout() async {
        let transport = HangingTransport()
        let server = JellyfinServer(serverID: "S", name: "Home", address: URL(string: "http://jf.local:8096")!,
                                    userID: "U", userName: "me")
        let client = JellyfinClient(baseURL: server.address, auth: JellyfinAuth(deviceName: "d", deviceID: "d", appVersion: "1", token: "T"),
                                    transport: transport)
        let source = JellyfinSource(server: server, client: client, reachTimeout: .milliseconds(150))
        let started = ContinuousClock.now
        await #expect(throws: AppError.timeout(service: "jellyfin")) { _ = try await source.library() }
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    @Test func addingAServerDuringAnUpdateLoadsIt() async throws {
        let putio = MultiSourceTests.putio()
        putio.listDelay = .milliseconds(400)
        let builds = Counter()
        let transport = ServerTransport()
        let catalog = MultiSourceTests.catalog()
        let factory = ServiceFactory(makePutio: { _ in builds.increment(); return putio },
                                     makeCatalog: { _ in catalog }, makeProvider: { _ in nil },
                                     makeJellyfin: { JellyfinClient(baseURL: $0, auth: $1, transport: transport) })
        let model = AppModel(tokens: InMemoryTokenStore([.tmdb: "t", .putio: "p"]), defaults: testDefaults(),
                             store: LocalStore(fileURL: nil), factory: factory)
        #expect(builds.value == 1)
        let first = Task { await model.library.refresh() }
        try await waitUntil { model.library.isRefreshing }
        await model.registry.add(server: ServerTransport.server, token: "TOKEN")
        // The server's movie arrives without another update being asked for.
        try await waitUntil(timeout: .seconds(5)) {
            model.library.entries.contains { $0.sourceKey == .jellyfin(serverID: "SID") && $0.match != nil }
        }
        await first.value
        try await waitUntil(timeout: .seconds(5)) { model.library.entries.contains { $0.id == 10 } }
        // Only the library's sources changed: put.io (and the rest) weren't built again.
        #expect(builds.value == 1)
        await model.registry.remove(serverID: "SID")
        #expect(builds.value == 1)
        #expect(!model.library.entries.contains { $0.sourceKey == .jellyfin(serverID: "SID") })
    }

    @Test func anotherPutioAccountsFirstReadDoesntStampPositionsAsWatchedNow() async {
        let source = FakeSource(items: [FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel)])
        let first = MultiSourceTests.putio()
        let index = LibraryIndex(store: LocalStore(fileURL: nil))
        index.configure(sources: [PutioSource(putio: first), source], putio: first, catalog: MultiSourceTests.catalog())
        await index.refresh()
        #expect(index.lastUpdated != nil)
        // Signed out of put.io (the server keeps the library), then into another account with a started file.
        index.configure(sources: [source], putio: nil, catalog: MultiSourceTests.catalog(), putioAccountChanged: true)
        let second = FakePutio()
        second.add(PutioFile(id: 20, name: "Heat.1995.mkv", fileType: "VIDEO", size: 2_000_000_000,
                             createdAt: "2026-10-01T00:00:00", startFrom: 1800), to: 0)
        index.configure(sources: [PutioSource(putio: second), source], putio: second, catalog: MultiSourceTests.catalog(),
                        putioAccountChanged: true)
        await index.refresh()
        #expect(index.resumeSeconds(fileID: 20) == 1800)
        #expect(index.watchedAt(fileID: 20) == nil, "its first read says nothing about when it was watched")
        #expect(!index.entries.contains { $0.id == 10 })
    }

    @Test func switchingPutioAccountsDirectlyDropsTheOldAccountsFiles() async {
        let source = FakeSource(items: [FakeSource.item("sintel", name: "Sintel.mkv", known: Self.sintel)])
        let first = MultiSourceTests.putio()
        let index = LibraryIndex(store: LocalStore(fileURL: nil))
        index.configure(sources: [PutioSource(putio: first), source], putio: first, catalog: MultiSourceTests.catalog())
        await index.refresh()
        index.noteProgress(fileID: 10, seconds: 300)
        let second = FakePutio()
        index.configure(sources: [PutioSource(putio: second), source], putio: second, catalog: MultiSourceTests.catalog(),
                        putioAccountChanged: true)
        #expect(!index.entries.contains { $0.id == 10 })
        #expect(index.resumeSeconds(fileID: 10) == 0)
        #expect(index.entries.count == 1)
    }
}

/// Opens once; everyone waiting goes on.
actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func increment() { lock.withLock { count += 1 } }
}

/// A server that never answers (until cancelled).
private final class HangingTransport: HTTPTransport, @unchecked Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await Task.sleep(for: .seconds(60))
        throw URLError(.timedOut)
    }
}

/// A Jellyfin server with one movie (Sintel, TMDB 1).
private final class ServerTransport: HTTPTransport, @unchecked Sendable {
    static let server = JellyfinServer(serverID: "SID", name: "Home", address: URL(string: "http://jf.local:8096")!,
                                       userID: "UID", userName: "me")

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let body: String
        switch url.path {
        case "/UserViews":
            body = #"{"Items":[{"Id":"V","Name":"Movies","CollectionType":"movies"}]}"#
        case "/Items" where query.contains { $0.name == "includeItemTypes" && $0.value == "Movie,Episode" }:
            body = #"{"Items":[{"Id":"M1","Name":"Sintel","Type":"Movie","ProviderIds":{"Tmdb":"1"},"Path":"/m/Sintel.mkv"}],"TotalRecordCount":1}"#
        default:
            body = #"{"Items":[],"TotalRecordCount":0}"#
        }
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}
