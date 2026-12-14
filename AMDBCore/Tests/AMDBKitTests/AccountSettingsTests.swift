import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// settings.json in put.io's profiles folder: what's set once per put.io account. Only fake values here.
struct AccountSettingsFileTests {
    static func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    @Test func decodesAndEncodesWithSortedKeys() throws {
        let json = #"{"version":1,"openSubtitles":{"apiKey":"test-key","username":"tester","password":"pw"}}"#
        let settings = try AccountSettingsFile.decode(Data(json.utf8))
        #expect(settings.version == 1)
        #expect(settings.openSubtitles.apiKey == "test-key")
        #expect(settings.openSubtitles.username == "tester")
        #expect(settings.openSubtitles.password == "pw")
        #expect(Self.text(try AccountSettingsFile.encode(settings))
                == #"{"openSubtitles":{"apiKey":"test-key","password":"pw","username":"tester"},"version":1}"#)
        // The same settings are always the same bytes.
        #expect(try AccountSettingsFile.encode(AccountSettingsFile.decode(AccountSettingsFile.encode(settings)))
                == AccountSettingsFile.encode(settings))
    }

    @Test func anyPartMayBeMissing() throws {
        let bare = try AccountSettingsFile.decode(Data(#"{"version":1}"#.utf8))
        #expect(bare.openSubtitles == AccountSettings.OpenSubtitles())
        #expect(bare.openSubtitles.isEmpty)
        let userOnly = try AccountSettingsFile.decode(Data(#"{"version":1,"openSubtitles":{"username":"tester"}}"#.utf8))
        #expect(userOnly.openSubtitles.apiKey == nil)
        #expect(userOnly.openSubtitles.username == "tester")
        #expect(userOnly.openSubtitles.password == nil)
        // Empty or not text: missing.
        let odd = try AccountSettingsFile.decode(Data(#"{"openSubtitles":{"apiKey":"","username":7}}"#.utf8))
        #expect(odd.openSubtitles.apiKey == nil)
        #expect(odd.openSubtitles.username == nil)
        // Nothing to say: no openSubtitles part written.
        #expect(Self.text(try AccountSettingsFile.encode(AccountSettings())) == #"{"version":1}"#)
        #expect(throws: (any Error).self) { try AccountSettingsFile.decode(Data("nope".utf8)) }
        #expect(throws: (any Error).self) { try AccountSettingsFile.decode(Data("[1]".utf8)) }
    }

    @Test func unknownKeysAreKeptAsRead() throws {
        let json = #"{"version":2,"theme":{"dark":true},"openSubtitles":{"username":"tester","password":"pw","vip":true}}"#
        var settings = try AccountSettingsFile.decode(Data(json.utf8))
        settings.openSubtitles.password = "pw2"
        settings.openSubtitles.apiKey = "test-key"
        #expect(Self.text(try AccountSettingsFile.encode(settings))
                == #"{"openSubtitles":{"apiKey":"test-key","password":"pw2","username":"tester","vip":true},"theme":{"dark":true},"version":2}"#)
        // Signed out: the account goes, what this build doesn't know stays.
        settings.openSubtitles.username = nil
        settings.openSubtitles.password = nil
        settings.openSubtitles.apiKey = nil
        #expect(Self.text(try AccountSettingsFile.encode(settings))
                == #"{"openSubtitles":{"vip":true},"theme":{"dark":true},"version":2}"#)
    }

    @Test func copiesPutioMadeAreKnownByName() {
        #expect(AccountSettingsFile.isCopy("settings.json"))
        #expect(AccountSettingsFile.isCopy("Settings.JSON"))
        #expect(AccountSettingsFile.isCopy("settings (1).json"))
        #expect(!AccountSettingsFile.isCopy("settings-old.json"))
        #expect(!AccountSettingsFile.isCopy("d3e00000-0000-4000-8000-000000000001.json"))
    }
}

struct AccountSettingsStoreTests {
    @Test func noFileReadsAsNone() async throws {
        let putio = FakePutio()
        #expect(try await ProfileStore(putio: putio).accountSettings() == nil)
        // A folder without the file: none too.
        _ = try await putio.createFolder(name: ProfileStore.folderName, parentID: 0)
        #expect(try await ProfileStore(putio: putio).accountSettings() == nil)
    }

    @Test func writesReadsAndKeepsOneCopy() async throws {
        let putio = FakePutio()
        let store = ProfileStore(putio: putio)
        try await store.updateAccountSettings { $0.openSubtitles.username = "tester"; $0.openSubtitles.password = "pw" }
        try await store.updateAccountSettings { $0.openSubtitles.apiKey = "test-key" }
        let read = try #require(try await store.accountSettings())
        #expect(read.openSubtitles == AccountSettings.OpenSubtitles(apiKey: "test-key", username: "tester", password: "pw"))
        let folder = try await ProfileStoreTests.folderID(putio)
        #expect(putio.names(in: folder) == ["settings.json"])
        // Not a profile.
        #expect(try await store.list().isEmpty)
    }

    @Test func theNewestCopyWinsAndOlderOnesGo() async throws {
        let putio = FakePutio()
        let folder = try await putio.createFolder(name: ProfileStore.folderName, parentID: 0).id
        var old = AccountSettings()
        old.openSubtitles.username = "old"
        _ = try await putio.uploadFile(try AccountSettingsFile.encode(old), name: "settings.json", parentID: folder)
        var new = AccountSettings()
        new.openSubtitles.username = "tester"
        _ = try await putio.uploadFile(try AccountSettingsFile.encode(new), name: "settings (1).json", parentID: folder)
        // A newer copy that doesn't read doesn't win (nor is anything deleted for it).
        _ = try await putio.uploadFile(Data("nope".utf8), name: "settings (2).json", parentID: folder)
        let read = try await ProfileStore(putio: putio).accountSettings()
        #expect(read?.openSubtitles.username == "tester")
        #expect(putio.names(in: folder) == ["settings (1).json", "settings (2).json"])
    }

    @Test func aFileThatDoesNotReadIsNotTakenForNone() async throws {
        let putio = FakePutio()
        let folder = try await putio.createFolder(name: ProfileStore.folderName, parentID: 0).id
        _ = try await putio.uploadFile(Data("nope".utf8), name: "settings.json", parentID: folder)
        await #expect(throws: ProfileStore.UnreadableSettings.self) { try await ProfileStore(putio: putio).accountSettings() }
        // A write replaces it.
        try await ProfileStore(putio: putio).updateAccountSettings { $0.openSubtitles.username = "tester" }
        #expect(try await ProfileStore(putio: putio).accountSettings()?.openSubtitles.username == "tester")
    }

    @Test func putioNotAnsweringThrows() async throws {
        let putio = FakePutio()
        try await ProfileStore(putio: putio).updateAccountSettings { $0.openSubtitles.username = "tester" }
        putio.failsListing = true
        await #expect(throws: (any Error).self) { try await ProfileStore(putio: putio).accountSettings() }
    }
}

/// OpenSubtitles that knows one account (tester / pw) and records which key each client was made with.
final class FakeSubtitleAccounts: SubtitleService, @unchecked Sendable {
    private let lock = NSLock()
    private var loginsStore: [String] = []
    private var keysStore: [String] = []
    var offline = false
    var passwords = ["tester": "pw", "other": "pw2"]

    var logins: [String] { lock.withLock { loginsStore } }
    var keys: [String] { lock.withLock { keysStore } }

    func made(key: String) -> any SubtitleService { lock.withLock { keysStore.append(key) }; return self }

    func search(_ search: SubtitleSearch) async throws -> [SubtitleResult] { [] }
    func download(fileID: Int, login: OpenSubtitlesLogin?) async throws -> SubtitleDownload {
        SubtitleDownload(link: URL(string: "https://dl.test/\(fileID).srt")!, remaining: 1)
    }
    func text(at link: URL) async throws -> String { "" }
    func login(username: String, password: String) async throws -> OpenSubtitlesLogin {
        lock.withLock { loginsStore.append(username) }
        if lock.withLock({ offline }) { throw URLError(.notConnectedToInternet) }
        guard lock.withLock({ passwords[username] }) == password else { throw OpenSubtitlesError.badCredentials }
        return OpenSubtitlesLogin(token: "token-\(username)", allowedDownloads: 20)
    }
}

/// Entering OpenSubtitles in Settings writes settings.json; every device reads it at launch and after a profile
/// refresh and signs in by itself. The Keychain keeps a copy for when put.io can't be read.
@MainActor
struct AppAccountSettingsTests {
    static let now = ProfilesTests.now

    func makeApp(_ putio: FakePutio?, _ subtitles: FakeSubtitleAccounts, tokens: [TokenKey: String] = [.putio: "p", .tmdb: "t"],
                 bundledKey: String? = "bundled-key") -> AppModel {
        let factory = ServiceFactory(makePutio: { _ in putio ?? FakePutio() }, makeCatalog: { _ in FakeCatalog() },
                                     makeProvider: { _ in nil }, makeSubtitles: { subtitles.made(key: $0) },
                                     imdbLists: IMDbWatchlistTests.FakeList(), imdbHistory: WatchHistoryTests.FakeHistory())
        var tokens = tokens
        if putio == nil { tokens[.putio] = nil }
        return AppModel(tokens: InMemoryTokenStore(tokens), defaults: testDefaults(), store: LocalStore(fileURL: nil),
                        factory: factory, bundledOpenSubtitlesKey: bundledKey, profilesDirectory: nil)
    }

    func file(_ putio: FakePutio) async -> AccountSettings? { try? await ProfileStore(putio: putio).accountSettings() }

    func written(_ app: AppModel) async { await app.accountSettingsWrites?.value }
    func read(_ app: AppModel) async {
        await app.accountSettingsRead?.value
        await app.accountSettingsWrites?.value
    }

    /// The profiles start (launch), the settings read with it done.
    func launch(_ app: AppModel) async {
        await app.startProfiles(now: Self.now)
        await read(app)
    }

    @Test func signingInWritesTheFile() async throws {
        let putio = FakePutio()
        let subtitles = FakeSubtitleAccounts()
        let app = makeApp(putio, subtitles)
        await launch(app)
        #expect(await file(putio) == nil, "nothing to say yet: no file")
        _ = try await app.signInToOpenSubtitles(username: "tester", password: "pw")
        await written(app)
        let os = try #require(await file(putio)).openSubtitles
        #expect(os == AccountSettings.OpenSubtitles(apiKey: nil, username: "tester", password: "pw"))
        #expect(app.token(.opensubtitlesUsername) == "tester", "the Keychain keeps a copy")
    }

    @Test func aKeyEnteredHereGoesInTheFileToo() async throws {
        let putio = FakePutio()
        let app = makeApp(putio, FakeSubtitleAccounts(), bundledKey: nil)
        await launch(app)
        app.setToken("test-key", for: .opensubtitles)
        await written(app)
        #expect(await file(putio)?.openSubtitles.apiKey == "test-key")
        app.setToken(nil, for: .opensubtitles)
        await written(app)
        #expect(await file(putio)?.openSubtitles.apiKey == nil)
    }

    @Test func signingOutRemovesTheAccountOnly() async throws {
        let putio = FakePutio()
        let folder = try await putio.createFolder(name: ProfileStore.folderName, parentID: 0).id
        let json = #"{"version":1,"theme":"dark","openSubtitles":{"apiKey":"test-key","username":"tester","password":"pw"}}"#
        _ = try await putio.uploadFile(Data(json.utf8), name: "settings.json", parentID: folder)
        let subtitles = FakeSubtitleAccounts()
        let app = makeApp(putio, subtitles)
        await launch(app)
        #expect(app.openSubtitlesUser == "tester")
        app.signOutOfOpenSubtitles()
        await written(app)
        let data = try await putio.fileData(id: try #require(putio.everything(in: folder).first { $0.name == "settings.json" }).id,
                                            maxBytes: 10_000)
        #expect(AccountSettingsFileTests.text(data) == #"{"openSubtitles":{"apiKey":"test-key"},"theme":"dark","version":1}"#)
        #expect(app.openSubtitlesUser == nil)
        #expect(app.token(.opensubtitlesUsername) == nil)
        #expect(app.token(.opensubtitlesPassword) == nil)
        // The next read doesn't bring it back.
        await app.refreshProfiles(force: true, now: Self.now)
        await read(app)
        #expect(app.openSubtitlesUser == nil)
    }

    @Test func anotherDevicesFileIsPickedUp() async throws {
        let putio = FakePutio()
        let first = makeApp(putio, FakeSubtitleAccounts(), bundledKey: nil)
        await launch(first)
        first.setToken("test-key", for: .opensubtitles)
        _ = try await first.signInToOpenSubtitles(username: "tester", password: "pw")
        await written(first)

        // A second device: nothing entered there, and it signs in by itself at launch.
        let subtitles = FakeSubtitleAccounts()
        let second = makeApp(putio, subtitles, bundledKey: nil)
        #expect(!second.hasSubtitleSearch)
        await launch(second)
        #expect(second.hasSubtitleSearch)
        #expect(subtitles.keys.last == "test-key")
        #expect(second.openSubtitlesUser == "tester")
        #expect(second.openSubtitlesAccount?.token == "token-tester", "signed in, no relaunch")
        #expect(subtitles.logins == ["tester"])
        #expect(second.token(.opensubtitles) == "test-key", "a Keychain copy for offline use")
        #expect(second.token(.opensubtitlesUsername) == "tester")
        #expect(second.token(.opensubtitlesPassword) == "pw")

        // Changed on the first device: the second picks it up at a profile refresh.
        subtitles.passwords["other"] = "pw2"
        first.signOutOfOpenSubtitles()
        _ = try await first.signInToOpenSubtitles(username: "other", password: "pw2")
        await written(first)
        await second.refreshProfiles(force: true, now: Self.now)
        await read(second)
        #expect(second.openSubtitlesUser == "other")
        #expect(second.openSubtitlesAccount?.token == "token-other")

        // Signed out there: signed out here too.
        first.signOutOfOpenSubtitles()
        await written(first)
        await second.refreshProfiles(force: true, now: Self.now)
        await read(second)
        #expect(second.openSubtitlesUser == nil)
        #expect(second.token(.opensubtitlesUsername) == nil)
        #expect(second.token(.opensubtitles) == "test-key", "the key stays")
    }

    @Test func theFileWinsOverTheKeychain() async throws {
        let putio = FakePutio()
        try await ProfileStore(putio: putio).updateAccountSettings {
            $0.openSubtitles = AccountSettings.OpenSubtitles(apiKey: "test-key", username: "tester", password: "pw")
        }
        let subtitles = FakeSubtitleAccounts()
        let app = makeApp(putio, subtitles, tokens: [.putio: "p", .tmdb: "t", .opensubtitles: "old-key",
                                                     .opensubtitlesUsername: "other", .opensubtitlesPassword: "pw2"])
        #expect(app.openSubtitlesUser == "other")
        await launch(app)
        #expect(app.openSubtitlesUser == "tester")
        #expect(app.token(.opensubtitles) == "test-key")
        #expect(subtitles.keys.last == "test-key")
    }

    @Test func theBundledKeyIsUsedWhenTheFileHasNone() async throws {
        let putio = FakePutio()
        try await ProfileStore(putio: putio).updateAccountSettings {
            $0.openSubtitles.username = "tester"; $0.openSubtitles.password = "pw"
        }
        let subtitles = FakeSubtitleAccounts()
        let app = makeApp(putio, subtitles, tokens: [.putio: "p", .tmdb: "t", .opensubtitles: "old-key"])
        #expect(subtitles.keys.last == "old-key")
        await launch(app)
        #expect(app.token(.opensubtitles) == nil)
        #expect(subtitles.keys.last == "bundled-key")
        #expect(app.hasSubtitleSearch)
        #expect(app.openSubtitlesUser == "tester")
    }

    @Test func aWrongPasswordInTheFileIsSaidAndTheFileStays() async throws {
        let putio = FakePutio()
        try await ProfileStore(putio: putio).updateAccountSettings {
            $0.openSubtitles.username = "tester"; $0.openSubtitles.password = "wrong"
        }
        let subtitles = FakeSubtitleAccounts()
        let app = makeApp(putio, subtitles)
        await launch(app)
        #expect(app.openSubtitlesUser == nil)
        #expect(app.openSubtitlesFileRejected)
        #expect(app.token(.opensubtitlesUsername) == nil)
        #expect(await file(putio)?.openSubtitles.password == "wrong", "the file isn't deleted")
        // Not asked again with the same account at every refresh.
        await app.refreshProfiles(force: true, now: Self.now)
        await read(app)
        #expect(subtitles.logins == ["tester"])
        // Signing in here fixes it (and the file).
        _ = try await app.signInToOpenSubtitles(username: "tester", password: "pw")
        await written(app)
        #expect(!app.openSubtitlesFileRejected)
        #expect(await file(putio)?.openSubtitles.password == "pw")
    }

    @Test func putioNotAnsweringKeepsTheKeychainCopy() async throws {
        let putio = FakePutio()
        try await ProfileStore(putio: putio).updateAccountSettings {
            $0.openSubtitles = AccountSettings.OpenSubtitles(apiKey: "test-key", username: "tester", password: "pw")
        }
        putio.failingData = Set(putio.everything(in: 0).filter { $0.name == "settings.json" }.map(\.id))
        let app = makeApp(putio, FakeSubtitleAccounts(), tokens: [.putio: "p", .tmdb: "t",
                                                                   .opensubtitlesUsername: "other", .opensubtitlesPassword: "pw2"])
        await launch(app)
        #expect(app.openSubtitlesUser == "other")
        #expect(app.token(.opensubtitlesPassword) == "pw2")
    }

    @Test func aChangePutioDidNotGetIsSentAtTheNextRead() async throws {
        let putio = FakePutio()
        try await ProfileStore(putio: putio).updateAccountSettings {
            $0.openSubtitles.username = "tester"; $0.openSubtitles.password = "pw"
        }
        let app = makeApp(putio, FakeSubtitleAccounts())
        await launch(app)
        #expect(app.openSubtitlesUser == "tester")
        putio.failsListing = true
        app.signOutOfOpenSubtitles()
        await written(app)
        putio.failsListing = false
        // The old file doesn't sign this device in again: the sign-out goes to put.io first.
        await app.refreshProfiles(force: true, now: Self.now)
        await read(app)
        #expect(app.openSubtitlesUser == nil)
        #expect(await file(putio)?.openSubtitles.username == nil)
    }

    @Test func whatThisDeviceHadStartsTheFile() async throws {
        let putio = FakePutio()
        let app = makeApp(putio, FakeSubtitleAccounts(), tokens: [.putio: "p", .tmdb: "t",
                                                                   .opensubtitlesUsername: "tester", .opensubtitlesPassword: "pw"])
        await launch(app)
        #expect(await file(putio)?.openSubtitles == AccountSettings.OpenSubtitles(apiKey: nil, username: "tester", password: "pw"))
        #expect(app.openSubtitlesUser == "tester")
    }

    @Test func withoutPutioOnlyTheKeychain() async throws {
        let subtitles = FakeSubtitleAccounts()
        let app = makeApp(nil, subtitles)
        _ = try await app.signInToOpenSubtitles(username: "tester", password: "pw")
        await written(app)
        #expect(app.accountSettingsWrites == nil)
        #expect(app.openSubtitlesUser == "tester")
        #expect(app.token(.opensubtitlesPassword) == "pw")
    }

    @Test func offlineSavingPicksUpALoginFromTheFile() async throws {
        let putio = FakePutio()
        try await ProfileStore(putio: putio).updateAccountSettings {
            $0.openSubtitles.username = "tester"; $0.openSubtitles.password = "pw"
        }
        let subtitles = FakeSubtitleAccounts()
        let app = makeApp(putio, subtitles)
        #expect(await app.openSubtitlesSession() == nil)
        await launch(app)
        #expect(await app.openSubtitlesSession()?.token == "token-tester")
    }
}
