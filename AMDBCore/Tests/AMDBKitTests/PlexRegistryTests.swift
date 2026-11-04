import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// plex.tv and the account's servers: the PIN is claimed on poll `claimAfter`; polls in `failingPolls` fail with a
/// network error; `pinStatus` answers every poll instead (404: the PIN expired).
private final class PlexTV: @unchecked Sendable {
    private let lock = NSLock()
    private var polls = 0
    let claimAfter: Int
    let failingPolls: Set<Int>
    let pinStatus: Int?
    let resources: String?
    init(claimAfter: Int = 2, failingPolls: Set<Int> = [], pinStatus: Int? = nil, resources: String? = nil) {
        self.claimAfter = claimAfter; self.failingPolls = failingPolls; self.pinStatus = pinStatus; self.resources = resources
    }

    func respond(_ request: URLRequest) throws -> (Int, Data) {
        let url = request.url!
        guard url.host() == "plex.tv" else { return plexLibraryResponse(request) }
        switch url.path {
        case "/api/v2/pins": return (201, plexFixture("pin"))
        case "/api/v2/pins/1234567890":
            let n = lock.withLock { polls += 1; return polls }
            if failingPolls.contains(n) { throw URLError(.networkConnectionLost) }
            if let pinStatus { return (pinStatus, Data()) }
            return (200, plexFixture(n >= claimAfter ? "pin-claimed" : "pin"))
        case "/api/v2/user": return (200, plexFixture("user"))
        case "/api/v2/resources": return (200, resources.map { Data($0.utf8) } ?? plexFixture("resources"))
        default: return (404, Data())
        }
    }
}

@MainActor private struct Rig {
    let tokens = InMemoryTokenStore()
    let store: LocalStore
    let defaults = testDefaults()
    let transport: PlexTransport
    let registry: SourceRegistry
    let library: LibraryIndex
    let factory: ServiceFactory

    init(_ plex: PlexTV = PlexTV(), store: LocalStore = LocalStore(fileURL: nil)) {
        self.store = store
        let transport = PlexTransport { try plex.respond($0) }
        self.transport = transport
        library = LibraryIndex(store: store)
        factory = ServiceFactory(
            makePutio: { _ in FakePutio() }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil },
            makeJellyfin: { JellyfinClient(baseURL: $0, auth: $1, transport: transport) },
            makePlex: { PlexClient(auth: $0, transport: transport) },
            makePlexServer: { PlexServerClient(baseURL: $0, token: $1, auth: $2, transport: transport) })
        registry = SourceRegistry(tokens: tokens, store: store, defaults: defaults, factory: factory, library: library,
                                  deviceName: "iPad", appVersion: "1.0")
    }
}

private let account = PlexAccount(username: "amir", uuid: "0123456789abcdef")
private let serverA = PlexServer(name: "Living Room Server", clientIdentifier: "srv-aaa", accessToken: "SERVERTOKEN-A", connections: [
    PlexConnection(uri: plexLocal, isLocal: true, isRelay: false),
    PlexConnection(uri: plexRemote, isLocal: false, isRelay: false),
    PlexConnection(uri: plexRelay, isLocal: false, isRelay: true),
])
private let serverB = PlexServer(name: "Friend's Server", clientIdentifier: "srv-bbb", accessToken: "SERVERTOKEN-B", connections: [
    PlexConnection(uri: URL(string: "https://198-51-100-7.def.plex.direct:443")!, isLocal: false, isRelay: false),
])
private let jellyfin = JellyfinServer(serverID: "SID", name: "Home", address: URL(string: "http://jf.local:8096")!,
                                      userID: "UID", userName: "me")

@MainActor @Suite struct PlexRegistryTests {
    // MARK: Saved state

    @Test func localStateRoundTripsThePlexAccountAndOldFilesLoad() throws {
        var state = LocalState()
        state.plexAccount = account
        var record = PlexServerRecord(serverA)
        record.connection = plexRemote
        record.isHidden = true
        state.plexServers = [record]
        let decoded = try JSONDecoder().decode(LocalState.self, from: JSONEncoder().encode(state))
        #expect(decoded.plexAccount == account)
        #expect(decoded.plexServers == [record])
        #expect(decoded.plexServers.first?.connectionKind == .remote)
        let old = try JSONDecoder().decode(LocalState.self, from: Data(#"{"recentSearches":["dune"]}"#.utf8))
        #expect(old.plexAccount == nil)
        #expect(old.plexServers.isEmpty)
        // A record saved without the hidden flag or a chosen connection.
        let minimal = #"{"plexServers":[{"serverID":"s","name":"N","connections":[]}]}"#
        let loaded = try JSONDecoder().decode(LocalState.self, from: Data(minimal.utf8))
        #expect(loaded.plexServers == [PlexServerRecord(serverID: "s", name: "N", connections: [])])
    }

    @Test func oneUnreadableServerRecordDoesntDropTheOthers() throws {
        let json = #"{"plexServers":[{"serverID":"a","name":"A"},{"name":"no id"},{"serverID":"b","name":"B","isHidden":true}]}"#
        let state = try JSONDecoder().decode(LocalState.self, from: Data(json.utf8))
        #expect(state.plexServers.map(\.serverID) == ["a", "b"])
        #expect(state.plexServers[1].isHidden)
    }

    @Test func recordsKeepTheConnectionsInOrderOfPreference() {
        let record = PlexServerRecord(serverA)
        #expect(record.serverID == "srv-aaa")
        #expect(record.name == "Living Room Server")
        #expect(record.connection == nil)
        #expect(!record.isHidden)
        #expect(record.preferredConnections.map(\.uri) == [plexLocal, plexRemote, plexRelay])
        #expect(record.connections.map(\.kind) == [.local, .remote, .relay])
    }

    @Test func plexServersSurviveARestart() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "state-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = Rig(store: LocalStore(fileURL: url))
        await first.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA])
        let again = Rig(store: LocalStore(fileURL: url))
        #expect(again.registry.plexAccount == account)
        #expect(again.registry.plexServers.map(\.serverID) == ["srv-aaa"])
    }

    // MARK: Account

    @Test func addingTheAccountSavesTokensAndBuildsOneSourcePerServer() async {
        let rig = Rig()
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        await rig.registry.add(server: jellyfin, token: "JF")
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA, serverB])
        #expect(changes == 2)
        #expect(rig.registry.plexAccount == account)
        #expect(rig.registry.plexServers.map(\.serverID) == ["srv-aaa", "srv-bbb"])
        #expect(rig.tokens.read(account: "plex.account") == "ACCOUNTTOKEN")
        #expect(rig.tokens.read(account: "plex.srv-aaa") == "SERVERTOKEN-A")
        #expect(rig.tokens.read(account: "plex.srv-bbb") == "SERVERTOKEN-B")
        let saved = await rig.store.snapshot
        #expect(saved.plexAccount == account)
        #expect(saved.plexServers.map(\.serverID) == ["srv-aaa", "srv-bbb"])
        // put.io, then Jellyfin, then Plex.
        #expect(rig.registry.sources(putio: FakePutio()).map(\.key)
                == [.putio, .jellyfin(serverID: "SID"), .plex(serverID: "srv-aaa"), .plex(serverID: "srv-bbb")])
        #expect(rig.registry.sources(putio: nil).first?.key == .jellyfin(serverID: "SID"))
        #expect(rig.registry.sources(putio: nil).first { $0.key == .plex(serverID: "srv-aaa") }?.displayName == "Living Room Server")
    }

    @Test func oneSourceInstancePerServer() async throws {
        let rig = Rig()
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA])
        let record = try #require(rig.registry.plexServers.first)
        let first = try #require(rig.registry.plexSource(for: record))
        #expect(rig.registry.plexSource(for: record)?.connector === first.connector)
        // A remembered connection doesn't make a new one (its play sessions live in the instance).
        await rig.registry.rememberConnection(plexRemote, serverID: "srv-aaa")
        let updated = try #require(rig.registry.plexServers.first)
        #expect(updated.connection == plexRemote)
        #expect(rig.registry.plexSource(for: updated)?.connector === first.connector)
        #expect(await rig.store.snapshot.plexServers.first?.connection == plexRemote)
        // Another token does.
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [
            PlexServer(name: serverA.name, clientIdentifier: "srv-aaa", accessToken: "NEW", connections: serverA.connections),
        ])
        let replaced = try #require(rig.registry.plexServers.first)
        #expect(rig.registry.plexSource(for: replaced)?.connector !== first.connector)
    }

    @Test func theSourceRemembersTheConnectionThatAnswered() async throws {
        let rig = Rig()
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA])
        let source = try #require(rig.registry.sources(putio: nil).first)
        _ = try await source.library()
        #expect(rig.registry.plexServers.first?.connection == plexLocal)
        #expect(rig.registry.plexServers.first?.connectionKind == .local)
        #expect(await rig.store.snapshot.plexServers.first?.connection == plexLocal)
        // The server's own token is used against the server.
        let read = try #require(rig.transport.requests.first { $0.url?.path == "/library/sections" })
        #expect(read.value(forHTTPHeaderField: "X-Plex-Token") == "SERVERTOKEN-A")
        #expect(read.value(forHTTPHeaderField: "X-Plex-Client-Identifier") == rig.registry.deviceID)
    }

    @Test func readdingReplacesServersByIDKeepingHiddenAndConnection() async throws {
        let rig = Rig()
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA, serverB])
        await rig.registry.setHidden(true, serverID: "srv-bbb")
        await rig.registry.rememberConnection(plexRemote, serverID: "srv-aaa")
        let renamed = PlexServer(name: "Den", clientIdentifier: "srv-aaa", accessToken: "SERVERTOKEN-A", connections: serverA.connections)
        let newServer = PlexServer(name: "New", clientIdentifier: "srv-ccc", accessToken: "C", connections: [])
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN2", servers: [renamed, serverB, newServer])
        #expect(rig.registry.plexServers.map(\.serverID) == ["srv-aaa", "srv-bbb", "srv-ccc"])
        #expect(rig.registry.plexServers.map(\.name) == ["Den", "Friend's Server", "New"])
        #expect(rig.registry.plexServers.map(\.isHidden) == [false, true, false])
        #expect(rig.registry.plexServers.first?.connection == plexRemote)
        #expect(rig.tokens.read(account: "plex.account") == "ACCOUNTTOKEN2")
        #expect(rig.tokens.read(account: "plex.srv-ccc") == "C")
    }

    @Test func readdingDropsServersTheAccountNoLongerReaches() async {
        let rig = Rig()
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA, serverB])
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA])
        #expect(rig.registry.plexServers.map(\.serverID) == ["srv-aaa"])
        #expect(rig.tokens.read(account: "plex.srv-bbb") == nil)
    }

    @Test func hiddenServersArentSources() async {
        let rig = Rig()
        var changes = 0
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA, serverB])
        rig.registry.onChange = { changes += 1 }
        await rig.registry.setHidden(true, serverID: "srv-aaa")
        #expect(changes == 1)
        #expect(rig.registry.sources(putio: nil).map(\.key) == [.plex(serverID: "srv-bbb")])
        #expect(await rig.store.snapshot.plexServers.first?.isHidden == true)
        // Still listed, with its token.
        #expect(rig.registry.plexServers.count == 2)
        #expect(rig.tokens.read(account: "plex.srv-aaa") == "SERVERTOKEN-A")
        await rig.registry.setHidden(false, serverID: "srv-aaa")
        #expect(rig.registry.sources(putio: nil).map(\.key) == [.plex(serverID: "srv-aaa"), .plex(serverID: "srv-bbb")])
    }

    @Test func hidingAServerTakesItsEntriesOutOfTheLibrary() async {
        let rig = Rig()
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA])
        rig.library.configure(sources: rig.registry.sources(putio: nil) + [FakeSource(serverID: "SID", items: [
            FakeSource.item("x", name: "X.mkv", serverID: "SID"),
        ])], putio: nil, catalog: FakeCatalog())
        await rig.library.refresh()
        #expect(rig.library.entries.contains { $0.sourceKey == .plex(serverID: "srv-aaa") })
        await rig.registry.setHidden(true, serverID: "srv-aaa")
        #expect(!rig.library.entries.contains { $0.sourceKey == .plex(serverID: "srv-aaa") })
        #expect(rig.library.entries.contains { $0.sourceKey == .jellyfin(serverID: "SID") })
    }

    @Test func removingTheAccountRemovesItsServersTokensAndEntries() async {
        let rig = Rig()
        await rig.registry.add(server: jellyfin, token: "JF")
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA, serverB])
        rig.library.configure(sources: rig.registry.sources(putio: nil).filter { $0.key != .jellyfin(serverID: "SID") }
                                + [FakeSource(serverID: "SID", items: [FakeSource.item("x", name: "X.mkv", serverID: "SID")])],
                              putio: nil, catalog: FakeCatalog())
        await rig.library.refresh()
        #expect(rig.library.entries.contains { $0.sourceKey == .plex(serverID: "srv-aaa") })
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        await rig.registry.removePlexAccount()
        #expect(changes == 1)
        #expect(rig.registry.plexAccount == nil)
        #expect(rig.registry.plexServers.isEmpty)
        #expect(rig.tokens.read(account: "plex.account") == nil)
        #expect(rig.tokens.read(account: "plex.srv-aaa") == nil)
        #expect(rig.tokens.read(account: "plex.srv-bbb") == nil)
        let saved = await rig.store.snapshot
        #expect(saved.plexAccount == nil)
        #expect(saved.plexServers.isEmpty)
        #expect(saved.jellyfinServers == [jellyfin])
        #expect(!rig.library.entries.contains { if case .plex? = $0.sourceKey { true } else { false } })
        #expect(rig.library.entries.contains { $0.sourceKey == .jellyfin(serverID: "SID") })
        #expect(rig.registry.sources(putio: nil).map(\.key) == [.jellyfin(serverID: "SID")])
    }

    // MARK: Sign-in

    @Test func signInPublishesTheCodePollsThenAddsTheAccountAndServers() async throws {
        let rig = Rig(PlexTV(claimAfter: 10))
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        let signIn = PlexSignIn(registry: rig.registry, pollInterval: .milliseconds(5), timeout: .seconds(5))
        let task = Task { await signIn.start() }
        // The code shows while it waits.
        var shown: String?
        for _ in 0..<200 where shown == nil {
            shown = signIn.code
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(shown == "AB12")
        await task.value
        #expect(signIn.error == nil)
        #expect(signIn.code == nil)
        #expect(signIn.account == account)
        #expect(rig.registry.plexAccount == account)
        // Only the resources that are servers (and decode).
        #expect(rig.registry.plexServers.map(\.serverID) == ["srv-aaa", "srv-bbb"])
        #expect(rig.tokens.read(account: "plex.account") == "ACCOUNTTOKEN")
        #expect(rig.tokens.read(account: "plex.srv-aaa") == "SERVERTOKEN-A")
        #expect(changes == 1)
        let polls = rig.transport.requests.filter { $0.url!.path == "/api/v2/pins/1234567890" }
        #expect(polls.count == 10)
        // plex.tv hears this install's id; the account calls carry the account's token.
        let pin = try #require(rig.transport.requests.first { $0.url!.path == "/api/v2/pins" })
        #expect(pin.value(forHTTPHeaderField: "X-Plex-Client-Identifier") == rig.registry.deviceID)
        #expect(pin.value(forHTTPHeaderField: "X-Plex-Token") == nil)
        let resources = try #require(rig.transport.requests.first { $0.url!.path == "/api/v2/resources" })
        #expect(resources.value(forHTTPHeaderField: "X-Plex-Token") == "ACCOUNTTOKEN")
    }

    @Test func anExpiredPinSaysSo() async {
        let rig = Rig(PlexTV(pinStatus: 404))
        let signIn = PlexSignIn(registry: rig.registry, pollInterval: .milliseconds(5), timeout: .seconds(5))
        await signIn.start()
        #expect(signIn.error == "The code expired. Try again.")
        #expect(signIn.code == nil)
        #expect(rig.registry.plexAccount == nil)
        #expect(rig.transport.requests.filter { $0.url!.path == "/api/v2/pins/1234567890" }.count == 1)
    }

    @Test func demoSignInShowsItsCodeWithoutTheNetwork() async {
        let rig = Rig(PlexTV(claimAfter: 1))
        let signIn = PlexSignIn(registry: rig.registry, pollInterval: .milliseconds(5), timeout: .seconds(30), demoCode: "DEMO")
        let running = Task { await signIn.start() }
        try? await Task.sleep(for: .milliseconds(100))
        #expect(signIn.code == "DEMO")
        signIn.cancel()
        running.cancel()
        await running.value
        #expect(rig.transport.requests.isEmpty)
        #expect(rig.registry.plexAccount == nil)
    }

    @Test func signInStopsAtTheTimeout() async {
        let rig = Rig(PlexTV(claimAfter: .max))
        let signIn = PlexSignIn(registry: rig.registry, pollInterval: .milliseconds(5), timeout: .milliseconds(60))
        await signIn.start()
        #expect(signIn.error == "The code expired. Try again.")
        #expect(signIn.code == nil)
        #expect(rig.registry.plexAccount == nil)
    }

    @Test func signInToleratesThreeFailedPolls() async {
        let rig = Rig(PlexTV(claimAfter: 5, failingPolls: [2, 3, 4]))
        let signIn = PlexSignIn(registry: rig.registry, pollInterval: .milliseconds(5), timeout: .seconds(5))
        await signIn.start()
        #expect(signIn.error == nil)
        #expect(rig.registry.plexAccount == account)
    }

    @Test func signInGivesUpAfterMoreFailedPolls() async {
        let rig = Rig(PlexTV(claimAfter: .max, failingPolls: [1, 2, 3, 4]))
        let signIn = PlexSignIn(registry: rig.registry, pollInterval: .milliseconds(5), timeout: .seconds(5))
        await signIn.start()
        #expect(signIn.error != nil)
        #expect(signIn.code == nil)
        #expect(rig.registry.plexAccount == nil)
    }

    @Test func cancellingStopsQuietly() async throws {
        let rig = Rig(PlexTV(claimAfter: .max))
        let signIn = PlexSignIn(registry: rig.registry, pollInterval: .milliseconds(5), timeout: .seconds(30))
        let task = Task { await signIn.start() }
        try await Task.sleep(for: .milliseconds(40))
        task.cancel()
        await task.value
        #expect(signIn.error == nil)
        #expect(signIn.code == nil)
        #expect(rig.registry.plexAccount == nil)

        let again = Task { await signIn.start() }
        try await Task.sleep(for: .milliseconds(40))
        signIn.cancel()
        await again.value
        #expect(signIn.error == nil)
        #expect(signIn.code == nil)
        #expect(rig.registry.plexAccount == nil)
    }

    @Test func anAccountWithoutServersStillSignsIn() async {
        let rig = Rig(PlexTV(claimAfter: 1, resources: "[]"))
        let signIn = PlexSignIn(registry: rig.registry, pollInterval: .milliseconds(5), timeout: .seconds(5))
        await signIn.start()
        #expect(signIn.error == nil)
        #expect(rig.registry.plexAccount == account)
        #expect(rig.registry.plexServers.isEmpty)
    }

    // MARK: Account token gone

    @Test func aMissingAccountTokenAsksToSignInAgainAndReadsNoServers() async throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "state-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = Rig(store: LocalStore(fileURL: url))
        await first.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA])
        #expect(!first.registry.plexNeedsSignIn)
        // Restored on another device: the state came along, the device-only keychain items didn't.
        let restored = Rig(store: LocalStore(fileURL: url))
        #expect(restored.registry.plexAccount == account)
        #expect(restored.registry.plexNeedsSignIn)
        #expect(restored.registry.sources(putio: nil).isEmpty)
        // Signing in again clears it.
        await restored.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA])
        #expect(!restored.registry.plexNeedsSignIn)
        #expect(restored.registry.sources(putio: nil).map(\.key) == [.plex(serverID: "srv-aaa")])
    }

    @Test func anAccountTokenThatGoesAwayIsNoticedWhenTheSourcesAreBuilt() async {
        let rig = Rig()
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA])
        rig.tokens.write(nil, account: "plex.account")
        #expect(rig.registry.sources(putio: nil).isEmpty)
        #expect(rig.registry.plexNeedsSignIn)
        // Nothing is asked of plex.tv without the token either.
        rig.registry.now = { Date().addingTimeInterval(2 * 86400) }
        await rig.registry.refreshPlexServersIfDue()
        #expect(!rig.transport.requests.contains { $0.url?.path == "/api/v2/resources" })
        await rig.registry.removePlexAccount()
        #expect(!rig.registry.plexNeedsSignIn)
    }

    // MARK: Daily server refresh

    @Test func theServerListIsRefreshedOnceADayKeepingHiddenAndConnection() async throws {
        let rig = Rig()
        let serverC = PlexServer(name: "Old", clientIdentifier: "srv-ccc", accessToken: "C", connections: [])
        let stale = PlexServer(name: serverA.name, clientIdentifier: "srv-aaa", accessToken: "OLD-TOKEN", connections: serverA.connections)
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [stale, serverC])
        await rig.registry.setHidden(true, serverID: "srv-aaa")
        await rig.registry.rememberConnection(plexRemote, serverID: "srv-aaa")
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        func resourceCalls() -> [URLRequest] { rig.transport.requests.filter { $0.url?.path == "/api/v2/resources" } }
        // Just signed in: not due.
        await rig.registry.refreshPlexServersIfDue()
        #expect(resourceCalls().isEmpty)
        // A day later plex.tv lists A (new token) and B; C is gone.
        let later = Date().addingTimeInterval(86400 + 60)
        rig.registry.now = { later }
        await rig.registry.refreshPlexServersIfDue()
        #expect(resourceCalls().count == 1)
        #expect(resourceCalls().first?.value(forHTTPHeaderField: "X-Plex-Token") == "ACCOUNTTOKEN")
        #expect(rig.registry.plexServers.map(\.serverID) == ["srv-aaa", "srv-bbb"])
        #expect(rig.registry.plexServers.first?.isHidden == true)
        #expect(rig.registry.plexServers.first?.connection == plexRemote)
        #expect(rig.tokens.read(account: "plex.srv-aaa") == "SERVERTOKEN-A")
        #expect(rig.tokens.read(account: "plex.srv-bbb") == "SERVERTOKEN-B")
        #expect(rig.tokens.read(account: "plex.srv-ccc") == nil)
        #expect(await rig.store.snapshot.plexServers.map(\.serverID) == ["srv-aaa", "srv-bbb"])
        #expect(changes == 1)
        // Not again the same day.
        rig.registry.now = { later.addingTimeInterval(3600) }
        await rig.registry.refreshPlexServersIfDue()
        #expect(resourceCalls().count == 1)
        // The next day: the same list, nothing changes and the app isn't told.
        rig.registry.now = { later.addingTimeInterval(86400 + 60) }
        await rig.registry.refreshPlexServersIfDue()
        #expect(resourceCalls().count == 2)
        #expect(changes == 1)
    }

    @Test func aFailedRefreshChangesNothingAndIsTriedAgain() async {
        let rig = Rig(PlexTV(resources: "not json"))
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA])
        rig.registry.now = { Date().addingTimeInterval(2 * 86400) }
        await rig.registry.refreshPlexServersIfDue()
        await rig.registry.refreshPlexServersIfDue()
        #expect(rig.transport.requests.filter { $0.url?.path == "/api/v2/resources" }.count == 2)
        #expect(rig.registry.plexServers.map(\.serverID) == ["srv-aaa"])
    }

    @Test func anEmptyRefreshKeepsTheKnownServers() async {
        let rig = Rig(PlexTV(resources: "[]"))
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA])
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        rig.registry.now = { Date().addingTimeInterval(2 * 86400) }
        await rig.registry.refreshPlexServersIfDue()
        #expect(rig.transport.requests.contains { $0.url?.path == "/api/v2/resources" })
        #expect(rig.registry.plexServers.map(\.serverID) == ["srv-aaa"])
        #expect(rig.tokens.read(account: "plex.srv-aaa") == "SERVERTOKEN-A")
        #expect(changes == 0)
        // Only an explicit sign-in replaces the list.
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [])
        #expect(rig.registry.plexServers.isEmpty)
    }

    @Test func aLibraryReadStartsTheRefreshWhenDue() async throws {
        let rig = Rig()
        await rig.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA])
        rig.registry.now = { Date().addingTimeInterval(2 * 86400) }
        let source = try #require(rig.registry.sources(putio: nil).first)
        _ = try await source.library()
        for _ in 0..<100 where rig.registry.plexServers.count < 2 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(rig.registry.plexServers.map(\.serverID) == ["srv-aaa", "srv-bbb"])
    }

    // MARK: App

    @Test func appModelWithOnlyPlexIsSignedIn() async {
        let rig = Rig()
        let model = AppModel(tokens: InMemoryTokenStore([.tmdb: "t"]), defaults: testDefaults(),
                             store: LocalStore(fileURL: nil), factory: rig.factory)
        #expect(!model.isSignedIn)
        await model.registry.addPlexAccount(account, token: "ACCOUNTTOKEN", servers: [serverA])
        #expect(model.isSignedIn)
        #expect(model.isReady)
        #expect(model.putio == nil)
        #expect(model.library.sources.map(\.key) == [.plex(serverID: "srv-aaa")])
        await model.registry.removePlexAccount()
        #expect(!model.isSignedIn)
    }
}
