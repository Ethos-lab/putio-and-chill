import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

private final class Transport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private var polls = 0
    private let approveAfter: Int
    /// Poll numbers (1-based) that fail with `pollError` instead of answering.
    private let failingPolls: Set<Int>
    private let pollError: URLError.Code
    private let signInDelay: Duration
    private let logoutFails: Bool
    init(approveAfter: Int = 2, failingPolls: Set<Int> = [], pollError: URLError.Code = .networkConnectionLost,
         signInDelay: Duration = .zero, logoutFails: Bool = false) {
        self.approveAfter = approveAfter; self.failingPolls = failingPolls; self.pollError = pollError
        self.signInDelay = signInDelay; self.logoutFails = logoutFails
    }
    var requests: [URLRequest] { lock.withLock { recorded } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { recorded.append(request) }
        let path = request.url!.path
        let status: Int
        let body: String
        switch path {
        case _ where path.hasSuffix("/System/Info/Public"):
            (status, body) = (200, #"{"Id":"SID","ServerName":"Home","Version":"10.10.0"}"#)
        case _ where path.hasSuffix("/QuickConnect/Enabled"):
            (status, body) = (200, "true")
        case _ where path.hasSuffix("/QuickConnect/Initiate"):
            (status, body) = (200, #"{"Secret":"sec","Code":"123456"}"#)
        case _ where path.hasSuffix("/QuickConnect/Connect"):
            let n = lock.withLock { polls += 1; return polls }
            if failingPolls.contains(n) { throw URLError(pollError) }
            (status, body) = (200, #"{"Authenticated":\#(n >= approveAfter)}"#)
        case _ where path.hasSuffix("/Sessions/Logout"):
            if logoutFails { throw URLError(.cannotConnectToHost) }
            (status, body) = (204, "")
        case _ where path.hasSuffix("/Users/AuthenticateByName"):
            if signInDelay > .zero { try await Task.sleep(for: signInDelay) }
            let ok = (request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? "").contains("good")
            (status, body) = ok ? (200, Self.session) : (401, "")
        case _ where path.hasSuffix("/Users/AuthenticateWithQuickConnect"):
            (status, body) = (200, Self.session)
        default:
            (status, body) = (200, "{\"Items\":[],\"TotalRecordCount\":0}")
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
    func retire() {}

    static let session = #"{"AccessToken":"TOKEN","ServerId":"SID","User":{"Id":"UID","Name":"me","ServerId":"SID"}}"#
}

@MainActor private struct Rig {
    let tokens = InMemoryTokenStore()
    let store = LocalStore(fileURL: nil)
    let defaults = testDefaults()
    let transport: Transport
    let registry: SourceRegistry
    let library: LibraryIndex

    init(approveAfter: Int = 2, failingPolls: Set<Int> = [], pollError: URLError.Code = .networkConnectionLost,
         signInDelay: Duration = .zero, logoutFails: Bool = false) {
        let transport = Transport(approveAfter: approveAfter, failingPolls: failingPolls, pollError: pollError,
                                  signInDelay: signInDelay, logoutFails: logoutFails)
        self.transport = transport
        library = LibraryIndex(store: store)
        let factory = ServiceFactory(makePutio: { _ in FakePutio() }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil },
                                     makeJellyfin: { JellyfinClient(baseURL: $0, auth: $1, transport: transport) })
        registry = SourceRegistry(tokens: tokens, store: store, defaults: defaults, factory: factory, library: library,
                                  deviceName: "iPad", appVersion: "1.0")
    }
}

private let home = JellyfinServer(serverID: "SID", name: "Home", address: URL(string: "http://jf.local:8096")!,
                                  userID: "UID", userName: "me")

@MainActor @Suite struct SourceRegistryTests {
    @Test func accountTokensAreSeparateFromKeys() {
        let store = InMemoryTokenStore([.putio: "p"])
        #expect(store.read(account: "jellyfin.SID") == nil)
        store.write("tok", account: "jellyfin.SID")
        #expect(store.read(account: "jellyfin.SID") == "tok")
        #expect(store.read(.putio) == "p")
        store.write(nil, account: "jellyfin.SID")
        #expect(store.read(account: "jellyfin.SID") == nil)
    }

    @Test func localStateRoundTripsServersAndOldFilesLoad() throws {
        var state = LocalState()
        state.jellyfinServers = [home]
        let decoded = try JSONDecoder().decode(LocalState.self, from: JSONEncoder().encode(state))
        #expect(decoded.jellyfinServers == [home])
        let old = try JSONDecoder().decode(LocalState.self, from: Data(#"{"recentSearches":["dune"]}"#.utf8))
        #expect(old.jellyfinServers.isEmpty)
        #expect(old.recentSearches == ["dune"])
    }

    @Test func serversSurviveARestart() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "state-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = LocalStore(fileURL: url)
        await first.update { $0.jellyfinServers = [home] }
        #expect(LocalStore(fileURL: url).initialJellyfinServers == [home])
    }

    @Test func deviceIDIsStablePerInstall() {
        let rig = Rig()
        let again = SourceRegistry(tokens: rig.tokens, store: rig.store, defaults: rig.defaults, factory: .live, library: rig.library,
                                   deviceName: "iPad", appVersion: "1.0")
        #expect(!rig.registry.deviceID.isEmpty)
        #expect(rig.registry.deviceID == again.deviceID)
        #expect(rig.defaults.string(forKey: "amdb.deviceID") == rig.registry.deviceID)
    }

    @Test func aServerWithoutATokenNeedsSignInAndBuildsNoSource() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "state-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = LocalStore(fileURL: url)
        await first.update { $0.jellyfinServers = [home] }
        // Restored on another device: the list came along, the device-only token didn't.
        let tokens = InMemoryTokenStore()
        let library = LibraryIndex(store: first)
        let registry = SourceRegistry(tokens: tokens, store: LocalStore(fileURL: url), defaults: testDefaults(), factory: .live,
                                      library: library, deviceName: "iPad", appVersion: "1.0")
        #expect(registry.jellyfinNeedsSignIn == ["SID"])
        #expect(registry.sources(putio: nil).isEmpty)
        // Adding the same server id again replaces it and clears the state.
        await registry.add(server: home, token: "NEW")
        #expect(registry.servers == [home])
        #expect(registry.jellyfinNeedsSignIn.isEmpty)
        #expect(registry.sources(putio: nil).map(\.key) == [.jellyfin(serverID: "SID")])
        // A token that goes away is noticed when the sources are built; removing the server clears it.
        tokens.write(nil, account: "jellyfin.SID")
        #expect(registry.sources(putio: nil).isEmpty)
        #expect(registry.jellyfinNeedsSignIn == ["SID"])
        await registry.remove(serverID: "SID")
        #expect(registry.jellyfinNeedsSignIn.isEmpty)
    }

    @Test func existingTokensAreRewrittenOnceForDeviceOnlyStorage() async {
        let tokens = RecordingTokens()
        tokens.write("TOKEN", account: "jellyfin.SID")
        tokens.write("ACC", account: "plex.account")
        tokens.write("SRV", account: "plex.srv-aaa")
        let record = PlexServerRecord(PlexServer(name: "S", clientIdentifier: "srv-aaa", accessToken: "SRV", connections: []))
        let url = FileManager.default.temporaryDirectory.appending(path: "state-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        await LocalStore(fileURL: url).update {
            $0.jellyfinServers = [home]
            $0.plexAccount = PlexAccount(username: "amir", uuid: "0123456789abcdef")
            $0.plexServers = [record]
        }
        let store = LocalStore(fileURL: url)
        let defaults = testDefaults()
        func make() -> SourceRegistry {
            SourceRegistry(tokens: tokens, store: store, defaults: defaults, factory: .live, library: LibraryIndex(store: store),
                           deviceName: "iPad", appVersion: "1.0")
        }
        tokens.rewrites = []
        make().migrateTokensToDeviceOnly()
        #expect(Set(tokens.rewrites) == ["jellyfin.SID", "plex.account", "plex.srv-aaa"])
        #expect(tokens.read(account: "plex.account") == "ACC")
        tokens.rewrites = []
        make().migrateTokensToDeviceOnly()
        #expect(tokens.rewrites.isEmpty)
    }

    @Test func addSavesTokenAndServerAndBuildsOneSourcePerServer() async {
        let rig = Rig()
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        await rig.registry.add(server: home, token: "TOKEN")
        #expect(rig.registry.servers == [home])
        #expect(rig.tokens.read(account: "jellyfin.SID") == "TOKEN")
        #expect(await rig.store.snapshot.jellyfinServers == [home])
        #expect(changes == 1)
        let putio = FakePutio()
        let sources = rig.registry.sources(putio: putio)
        #expect(sources.map(\.key) == [.putio, .jellyfin(serverID: "SID")])
        #expect(rig.registry.sources(putio: nil).map(\.key) == [.jellyfin(serverID: "SID")])
        // The same instance (its play sessions) lives on until the server's address or token changes.
        #expect(rig.registry.jellyfinSource(for: home) != nil)
        var moved = home
        moved.address = URL(string: "http://other.local:8096")!
        await rig.registry.add(server: moved, token: "TOKEN")
        #expect(rig.registry.servers == [moved])
    }

    @Test func removeDeletesTokenStateAndLibraryEntries() async {
        let rig = Rig()
        await rig.registry.add(server: home, token: "TOKEN")
        let item = FakeSource.item("sintel", name: "Sintel.mkv", serverID: "SID")
        rig.library.configure(sources: [FakeSource(serverID: "SID", items: [item])], putio: nil, catalog: FakeCatalog())
        await rig.library.refresh()
        #expect(rig.library.entries.count == 1)
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        await rig.registry.remove(serverID: "SID")
        #expect(rig.registry.servers.isEmpty)
        #expect(rig.tokens.read(account: "jellyfin.SID") == nil)
        #expect(await rig.store.snapshot.jellyfinServers.isEmpty)
        #expect(rig.library.entries.isEmpty)
        #expect(changes == 1)
        // The server is told the device signed out, with the token it had.
        await rig.registry.logout?.value
        let logout = rig.transport.requests.last { $0.url?.path == "/Sessions/Logout" }
        #expect(logout?.httpMethod == "POST")
        #expect(logout?.value(forHTTPHeaderField: "Authorization")?.contains(#"Token="TOKEN""#) == true)
    }

    @Test func removingAnUnreachableServerStillForgetsIt() async {
        let rig = Rig(logoutFails: true)
        await rig.registry.add(server: home, token: "TOKEN")
        await rig.registry.remove(serverID: "SID")
        await rig.registry.logout?.value
        #expect(rig.registry.servers.isEmpty)
        #expect(rig.tokens.read(account: "jellyfin.SID") == nil)
    }

    @Test func aCancelledPasswordSignInDoesntAddTheServer() async {
        let rig = Rig(signInDelay: .milliseconds(300))
        let signIn = JellyfinSignIn(registry: rig.registry)
        await signIn.check(address: "jf.local:8096")
        let task = Task { await signIn.signIn(username: "me", password: "good") }
        try? await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await task.value
        try? await Task.sleep(for: .milliseconds(400))
        #expect(rig.registry.servers.isEmpty)
        #expect(signIn.addedServer == nil)
        #expect(rig.tokens.read(account: "jellyfin.SID") == nil)
    }

    @Test(arguments: [
        ("192.168.1.5:8096", "http://192.168.1.5:8096"),
        ("jf.local", "http://jf.local"),
        ("nas:8096", "http://nas:8096"),
        ("NAS", "http://NAS"),
        ("localhost:8096", "http://localhost:8096"),
        ("10.0.0.2", "http://10.0.0.2"),
        ("172.20.1.1", "http://172.20.1.1"),
        ("169.254.3.4", "http://169.254.3.4"),
        ("127.0.0.1:8096", "http://127.0.0.1:8096"),
        ("[::1]:8096", "http://[::1]:8096"),
        ("[fe80::1]", "http://[fe80::1]"),
        ("[fd12::1]", "http://[fd12::1]"),
        ("jellyfin.example.com", "https://jellyfin.example.com"),
        ("172.32.0.1", "https://172.32.0.1"),
        ("8.8.8.8:8096", "https://8.8.8.8:8096"),
        ("https://example.com/jellyfin/", "https://example.com/jellyfin"),
        ("  https://example.com:8920  ", "https://example.com:8920"),
        ("http://192.168.1.5:8096", "http://192.168.1.5:8096"),
        ("https://192.168.1.5:8920", "https://192.168.1.5:8920"),
    ])
    func normalizesAddresses(input: String, expected: String) throws {
        #expect(try JellyfinSignIn.normalize(input).absoluteString == expected)
    }

    @Test(arguments: ["http://example.com", "http://8.8.8.8:8096", "http://172.32.0.1", "http://jellyfin.example.com/jf"])
    func plainHTTPOutsideTheHomeNetworkIsRefused(input: String) {
        #expect(throws: JellyfinAddressError.self) { try JellyfinSignIn.normalize(input) }
        do { _ = try JellyfinSignIn.normalize(input) } catch {
            #expect(error.localizedDescription == "Use https:// for servers outside your home network.")
        }
    }

    @Test(arguments: ["", "   ", "ftp://example.com", "http://"])
    func unusableAddressesAreRefused(input: String) {
        #expect(throws: JellyfinAddressError.self) { try JellyfinSignIn.normalize(input) }
    }

    @Test func checkPublishesServerNameAndQuickConnect() async {
        let rig = Rig()
        let signIn = JellyfinSignIn(registry: rig.registry)
        await signIn.check(address: "jf.local:8096")
        #expect(signIn.serverName == "Home")
        #expect(signIn.quickConnectAvailable)
        #expect(signIn.error == nil)
        await signIn.check(address: "http://example.com")
        #expect(signIn.error == "Use https:// for servers outside your home network.")
        #expect(signIn.serverName == nil)
    }

    @Test func passwordSignInAddsTheServer() async {
        let rig = Rig()
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        let signIn = JellyfinSignIn(registry: rig.registry)
        await signIn.check(address: "jf.local:8096")
        await signIn.signIn(username: "me", password: "bad")
        #expect(signIn.error != nil)
        #expect(rig.registry.servers.isEmpty)
        await signIn.signIn(username: "me", password: "good")
        #expect(signIn.error == nil)
        #expect(signIn.addedServer?.serverID == "SID")
        #expect(rig.registry.servers.map(\.serverID) == ["SID"])
        #expect(rig.registry.servers.first?.address.absoluteString == "http://jf.local:8096")
        #expect(rig.registry.servers.first?.name == "Home")
        #expect(rig.tokens.read(account: "jellyfin.SID") == "TOKEN")
        #expect(changes == 1)
    }

    @Test func quickConnectPollsThenSignsIn() async {
        let rig = Rig(approveAfter: 3)
        let signIn = JellyfinSignIn(registry: rig.registry, pollInterval: .milliseconds(5), timeout: .seconds(5))
        await signIn.check(address: "jf.local:8096")
        await signIn.startQuickConnect()
        #expect(signIn.code == nil)
        #expect(rig.transport.requests.contains { $0.url!.path.hasSuffix("QuickConnect/Initiate") })
        #expect(signIn.addedServer?.serverID == "SID")
        #expect(rig.tokens.read(account: "jellyfin.SID") == "TOKEN")
        #expect(rig.transport.requests.filter { $0.url!.path.hasSuffix("QuickConnect/Connect") }.count == 3)
    }

    @Test func quickConnectStopsWhenCancelledOrTimedOut() async {
        let rig = Rig(approveAfter: .max)
        let signIn = JellyfinSignIn(registry: rig.registry, pollInterval: .milliseconds(5), timeout: .milliseconds(60))
        await signIn.check(address: "jf.local:8096")
        await signIn.startQuickConnect()
        #expect(signIn.addedServer == nil)
        #expect(signIn.error != nil)

        let task = Task { await signIn.startQuickConnect() }
        try? await Task.sleep(for: .milliseconds(20))
        task.cancel()
        await task.value
        #expect(rig.registry.servers.isEmpty)
    }

    @Test func quickConnectToleratesTwoFailedPollsInARow() async {
        let rig = Rig(approveAfter: 5, failingPolls: [2, 3])
        let signIn = JellyfinSignIn(registry: rig.registry, pollInterval: .milliseconds(5), timeout: .seconds(5))
        await signIn.check(address: "jf.local:8096")
        await signIn.startQuickConnect()
        #expect(signIn.error == nil)
        #expect(signIn.addedServer?.serverID == "SID")
    }

    @Test func quickConnectGivesUpAfterThreeFailedPollsInARow() async {
        let rig = Rig(approveAfter: .max, failingPolls: [1, 2, 3])
        let signIn = JellyfinSignIn(registry: rig.registry, pollInterval: .milliseconds(5), timeout: .seconds(5))
        await signIn.check(address: "jf.local:8096")
        await signIn.startQuickConnect()
        #expect(signIn.error != nil)
        #expect(signIn.code == nil)
        #expect(signIn.addedServer == nil)
    }

    @Test func aCancelledRequestIsACancelNotAnError() async {
        let rig = Rig(approveAfter: .max, failingPolls: [1], pollError: .cancelled)
        let signIn = JellyfinSignIn(registry: rig.registry, pollInterval: .milliseconds(5), timeout: .seconds(5))
        await signIn.check(address: "jf.local:8096")
        await signIn.startQuickConnect()
        #expect(signIn.error == nil)
        #expect(signIn.code == nil)
    }

    @Test func checkingAnotherAddressStopsAQuickConnectInFlight() async {
        let rig = Rig(approveAfter: .max)
        let signIn = JellyfinSignIn(registry: rig.registry, pollInterval: .milliseconds(5), timeout: .seconds(30))
        await signIn.check(address: "jf.local:8096")
        let task = Task { await signIn.startQuickConnect() }
        try? await Task.sleep(for: .milliseconds(40))
        #expect(signIn.code == "123456")
        await signIn.check(address: "other.local:8096")
        await task.value
        #expect(signIn.code == nil)
        #expect(signIn.error == nil)
        #expect(signIn.addedServer == nil)
    }

    @Test func appModelWithOnlyAJellyfinServerIsSignedIn() async {
        let transport = Transport()
        let factory = ServiceFactory(makePutio: { _ in FakePutio() }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil },
                                     makeJellyfin: { JellyfinClient(baseURL: $0, auth: $1, transport: transport) })
        let model = AppModel(tokens: InMemoryTokenStore([.tmdb: "t"]), defaults: testDefaults(),
                             store: LocalStore(fileURL: nil), factory: factory)
        #expect(!model.isSignedIn)
        await model.registry.add(server: home, token: "TOKEN")
        #expect(model.isSignedIn)
        #expect(model.isReady)
        #expect(model.putio == nil)
        await model.registry.remove(serverID: "SID")
        #expect(!model.isSignedIn)
    }
}

/// An in-memory token store that records which account items were written.
private final class RecordingTokens: TokenStore, @unchecked Sendable {
    private let inner = InMemoryTokenStore()
    private let lock = NSLock()
    private var _rewrites: [String] = []
    var rewrites: [String] {
        get { lock.withLock { _rewrites } }
        set { lock.withLock { _rewrites = newValue } }
    }
    func read(_ key: TokenKey) -> String? { inner.read(key) }
    func write(_ value: String?, for key: TokenKey) { inner.write(value, for: key) }
    func read(account: String) -> String? { inner.read(account: account) }
    func write(_ value: String?, account: String) {
        lock.withLock { _rewrites.append(account) }
        inner.write(value, account: account)
    }
}
