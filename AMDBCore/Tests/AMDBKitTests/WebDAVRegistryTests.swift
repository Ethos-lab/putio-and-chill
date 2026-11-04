import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@MainActor private struct Rig {
    let tokens: any TokenStore
    let store: LocalStore
    let defaults = testDefaults()
    let tree = DAVTree(davLibrary)
    let registry: SourceRegistry
    let library: LibraryIndex

    init(tokens: any TokenStore = InMemoryTokenStore(), store: LocalStore = LocalStore(fileURL: nil)) {
        self.tokens = tokens
        self.store = store
        library = LibraryIndex(store: store)
        let tree = tree
        let factory = ServiceFactory(makePutio: { _ in FakePutio() }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil },
                                     makeWebDAV: { WebDAVClient(baseURL: $0, credentials: $1, transport: tree) })
        registry = SourceRegistry(tokens: tokens, store: store, defaults: defaults, factory: factory, library: library,
                                  deviceName: "iPad", appVersion: "1.0")
    }
}

private let nas = WebDAVServer(id: "D1", name: "NAS", address: URL(string: "http://nas.local:8097")!)
private let locked = WebDAVServer(id: "D2", name: "Locked", address: URL(string: "http://nas.local:8098")!, username: "me")
private let jellyfin = JellyfinServer(serverID: "SID", name: "Home", address: URL(string: "http://jf.local:8096")!,
                                      userID: "UID", userName: "me")

private func temporaryStateURL() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "state-\(UUID().uuidString).json")
}

@MainActor @Suite struct WebDAVRegistryTests {
    @Test func localStateRoundTripsServersAndDropsOnlyABadRecord() throws {
        var state = LocalState()
        state.webdavServers = [nas, locked]
        let decoded = try JSONDecoder().decode(LocalState.self, from: JSONEncoder().encode(state))
        #expect(decoded.webdavServers == [nas, locked])
        let old = try JSONDecoder().decode(LocalState.self, from: Data(#"{"recentSearches":["dune"]}"#.utf8))
        #expect(old.webdavServers.isEmpty)
        #expect(old.recentSearches == ["dune"])
        // A record that doesn't read is dropped; the others and the rest of the file stay.
        let json = #"{"recentSearches":["x"],"webdavServers":[{"id":"D1","name":"NAS","address":"http://nas.local:8097"},{"name":"broken"}]}"#
        let lenient = try JSONDecoder().decode(LocalState.self, from: Data(json.utf8))
        #expect(lenient.webdavServers == [nas])
        #expect(lenient.recentSearches == ["x"])
        let wrongType = try JSONDecoder().decode(LocalState.self, from: Data(#"{"recentSearches":["y"],"webdavServers":7}"#.utf8))
        #expect(wrongType.webdavServers.isEmpty)
        #expect(wrongType.recentSearches == ["y"])
    }

    @Test func serversSurviveARestart() async {
        let url = temporaryStateURL()
        defer { try? FileManager.default.removeItem(at: url) }
        await LocalStore(fileURL: url).update { $0.webdavServers = [nas] }
        #expect(LocalStore(fileURL: url).initialWebDAVServers == [nas])
        let rig = Rig(store: LocalStore(fileURL: url))
        #expect(rig.registry.webdavServers == [nas])
    }

    @Test func addingAnOpenServerBuildsItsSource() async throws {
        let rig = Rig()
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        await rig.registry.addWebDAV(nas, password: nil)
        #expect(rig.registry.webdavServers == [nas])
        #expect(await rig.store.snapshot.webdavServers == [nas])
        #expect(rig.tokens.read(account: "webdav.D1") == nil)
        #expect(changes == 1)
        let sources = rig.registry.sources(putio: nil)
        #expect(sources.map(\.key) == [.webdav(id: "D1")])
        let source = try #require(sources.first as? WebDAVSource)
        #expect(source.client.credentials == nil)
        #expect(source.displayName == "NAS")
        // One instance per server while nothing about it changes.
        #expect(rig.registry.webdavSource(for: nas)?.client.baseURL == nas.address)
        let items = try await source.library()
        #expect(items.count == 7)
    }

    @Test func aSignedInServersPasswordIsInTheKeychain() async throws {
        let rig = Rig()
        await rig.registry.addWebDAV(locked, password: "pw")
        #expect(rig.tokens.read(account: "webdav.D2") == "pw")
        #expect(rig.registry.webdavNeedsSignIn.isEmpty)
        let source = try #require(rig.registry.sources(putio: nil).first as? WebDAVSource)
        #expect(source.client.credentials == WebDAVCredentials(username: "me", password: "pw"))
        // Saved state never has the password.
        let saved = try JSONEncoder().encode(await rig.store.snapshot)
        #expect(!String(decoding: saved, as: UTF8.self).contains("pw\""))
    }

    @Test func anEmptyPasswordMeansNoPasswordNeeded() async throws {
        let rig = Rig()
        await rig.registry.addWebDAV(locked, password: "")
        // Nothing is stored (the keychain keeps no empty items), and it isn't "signed out".
        #expect(rig.tokens.read(account: "webdav.D2") == nil)
        #expect(rig.registry.webdavNeedsSignIn.isEmpty)
        #expect(rig.registry.webdavServers.first?.hasPassword == false)
        let source = try #require(rig.registry.sources(putio: nil).first as? WebDAVSource)
        #expect(source.client.credentials == WebDAVCredentials(username: "me", password: ""))
        // It survives an edit and a restart of the list.
        var renamed = rig.registry.webdavServers[0]
        renamed.name = "Attic"
        await rig.registry.editWebDAV(renamed)
        #expect(rig.registry.webdavNeedsSignIn.isEmpty)
        #expect(rig.registry.sources(putio: nil).map(\.key) == [.webdav(id: "D2")])
        let decoded = try JSONDecoder().decode(WebDAVServer.self, from: JSONEncoder().encode(rig.registry.webdavServers[0]))
        #expect(!decoded.hasPassword)
        // A password typed later replaces it.
        await rig.registry.addWebDAV(renamed, password: "pw")
        #expect(rig.tokens.read(account: "webdav.D2") == "pw")
        #expect(rig.registry.webdavServers.first?.hasPassword == true)
        // Not typing one at all (nil) for a server that has none stored is still "needs sign-in".
        let other = WebDAVServer(id: "D9", name: "X", address: URL(string: "http://x.local")!, username: "me")
        await rig.registry.addWebDAV(other, password: nil)
        #expect(rig.registry.webdavNeedsSignIn == ["D9"])
    }

    @Test func editingKeepsThePasswordUnlessTheUsernameGoes() async throws {
        let rig = Rig()
        await rig.registry.addWebDAV(locked, password: "pw")
        var renamed = locked
        renamed.name = "Attic"
        renamed.address = URL(string: "http://attic.local:8098")!
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        await rig.registry.editWebDAV(renamed)
        #expect(rig.registry.webdavServers == [renamed])
        #expect(rig.tokens.read(account: "webdav.D2") == "pw")
        #expect(changes == 1)
        let source = try #require(rig.registry.sources(putio: nil).first as? WebDAVSource)
        #expect(source.client.baseURL == renamed.address)
        #expect(source.displayName == "Attic")
        // A new password: added again under the same id.
        await rig.registry.addWebDAV(renamed, password: "new")
        #expect(rig.registry.webdavServers.count == 1)
        #expect(rig.tokens.read(account: "webdav.D2") == "new")
        #expect((rig.registry.sources(putio: nil).first as? WebDAVSource)?.client.credentials?.password == "new")
        // No username any more: the password goes too.
        var anonymous = renamed
        anonymous.username = nil
        await rig.registry.editWebDAV(anonymous)
        #expect(rig.tokens.read(account: "webdav.D2") == nil)
        #expect((rig.registry.sources(putio: nil).first as? WebDAVSource)?.client.credentials == nil)
        // Editing a server that isn't listed changes nothing.
        await rig.registry.editWebDAV(nas)
        #expect(rig.registry.webdavServers == [anonymous])
    }

    @Test func editingTheUsernameResetsWhetherAPasswordIsNeeded() async throws {
        let rig = Rig()
        // A username with an empty password (the server needs none).
        await rig.registry.addWebDAV(locked, password: "")
        #expect(rig.registry.webdavServers.first?.hasPassword == false)
        // Another username: the old one's "no password" doesn't carry over; it needs signing in.
        var other = rig.registry.webdavServers[0]
        other.username = "you"
        await rig.registry.editWebDAV(other)
        #expect(rig.registry.webdavServers.first?.hasPassword == true)
        #expect(rig.registry.webdavNeedsSignIn == ["D2"])
        #expect(rig.registry.sources(putio: nil).isEmpty)
        await rig.registry.addWebDAV(other, password: "pw")
        #expect(rig.registry.webdavNeedsSignIn.isEmpty)
        // Another username again: the old one's password is dropped, and it needs signing in.
        var third = rig.registry.webdavServers[0]
        third.username = "them"
        await rig.registry.editWebDAV(third)
        #expect(rig.tokens.read(account: "webdav.D2") == nil)
        #expect(rig.registry.webdavNeedsSignIn == ["D2"])
        // The same username keeps what's saved, whatever the edited copy says about a password.
        await rig.registry.addWebDAV(third, password: "")
        var stale = rig.registry.webdavServers[0]
        stale.hasPassword = true
        stale.name = "Renamed"
        await rig.registry.editWebDAV(stale)
        #expect(rig.registry.webdavServers.first?.hasPassword == false)
        #expect(rig.registry.webdavNeedsSignIn.isEmpty)
        await rig.registry.addWebDAV(stale, password: "secret")
        var flagged = rig.registry.webdavServers[0]
        flagged.hasPassword = false
        await rig.registry.editWebDAV(flagged)
        #expect(rig.registry.webdavServers.first?.hasPassword == true)
        #expect(rig.tokens.read(account: "webdav.D2") == "secret")
        // No username: no password, and adding one back later needs signing in.
        var anonymous = rig.registry.webdavServers[0]
        anonymous.username = nil
        await rig.registry.editWebDAV(anonymous)
        #expect(rig.tokens.read(account: "webdav.D2") == nil)
        #expect(rig.registry.webdavNeedsSignIn.isEmpty)
        var named = rig.registry.webdavServers[0]
        named.username = "me"
        named.hasPassword = false
        await rig.registry.editWebDAV(named)
        #expect(rig.registry.webdavServers.first?.hasPassword == true)
        #expect(rig.registry.webdavNeedsSignIn == ["D2"])
    }

    @Test func aUsernameWithoutAPasswordNeedsSignIn() async throws {
        let url = temporaryStateURL()
        defer { try? FileManager.default.removeItem(at: url) }
        await LocalStore(fileURL: url).update { $0.webdavServers = [nas, locked] }
        // Restored on another device: the list came along, the device-only password didn't.
        let rig = Rig(store: LocalStore(fileURL: url))
        #expect(rig.registry.webdavNeedsSignIn == ["D2"])
        #expect(rig.registry.sources(putio: nil).map(\.key) == [.webdav(id: "D1")])
        await rig.registry.addWebDAV(locked, password: "pw")
        #expect(rig.registry.webdavNeedsSignIn.isEmpty)
        #expect(rig.registry.sources(putio: nil).map(\.key) == [.webdav(id: "D1"), .webdav(id: "D2")])
        // A password that goes away is noticed when the sources are built.
        rig.tokens.write(nil, account: "webdav.D2")
        #expect(rig.registry.sources(putio: nil).map(\.key) == [.webdav(id: "D1")])
        #expect(rig.registry.webdavNeedsSignIn == ["D2"])
        await rig.registry.removeWebDAV(id: "D2")
        #expect(rig.registry.webdavNeedsSignIn.isEmpty)
    }

    @Test func removeForgetsThePasswordTheServerAndItsEntries() async throws {
        let rig = Rig()
        await rig.registry.addWebDAV(locked, password: "pw")
        rig.library.configure(sources: rig.registry.sources(putio: nil), putio: nil, catalog: FakeCatalog())
        await rig.library.refresh()
        #expect(rig.library.entries.count == 7)
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        await rig.registry.removeWebDAV(id: "D2")
        #expect(rig.registry.webdavServers.isEmpty)
        #expect(rig.tokens.read(account: "webdav.D2") == nil)
        #expect(await rig.store.snapshot.webdavServers.isEmpty)
        #expect(rig.library.entries.isEmpty)
        #expect(changes == 1)
        #expect(rig.registry.sources(putio: nil).isEmpty)
    }

    @Test func sourcesComeInOrderPutioJellyfinPlexWebDAV() async {
        let url = temporaryStateURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let record = PlexServerRecord(PlexServer(name: "Plex", clientIdentifier: "srv-aaa", accessToken: "SRV", connections: []))
        await LocalStore(fileURL: url).update {
            $0.plexAccount = PlexAccount(username: "amir", uuid: "0123456789abcdef")
            $0.plexServers = [record]
        }
        let tokens = InMemoryTokenStore()
        tokens.write("ACC", account: "plex.account")
        tokens.write("SRV", account: "plex.srv-aaa")
        let rig = Rig(tokens: tokens, store: LocalStore(fileURL: url))
        await rig.registry.addWebDAV(nas, password: nil)
        await rig.registry.add(server: jellyfin, token: "TOKEN")
        #expect(rig.registry.sources(putio: FakePutio()).map(\.key)
            == [.putio, .jellyfin(serverID: "SID"), .plex(serverID: "srv-aaa"), .webdav(id: "D1")])
    }

    @Test func passwordsAreInTheDeviceOnlyMigration() async {
        let tokens = InMemoryTokenStore()
        let url = temporaryStateURL()
        defer { try? FileManager.default.removeItem(at: url) }
        await LocalStore(fileURL: url).update { $0.webdavServers = [nas, locked] }
        tokens.write("pw", account: "webdav.D2")
        let rig = Rig(tokens: tokens, store: LocalStore(fileURL: url))
        #expect(rig.registry.tokenMigrationAccounts == ["webdav.D1", "webdav.D2"])
        rig.registry.migrateTokensToDeviceOnly()
        #expect(tokens.read(account: "webdav.D2") == "pw")
        #expect(tokens.read(account: "webdav.D1") == nil)
    }

    @Test func appModelWithOnlyAWebDAVServerIsSignedIn() async {
        let tree = DAVTree(davLibrary)
        let factory = ServiceFactory(makePutio: { _ in FakePutio() }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil },
                                     makeWebDAV: { WebDAVClient(baseURL: $0, credentials: $1, transport: tree) })
        let model = AppModel(tokens: InMemoryTokenStore([.tmdb: "t"]), defaults: testDefaults(),
                             store: LocalStore(fileURL: nil), factory: factory)
        #expect(!model.isSignedIn)
        await model.registry.addWebDAV(nas, password: nil)
        #expect(model.isSignedIn)
        await model.registry.removeWebDAV(id: "D1")
        #expect(!model.isSignedIn)
    }

    // MARK: Addresses

    @Test(arguments: [
        ("192.168.1.5:8080", "http://192.168.1.5:8080"),
        ("nas.local:5005", "http://nas.local:5005"),
        ("nas", "http://nas"),
        ("dav.example.com/remote.php/dav/files/amir/", "https://dav.example.com/remote.php/dav/files/amir"),
        ("https://u:p@dav.example.com/dav", "https://dav.example.com/dav"),
        ("http://localhost:8097/", "http://localhost:8097"),
    ])
    func normalizesAddresses(input: String, expected: String) throws {
        #expect(try WebDAVServer.normalize(input).absoluteString == expected)
    }

    @Test func plainHTTPOutsideTheHomeNetworkIsRefused() {
        #expect(throws: WebDAVAddressError.insecureRemote) { try WebDAVServer.normalize("http://dav.example.com") }
        #expect(throws: WebDAVAddressError.invalid) { try WebDAVServer.normalize(" ") }
        #expect(throws: WebDAVAddressError.invalid) { try WebDAVServer.normalize("ftp://nas.local") }
        #expect(WebDAVAddressError.insecureRemote.localizedDescription == "Use https:// for servers outside your home network.")
    }

    @Test func aNewServerGetsItsOwnIDAndTheHostAsItsName() throws {
        let a = try WebDAVServer.make(address: "nas.local:8097", name: "  ", username: " ")
        let b = try WebDAVServer.make(address: "nas.local:8097", name: "Films", username: "me")
        #expect(a.id != b.id)
        #expect(!a.id.isEmpty)
        #expect(a.name == "nas.local")
        #expect(a.username == nil)
        #expect(b.name == "Films")
        #expect(b.username == "me")
        #expect(b.address.absoluteString == "http://nas.local:8097")
    }
}
