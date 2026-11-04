import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@MainActor private func rig(_ tree: DAVTree = DAVTree(davLibrary), tokens: InMemoryTokenStore = InMemoryTokenStore()) -> (SourceRegistry, WebDAVSetup) {
    let store = LocalStore(fileURL: nil)
    let factory = ServiceFactory(makePutio: { _ in FakePutio() }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil },
                                 makeWebDAV: { WebDAVClient(baseURL: $0, credentials: $1, transport: tree) })
    let registry = SourceRegistry(tokens: tokens, store: store, defaults: testDefaults(), factory: factory,
                                  library: LibraryIndex(store: store), deviceName: "iPad", appVersion: "1.0")
    return (registry, WebDAVSetup(registry: registry))
}

@MainActor @Suite struct WebDAVSetupTests {
    @Test func addChecksThenSavesWithTheHostAsName() async {
        let (registry, setup) = rig()
        await setup.add(address: "nas.local:8097", name: " ", username: "", password: "")
        #expect(setup.error == nil)
        #expect(registry.webdavServers.map(\.name) == ["nas.local"])
        #expect(setup.saved?.address == URL(string: "http://nas.local:8097"))
    }

    @Test func badAddressesShowAnInlineError() async {
        let (registry, setup) = rig()
        await setup.add(address: "", name: "", username: "", password: "")
        #expect(setup.error == WebDAVAddressError.invalid.errorDescription)
        await setup.add(address: "http://dav.example.com", name: "", username: "", password: "")
        #expect(setup.error == WebDAVAddressError.insecureRemote.errorDescription)
        #expect(registry.webdavServers.isEmpty)
    }

    @Test func aServerThatDoesNotAnswerIsNotSaved() async {
        let (registry, setup) = rig(DAVTree([:]))
        await setup.add(address: "nas.local:8097", name: "", username: "", password: "")
        #expect(setup.error == "Nothing is at that address. Check the path.")
        #expect(registry.webdavServers.isEmpty)
        #expect(setup.saved == nil)
    }

    @Test func addWithCredentialsSendsThemAndKeepsThePassword() async {
        let tree = DAVTree(davLibrary)
        let (registry, setup) = rig(tree)
        await setup.add(address: "nas.local:8097", name: "NAS", username: "me", password: "pw")
        #expect(tree.requests.first?.value(forHTTPHeaderField: "Authorization")?.hasPrefix("Basic ") == true)
        #expect(registry.webdavServers.first?.username == "me")
        #expect(registry.webdavNeedsSignIn.isEmpty)
    }

    /// The form empties its password field in `beforeSaving`: it runs after the check and before anything is saved
    /// (saving the first source can close the screen the form came from), and not at all when the check fails.
    @Test func beforeSavingRunsAfterTheCheckAndBeforeTheSave() async {
        let tree = DAVTree(davLibrary)
        let (registry, setup) = rig(tree)
        var calls: [(requests: Int, servers: Int)] = []
        await setup.add(address: "nas.local:8097", name: "NAS", username: "me", password: "pw") {
            calls.append((tree.requests.count, registry.webdavServers.count))
        }
        #expect(calls.count == 1)
        #expect(calls.first?.requests ?? 0 > 0)
        #expect(calls.first?.servers == 0)
        #expect(registry.webdavServers.count == 1)
        // An edit too, with and without a new password.
        let server = registry.webdavServers[0]
        await setup.edit(server, name: "Den", username: "me", password: "new") { calls.append((0, registry.webdavServers.count)) }
        await setup.edit(server, name: "Den 2", username: "me", password: "") {
            calls.append((0, registry.webdavServers.first?.name == "Den" ? 1 : 0))
        }
        #expect(calls.count == 3 && calls[2].servers == 1)
        // A failed check saves nothing and leaves the field alone.
        let (other, failing) = rig(DAVTree([:]))
        var called = false
        await failing.add(address: "nas.local:8097", name: "", username: "me", password: "pw") { called = true }
        #expect(!called)
        #expect(other.webdavServers.isEmpty)
    }

    @Test func editRenamesWithoutAskingForThePassword() async {
        let (registry, setup) = rig()
        await setup.add(address: "nas.local:8097", name: "NAS", username: "me", password: "pw")
        let server = registry.webdavServers[0]
        await setup.edit(server, name: "Den", username: "me", password: "")
        #expect(setup.error == nil)
        #expect(registry.webdavServers.map(\.name) == ["Den"])
        #expect(registry.webdavNeedsSignIn.isEmpty)
    }

    @Test func aNewUsernameIsCheckedWithItsPasswordOrNone() async {
        let tokens = InMemoryTokenStore()
        let tree = DAVTree(davLibrary)
        let (registry, setup) = rig(tree, tokens: tokens)
        await setup.add(address: "nas.local:8097", name: "NAS", username: "me", password: "pw")
        let server = registry.webdavServers[0]
        let account = SourceRegistry.webdavPasswordAccount(server.id)
        // An empty password, as when adding: the server needs none (checked, then saved without one).
        await setup.edit(server, name: "NAS", username: "you", password: "")
        #expect(setup.error == nil)
        #expect(tree.requests.last?.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("you:".utf8).base64EncodedString())
        #expect(registry.webdavServers[0].username == "you")
        #expect(registry.webdavServers[0].hasPassword == false)
        #expect(tokens.read(account: account) == nil)
        #expect(registry.webdavNeedsSignIn.isEmpty)
        await setup.edit(registry.webdavServers[0], name: "NAS", username: "them", password: "new")
        #expect(setup.error == nil)
        #expect(registry.webdavServers[0].username == "them")
        #expect(tokens.read(account: account) == "new")
        // A server that refuses it: nothing changes.
        let refusing = DAVTree(davLibrary, failing: ["/": 401])
        let (other, check) = rig(refusing)
        await other.addWebDAV(WebDAVServer(id: "D9", name: "NAS", address: URL(string: "http://nas.local:8098")!, username: "me"), password: "pw")
        await check.edit(other.webdavServers[0], name: "NAS", username: "you", password: "")
        #expect(check.error == "Wrong username or password.")
        #expect(other.webdavServers[0].username == "me")
    }

    @Test func clearingTheUsernameForgetsThePassword() async {
        let tokens = InMemoryTokenStore()
        let (registry, setup) = rig(tokens: tokens)
        await setup.add(address: "nas.local:8097", name: "NAS", username: "me", password: "pw")
        let server = registry.webdavServers[0]
        let account = SourceRegistry.webdavPasswordAccount(server.id)
        #expect(tokens.read(account: account) == "pw")
        await setup.edit(server, name: "NAS", username: "  ", password: "")
        #expect(setup.error == nil)
        #expect(registry.webdavServers[0].username == nil)
        #expect(tokens.read(account: account) == nil)
        #expect(registry.webdavNeedsSignIn.isEmpty)
    }

    @Test func messagesForWhatTheServerSays() {
        #expect(WebDAVSetup.message(for: WebDAVError.movedToHTTPS, signedIn: true) == "The server moved to https:// — use that address.")
        #expect(WebDAVSetup.message(for: WebDAVError.digestOnly, signedIn: true) == "This server asks for Digest sign-in, which isn't supported.")
        #expect(WebDAVSetup.message(for: AppError.unauthorized(service: "webdav"), signedIn: true) == "Wrong username or password.")
    }

    @Test func sourceProblemsInPlainWords() {
        let wrong = "Wrong username or password"
        #expect(SourceProblemText.webdav(.unauthorized(service: "webdav"), unauthorized: wrong) == wrong)
        #expect(SourceProblemText.webdav(.decoding(service: "webdav", detail: "x"), unauthorized: wrong) == "This server's folder listing couldn't be read.")
        #expect(SourceProblemText.webdav(.transport(WebDAVError.digestOnly.localizedDescription), unauthorized: wrong)
            == "This server asks for Digest sign-in, which isn't supported.")
        #expect(SourceProblemText.webdav(.transport("webdav: offline"), unauthorized: wrong) == "Can't reach this server")
        #expect(SourceProblemText.webdav(.timeout(service: "webdav"), unauthorized: wrong) == "Can't reach this server")
        #expect(SourceProblemText.folder(.transport(FolderAccessError.reconnect)) == "Reconnect the server in Files, then refresh.")
        #expect(SourceProblemText.folder(.timeout(service: "folder")) == "Reconnect the server in Files, then refresh.")
        // The Mac connects servers in Finder.
        #expect(FolderAccessError.reconnectText(onMac: true) == "Reconnect the server in Finder, then refresh.")
        #expect(FolderAccessError.reconnectText(onMac: false) == FolderAccessError.reconnect)
    }

    @Test func signingInAgainNeedsThePassword() async {
        let tokens = InMemoryTokenStore()
        let (registry, setup) = rig(tokens: tokens)
        await setup.add(address: "nas.local:8097", name: "NAS", username: "me", password: "pw")
        tokens.write(nil, account: SourceRegistry.webdavPasswordAccount(registry.webdavServers[0].id))
        await registry.addWebDAV(registry.webdavServers[0], password: nil)
        #expect(registry.webdavNeedsSignIn.count == 1)
        let server = registry.webdavServers[0]
        await setup.edit(server, name: "NAS", username: "me", password: "")
        #expect(setup.error == "Enter the password to sign in again.")
        await setup.edit(server, name: "NAS", username: "me", password: "pw2")
        #expect(setup.error == nil)
        #expect(registry.webdavNeedsSignIn.isEmpty)
    }

    @Test func countsVideosPerSource() {
        func entry(_ id: Int64, _ source: EntrySource?) -> LibraryEntry {
            LibraryEntry(file: PutioFile(id: id, name: "a.mp4"), match: nil, folderName: nil, source: source)
        }
        let entries = [entry(-1, .webdav(WebDAVRef(sourceID: "D1", path: "/a.mp4", size: nil))),
                       entry(-2, .webdav(WebDAVRef(sourceID: "D1", path: "/b.mp4", size: nil))),
                       entry(-3, .folder(FolderRef(sourceID: "F1", relativePath: "a.mp4", size: nil)))]
        let counts = SourceCounts.videos(in: entries)
        #expect(counts[.webdav(id: "D1")] == 2)
        #expect(counts[.folder(id: "F1")] == 1)
        #expect(counts[.folder(id: "none")] == nil)
        #expect(SourceCounts.label(1) == "1 video")
        #expect(SourceCounts.label(2) == "2 videos")
    }
}
