import AMDBCore
import Foundation
import Observation

/// A Jellyfin server the user connected: where it is and who signed in (the token lives in the keychain).
public struct JellyfinServer: Codable, Hashable, Sendable {
    public let serverID: String
    public var name: String
    public var address: URL
    public let userID: String
    public var userName: String

    public init(serverID: String, name: String, address: URL, userID: String, userName: String) {
        self.serverID = serverID; self.name = name; self.address = address
        self.userID = userID; self.userName = userName
    }
}

extension JellyfinServer: Identifiable { public var id: String { serverID } }

/// The Jellyfin servers the user connected, the Plex account, the WebDAV servers and the Files-app folders: their
/// tokens and passwords (keychain), the saved lists and bookmarks, and one source per server for the app's lifetime
/// (its play sessions live in the instance, so it's rebuilt only when the server's address or token changes).
@MainActor @Observable
public final class SourceRegistry {
    public private(set) var servers: [JellyfinServer]
    /// The signed-in Plex account (one per install); nil when signed out of Plex.
    public private(set) var plexAccount: PlexAccount?
    /// The Plex Media Servers the account reaches, hidden ones included.
    public private(set) var plexServers: [PlexServerRecord]
    /// Signed in to Plex but the account's token is gone from the keychain (a restore to another device, a keychain
    /// reset): Settings asks to sign in again, and the servers aren't read meanwhile.
    public private(set) var plexNeedsSignIn = false
    /// Listed Jellyfin servers whose token is gone from the keychain (a restore to another device): no source is built
    /// for them, and Settings offers to sign in again.
    public private(set) var jellyfinNeedsSignIn: Set<String> = []
    /// The WebDAV servers the user added, in the order they were added.
    public private(set) var webdavServers: [WebDAVServer]
    /// Listed WebDAV servers with a username whose password is gone from the keychain (a restore to another device):
    /// no source is built for them, and Settings offers to sign in again.
    public private(set) var webdavNeedsSignIn: Set<String> = []
    /// The Files-app folders the user added, in the order they were added (none on Apple TV).
    public private(set) var folders: [FolderRecord]
    /// Whether the app's Documents folder is listed as a source ("On This iPhone"): only once it has a video. Set by
    /// `checkDocuments` (and kept for the next launch, so the source is there from the start).
    public private(set) var documentsListed = false
    /// This install's id as Jellyfin sees the device; made once.
    public let deviceID: String
    /// Called after a server was added or removed: the app rebuilds its sources and updates the library.
    @ObservationIgnored public var onChange: (@MainActor () -> Void)?

    @ObservationIgnored private let tokens: any TokenStore
    @ObservationIgnored private let store: LocalStore
    @ObservationIgnored private let factory: ServiceFactory
    @ObservationIgnored private weak var library: LibraryIndex?
    @ObservationIgnored private let deviceName: String
    @ObservationIgnored private let appVersion: String
    @ObservationIgnored private var cache: [String: Cached] = [:]
    @ObservationIgnored private var plexCache: [String: PlexCached] = [:]
    @ObservationIgnored private var webdavCache: [String: WebDAVCached] = [:]
    @ObservationIgnored private var folderCache: [String: FolderCached] = [:]
    @ObservationIgnored private let folderAccess: (any FolderAccessing)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var refreshingPlexServers = false
    /// The clock the daily server refresh goes by (tests move it).
    @ObservationIgnored var now: @Sendable () -> Date = { Date() }
    /// The last removed server's sign-out (tests wait for it).
    @ObservationIgnored private(set) var logout: Task<Void, Never>?

    private struct Cached {
        let server: JellyfinServer
        let token: String
        let source: JellyfinSource
    }

    /// What a Plex source is built from (the address in use isn't: the source finds and keeps that itself).
    private struct PlexCached {
        let name: String
        let connections: [PlexEndpoint]
        let token: String
        let source: PlexSource
    }

    /// What a WebDAV source is built from.
    private struct WebDAVCached {
        let server: WebDAVServer
        let password: String?
        let source: WebDAVSource
    }

    /// What a folder source is built from; the bookmark lives in `bookmark` (a refreshed one replaces it there).
    private struct FolderCached {
        let name: String
        let bookmark: BookmarkBox
        let source: FolderSource
    }

    public static let deviceIDKey = "amdb.deviceID"

    public init(tokens: any TokenStore, store: LocalStore, defaults: UserDefaults = .standard, factory: ServiceFactory,
                library: LibraryIndex, deviceName: String, appVersion: String, folderAccess: (any FolderAccessing)? = nil) {
        self.tokens = tokens
        self.store = store
        self.factory = factory
        self.library = library
        self.deviceName = deviceName
        self.appVersion = appVersion
        self.defaults = defaults
        servers = store.initialJellyfinServers
        plexAccount = store.initialPlexAccount
        plexServers = store.initialPlexServers
        webdavServers = store.initialWebDAVServers
        #if os(tvOS)
        self.folderAccess = nil
        folders = []
        #else
        self.folderAccess = folderAccess
        folders = folderAccess == nil ? [] : store.initialFolders
        // What the last look found, until `checkDocuments` looks again (off the main actor).
        documentsListed = folderAccess?.documents != nil && defaults.bool(forKey: Self.documentsListedKey)
        #endif
        if let saved = defaults.string(forKey: Self.deviceIDKey), !saved.isEmpty {
            deviceID = saved
        } else {
            let made = UUID().uuidString
            defaults.set(made, forKey: Self.deviceIDKey)
            deviceID = made
        }
        plexNeedsSignIn = plexAccount != nil && tokens.read(account: Self.plexAccountTokenAccount) == nil
        updateJellyfinNeedsSignIn()
        updateWebDAVNeedsSignIn()
    }

    private func updateJellyfinNeedsSignIn() {
        let missing = Set(servers.map(\.serverID).filter { tokens.read(account: Self.tokenAccount($0)) == nil })
        if jellyfinNeedsSignIn != missing { jellyfinNeedsSignIn = missing }
    }

    static let tokensDeviceOnlyKey = "amdb.tokensDeviceOnlyMigrated"

    /// Once per install: rewrites the Jellyfin and Plex token items (and WebDAV passwords) saved before they were
    /// device-only (read the value, write it back, which saves it with the current accessibility). Call at launch.
    public func migrateTokensToDeviceOnly() {
        guard !defaults.bool(forKey: Self.tokensDeviceOnlyKey) else { return }
        for account in tokenMigrationAccounts {
            if let value = tokens.read(account: account) { tokens.write(value, account: account) }
        }
        defaults.set(true, forKey: Self.tokensDeviceOnlyKey)
    }

    /// Every account-keyed secret the registry keeps.
    var tokenMigrationAccounts: [String] {
        var accounts = servers.map { Self.tokenAccount($0.serverID) }
        if plexAccount != nil { accounts.append(Self.plexAccountTokenAccount) }
        accounts += plexServers.map { Self.plexTokenAccount($0.serverID) }
        accounts += webdavServers.map { Self.webdavPasswordAccount($0.id) }
        return accounts
    }

    static func tokenAccount(_ serverID: String) -> String { "jellyfin.\(serverID)" }

    /// A client for a server address (signed in with `token`, or not yet).
    func makeClient(address: URL, token: String?) -> JellyfinClient {
        factory.makeJellyfin(address, JellyfinAuth(deviceName: deviceName, deviceID: deviceID, appVersion: appVersion, token: token))
    }

    /// A client for a WebDAV address (signed in with the credentials, or not): the setup form lists with it before saving.
    public func makeWebDAVClient(address: URL, credentials: WebDAVCredentials?) -> WebDAVClient {
        factory.makeWebDAV(address, credentials)
    }

    /// Saves a server and its token (replacing one with the same id), then tells the app.
    public func add(server: JellyfinServer, token: String) async {
        tokens.write(token, account: Self.tokenAccount(server.serverID))
        if let index = servers.firstIndex(where: { $0.serverID == server.serverID }) {
            servers[index] = server
        } else {
            servers.append(server)
        }
        updateJellyfinNeedsSignIn()
        let saved = servers
        await store.update { $0.jellyfinServers = saved }
        onChange?()
    }

    /// Forgets a server: its token, its place in the saved list, and its entries in the library. The server is told
    /// too (its session for this device ends), in the background and best effort: an unreachable one changes nothing.
    public func remove(serverID: String) async {
        if let server = servers.first(where: { $0.serverID == serverID }),
           let token = tokens.read(account: Self.tokenAccount(serverID)) {
            let client = makeClient(address: server.address, token: token)
            logout = Task { try? await client.logout() }
        }
        tokens.write(nil, account: Self.tokenAccount(serverID))
        servers.removeAll { $0.serverID == serverID }
        cache[serverID] = nil
        updateJellyfinNeedsSignIn()
        let saved = servers
        await store.update { $0.jellyfinServers = saved }
        await library?.removeSource(.jellyfin(serverID: serverID))
        onChange?()
    }

    /// The source for one server (nil when its token is gone).
    func jellyfinSource(for server: JellyfinServer) -> JellyfinSource? {
        guard let token = tokens.read(account: Self.tokenAccount(server.serverID)) else { return nil }
        if let cached = cache[server.serverID], cached.server == server, cached.token == token { return cached.source }
        let source = JellyfinSource(server: server, client: makeClient(address: server.address, token: token))
        cache[server.serverID] = Cached(server: server, token: token, source: source)
        return source
    }

    /// put.io first, then the Jellyfin servers in the order they were added, then the Plex servers that aren't hidden
    /// (none while the Plex account needs signing in again), then the WebDAV servers in the order they were added
    /// (not one whose password is gone), then the Files-app folders in the order they were added, then the app's
    /// Documents folder when it has a video (none of the folders on Apple TV).
    public func sources(putio: (any PutioService)?) -> [any MediaSource] {
        var all: [any MediaSource] = []
        if let putio { all.append(PutioSource(putio: putio)) }
        all += servers.compactMap(jellyfinSource(for:))
        updateJellyfinNeedsSignIn()
        let needsSignIn = plexAccount != nil && tokens.read(account: Self.plexAccountTokenAccount) == nil
        if plexNeedsSignIn != needsSignIn { plexNeedsSignIn = needsSignIn }
        if !needsSignIn { all += plexServers.filter { !$0.isHidden }.compactMap(plexSource(for:)) }
        updateWebDAVNeedsSignIn()
        all += webdavServers.compactMap(webdavSource(for:))
        all += folders.map(folderSource(for:))
        if let documents = documentsSource() { all.append(documents) }
        return all
    }

    // MARK: Folders

    /// Whether folders can be added here (iPhone, iPad, Mac; not Apple TV).
    public var supportsFolders: Bool { folderAccess != nil }
    /// What the app's own Documents folder is called in the list ("On This iPhone"); nil without folder access.
    public var documentsName: String? { folderAccess?.documentsName }

    /// Saves a folder the user picked in the Files app (its bookmark; the name defaults to the folder's), then tells
    /// the app. Throws `FolderAddError` for a folder that's already in the library (the same folder, one inside an
    /// added one or holding one, the app's own Documents folder), and when no bookmark can be made for it.
    @discardableResult
    public func addFolder(url: URL, name: String? = nil) async throws -> FolderRecord {
        // One add at a time: the duplicate check reads the saved folders before it awaits, so two adds of the same
        // folder at once would both pass it. Each waits for the one before.
        let previous = folderAddQueue
        let work = Task { @MainActor in
            _ = await previous?.result
            return try await addFolderNow(url: url, name: name)
        }
        folderAddQueue = Task { _ = await work.result }
        return try await work.value
    }

    @ObservationIgnored private var folderAddQueue: Task<Void, Never>?
    /// The folder sources' limits (time limits shortened in tests); read when a source is built.
    @ObservationIgnored var folderLimits = FolderSource.Limits.standard
    /// The folders' runs on `FolderIO`'s queue, by folder id: a folder whose server stopped answering holds at most one
    /// (see `FolderIOSingle`), whether it's refreshed, played or looked at by an add.
    @ObservationIgnored let folderJobs = FolderIOJobs()

    private func addFolderNow(url: URL, name: String?) async throws -> FolderRecord {
        guard let folderAccess else { throw FolderAccessError.unresolvable }
        let added = folders
        let timeout = folderLimits.reachTimeout
        // Resolving the added folders' bookmarks may wait on the system (a server in Files): on `FolderIO`'s queue,
        // each within the time limit (one that doesn't answer is passed over).
        try await Self.checkNewFolder(url, added: added, access: folderAccess, timeout: timeout, jobs: folderJobs)
        let bookmark = try await FolderIO.run(reach: timeout) { _ in try folderAccess.bookmark(for: url) }
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let record = FolderRecord(name: trimmed.isEmpty ? url.lastPathComponent : trimmed, bookmark: bookmark)
        folders.append(record)
        await saveFolders()
        onChange?()
        return record
    }

    /// Throws when `url` is a folder already in the library, inside one, or holding one (`added`: the added folders),
    /// or is (or is in) the app's Documents folder. Folders are the same by their path (as given and with links
    /// resolved) or the file system's identifier for them. An added folder is compared by where its bookmark resolves
    /// without mounting anything (within `timeout`, passed over past it or while that folder is stuck, see `jobs`) and
    /// by the path stored in its bookmark, so a folder on a server that isn't mounted (the Mac) or doesn't answer
    /// still can't be added twice. The picked folder is looked at within `timeout` too (`FolderAccessError.unreadable`
    /// past it).
    nonisolated static func checkNewFolder(_ url: URL, added: [FolderRecord], access: any FolderAccessing,
                                           timeout: Duration = FolderSource.Limits.standard.reachTimeout,
                                           jobs: FolderIOJobs = FolderIOJobs()) async throws {
        let picked = try await FolderIO.run(reach: timeout) { _ in FolderIdentity(url, access: access) }
        if let documents = access.documents {
            let own = try await FolderIO.run(reach: timeout) { _ in FolderIdentity(documents, access: access) }
            if picked.isSame(as: own) || picked.isInside(own) { throw FolderAddError.alreadyAdded }
            if own.isInside(picked) { throw FolderAddError.holdsAdded }
        }
        var others = await withTaskGroup(of: FolderIdentity?.self) { group in
            for record in added {
                group.addTask {
                    try? await FolderIO.run(reach: timeout, single: FolderIOSingle(jobs: jobs, key: record.id)) { _ in
                        FolderIdentity(try access.resolve(record.bookmark, mounting: false).url, access: access)
                    }
                }
            }
            var found: [FolderIdentity] = []
            for await identity in group { if let identity { found.append(identity) } }
            return found
        }
        others += added.compactMap { access.storedPath(of: $0.bookmark).map(FolderIdentity.init(storedPath:)) }
        for other in others {
            if picked.isSame(as: other) || picked.isInside(other) { throw FolderAddError.alreadyAdded }
            if other.isInside(picked) { throw FolderAddError.holdsAdded }
        }
    }

    /// Forgets a folder: its bookmark and its entries in the library (the files in it are never touched).
    public func removeFolder(id: String) async {
        folders.removeAll { $0.id == id }
        folderCache[id] = nil
        await saveFolders()
        await library?.removeSource(.folder(id: id))
        onChange?()
    }

    private func saveFolders() async {
        let saved = folders
        await store.update { $0.folders = saved }
    }

    /// A stale bookmark the system replaced (the folder moved or was renamed): kept for the next launch.
    func saveRefreshedBookmark(_ bookmark: Data, id: String) async {
        guard let index = folders.firstIndex(where: { $0.id == id }), folders[index].bookmark != bookmark else { return }
        folders[index].bookmark = bookmark
        await saveFolders()
    }

    /// The source for one folder (one instance while its name stays; a refreshed bookmark is used in place). Its
    /// bookmark is resolved each time it's read or played: one that no longer resolves fails the read with
    /// `FolderAccessError.unresolvable` (shown in Sources), and a stale one is replaced and saved.
    func folderSource(for record: FolderRecord) -> FolderSource {
        if let cached = folderCache[record.id], cached.name == record.name {
            cached.bookmark.replace(record.bookmark)
            return cached.source
        }
        let box = BookmarkBox(record.bookmark)
        // Only built while `folderAccess` is set (`folders` is empty otherwise).
        let access = folderAccess ?? NoFolderAccess()
        let id = record.id
        let source = FolderSource(id: id, name: record.name, access: access, limits: folderLimits, jobs: folderJobs) { [weak self] refreshing in
            let location: FolderLocation
            do {
                // A refresh doesn't mount a server volume on the Mac (that can wait on the server, or ask for a sign-in).
                location = try access.resolve(box.value, mounting: !refreshing)
            } catch {
                throw FolderAccessError.unresolvable
            }
            if let refreshed = location.refreshed {
                box.replace(refreshed)
                Task { @MainActor [weak self] in await self?.saveRefreshedBookmark(refreshed, id: id) }
            }
            return location.url
        }
        folderCache[record.id] = FolderCached(name: record.name, bookmark: box, source: source)
        return source
    }

    /// The app's Documents folder as a source when the last look found a video in it (`checkDocuments`).
    func documentsSource() -> FolderSource? {
        #if os(tvOS)
        return nil
        #else
        guard let folderAccess, let url = folderAccess.documents else {
            if documentsListed { documentsListed = false }
            return nil
        }
        guard documentsListed else { return nil }
        if let cached = folderCache[FolderSource.documentsID], cached.name == folderAccess.documentsName { return cached.source }
        let source = FolderSource(id: FolderSource.documentsID, name: folderAccess.documentsName, access: folderAccess,
                                  limits: folderLimits, jobs: folderJobs) { _ in url }
        folderCache[FolderSource.documentsID] = FolderCached(name: folderAccess.documentsName, bookmark: BookmarkBox(Data()), source: source)
        return source
        #endif
    }

    static let documentsListedKey = "amdb.documentsListed"
    /// How many files and folders a look into the Documents folder goes through at most before it gives up.
    static let documentsLookLimit = 2_000

    /// Looks (off the main actor, through at most `documentsLookLimit` files and folders) whether the Documents folder
    /// gained its first video or lost its last (files copied in with Finder or the Files app) and, when it did, tells
    /// the app (which rebuilds the sources and updates the library). The app calls it whenever it becomes active.
    /// Returns whether it changed.
    @discardableResult
    public func checkDocuments() async -> Bool {
        #if os(tvOS)
        return false
        #else
        guard let url = folderAccess?.documents else { return false }
        let limit = Self.documentsLookLimit
        let listed = await Task.detached(priority: .utility) { FolderSource.containsVideo(in: url, lookingAtMost: limit) }.value
        guard listed != documentsListed else { return false }
        documentsListed = listed
        defaults.set(listed, forKey: Self.documentsListedKey)
        onChange?()
        return true
        #endif
    }

    // MARK: WebDAV

    static func webdavPasswordAccount(_ id: String) -> String { "webdav.\(id)" }

    private func updateWebDAVNeedsSignIn() {
        let missing = Set(webdavServers.filter { $0.username != nil && $0.hasPassword && tokens.read(account: Self.webdavPasswordAccount($0.id)) == nil }
            .map(\.id))
        if webdavNeedsSignIn != missing { webdavNeedsSignIn = missing }
    }

    /// Saves a server and its password, replacing one with the same id (an edit that sets a new password, or signs in
    /// again), then tells the app. An empty password with a username means the server needs none: nothing is stored
    /// (the keychain keeps no empty items) and `hasPassword` is cleared, so it doesn't need signing in. nil keeps
    /// `server.hasPassword` as it is (a username whose password isn't stored yet needs signing in).
    public func addWebDAV(_ saved: WebDAVServer, password: String?) async {
        var server = saved
        if server.username != nil, let password { server.hasPassword = !password.isEmpty }
        if let old = webdavServers.first(where: { $0.id == server.id }), old.address != server.address || old.username != server.username {
            WebDAVSessionCredential.removeShared(for: old.address)
        }
        tokens.write(server.username == nil || password?.isEmpty == true ? nil : password, account: Self.webdavPasswordAccount(server.id))
        if let index = webdavServers.firstIndex(where: { $0.id == server.id }) {
            webdavServers[index] = server
        } else {
            webdavServers.append(server)
        }
        await saveWebDAV()
        onChange?()
    }

    /// Changes a listed server's name, address or username. The same username keeps its password, or its empty one
    /// (`hasPassword` stays as saved, whatever `server` says). Another username drops the old one's password and needs
    /// signing in (`addWebDAV` with the password; an empty one if it needs none). No username: the password goes too.
    /// An unknown id changes nothing.
    public func editWebDAV(_ server: WebDAVServer) async {
        guard let old = webdavServers.first(where: { $0.id == server.id }) else { return }
        var edited = server
        guard let username = server.username else {
            edited.hasPassword = true
            await addWebDAV(edited, password: nil)
            return
        }
        if username == old.username {
            edited.hasPassword = old.hasPassword
            await addWebDAV(edited, password: old.hasPassword ? tokens.read(account: Self.webdavPasswordAccount(server.id)) : "")
        } else {
            tokens.write(nil, account: Self.webdavPasswordAccount(server.id))
            edited.hasPassword = true
            await addWebDAV(edited, password: nil)
        }
    }

    /// Forgets a server: its password, its place in the saved list, its session credential and its entries in the
    /// library (the files on it are never touched).
    public func removeWebDAV(id: String) async {
        if let server = webdavServers.first(where: { $0.id == id }) { WebDAVSessionCredential.removeShared(for: server.address) }
        tokens.write(nil, account: Self.webdavPasswordAccount(id))
        webdavServers.removeAll { $0.id == id }
        webdavCache[id] = nil
        await saveWebDAV()
        await library?.removeSource(.webdav(id: id))
        onChange?()
    }

    private func saveWebDAV() async {
        updateWebDAVNeedsSignIn()
        let saved = webdavServers
        await store.update { $0.webdavServers = saved }
    }

    /// The source for one WebDAV server (nil when it has a username and its password is gone).
    func webdavSource(for server: WebDAVServer) -> WebDAVSource? {
        var credentials: WebDAVCredentials?
        var password: String?
        if let username = server.username {
            guard let saved = tokens.read(account: Self.webdavPasswordAccount(server.id)) ?? (server.hasPassword ? nil : "") else { return nil }
            password = saved
            credentials = WebDAVCredentials(username: username, password: saved)
        }
        if let cached = webdavCache[server.id], cached.server == server, cached.password == password { return cached.source }
        let source = WebDAVSource(server: server, client: factory.makeWebDAV(server.address, credentials))
        webdavCache[server.id] = WebDAVCached(server: server, password: password, source: source)
        return source
    }

    // MARK: Plex

    static let plexAccountTokenAccount = "plex.account"
    static func plexTokenAccount(_ serverID: String) -> String { "plex.\(serverID)" }

    /// What Plex is told this device is (a transcode asks as iOS on every device, see `PlexServerClient.hlsURL`).
    static var plexPlatform: String {
        #if os(tvOS)
        "tvOS"
        #elseif os(macOS) || targetEnvironment(macCatalyst)
        "macOS"
        #else
        "iOS"
        #endif
    }

    func plexAuth(token: String?) -> PlexAuth {
        PlexAuth(deviceName: deviceName, deviceID: deviceID, appVersion: appVersion, platform: Self.plexPlatform, token: token)
    }

    /// plex.tv, signed in with the account's token or not yet.
    func makePlexClient(token: String?) -> PlexClient { factory.makePlex(plexAuth(token: token)) }

    /// Saves the account, its token and the servers it reaches, then tells the app. Signing in again replaces the list:
    /// a server already known keeps its hidden flag and the address that answered (when plex.tv still lists it); one the
    /// account no longer reaches goes, with its token and library entries.
    public func addPlexAccount(_ account: PlexAccount, token: String, servers reached: [PlexServer]) async {
        tokens.write(token, account: Self.plexAccountTokenAccount)
        plexAccount = account
        plexNeedsSignIn = false
        defaults.set(now(), forKey: Self.plexServersCheckedKey)
        _ = await applyPlexServers(reached)
        onChange?()
    }

    /// Replaces the server list with what plex.tv lists now: a server already known keeps its hidden flag and the
    /// address that answered (when still listed); one no longer listed goes, with its token and library entries.
    /// Returns whether anything (a server, an address, a token) changed.
    private func applyPlexServers(_ reached: [PlexServer]) async -> Bool {
        var records: [PlexServerRecord] = []
        var tokensChanged = false
        for server in reached where !records.contains(where: { $0.serverID == server.clientIdentifier }) {
            var record = PlexServerRecord(server)
            if let old = plexServers.first(where: { $0.serverID == record.serverID }) {
                record.isHidden = old.isHidden
                if let connection = old.connection, record.connections.contains(where: { $0.uri == connection }) {
                    record.connection = connection
                }
            }
            let account = Self.plexTokenAccount(record.serverID)
            if tokens.read(account: account) != server.accessToken {
                tokens.write(server.accessToken, account: account)
                tokensChanged = true
            }
            records.append(record)
        }
        let gone = plexServers.map(\.serverID).filter { id in !records.contains { $0.serverID == id } }
        for id in gone {
            tokens.write(nil, account: Self.plexTokenAccount(id))
            plexCache[id] = nil
        }
        let changed = tokensChanged || records != plexServers
        plexServers = records
        await savePlex()
        for id in gone { await library?.removeSource(.plex(serverID: id)) }
        return changed
    }

    static let plexServersCheckedKey = "amdb.plexServersCheckedAt"
    /// How often a library read asks plex.tv for the account's servers again.
    static let plexServersRefreshInterval: TimeInterval = 24 * 60 * 60

    /// Asks plex.tv for the account's servers again when the last look is a day old (the library read starts it and
    /// doesn't wait), so a new or moved server and a rotated server token are picked up without signing in again.
    /// Hidden flags and remembered addresses stay for servers still listed. On failure nothing changes and the next
    /// read tries again.
    func refreshPlexServersIfDue() async {
        guard !refreshingPlexServers, plexAccount != nil, !plexNeedsSignIn,
              let token = tokens.read(account: Self.plexAccountTokenAccount) else { return }
        if let last = defaults.object(forKey: Self.plexServersCheckedKey) as? Date,
           now().timeIntervalSince(last) < Self.plexServersRefreshInterval { return }
        refreshingPlexServers = true
        defer { refreshingPlexServers = false }
        guard let reached = try? await makePlexClient(token: token).servers(),
              // Signed out (or in as someone else) meanwhile: this list isn't theirs.
              plexAccount != nil, tokens.read(account: Self.plexAccountTokenAccount) == token else { return }
        defaults.set(now(), forKey: Self.plexServersCheckedKey)
        // An empty list while servers are known is more likely a plex.tv hiccup than every server gone: keep them.
        // Only an explicit sign-in replaces the list with nothing.
        if reached.isEmpty, !plexServers.isEmpty { return }
        if await applyPlexServers(reached) { onChange?() }
    }

    /// A Plex library read started (see `refreshPlexServersIfDue`).
    private func plexLibraryRead() {
        Task { await refreshPlexServersIfDue() }
    }

    /// Signs out of Plex: the account, every one of its servers, their tokens and their library entries go.
    /// The tokens are deleted on this device only; they are not revoked on plex.tv (the user can do that from
    /// their Plex account's authorized devices).
    public func removePlexAccount() async {
        let ids = plexServers.map(\.serverID)
        tokens.write(nil, account: Self.plexAccountTokenAccount)
        for id in ids { tokens.write(nil, account: Self.plexTokenAccount(id)) }
        plexCache = [:]
        plexAccount = nil
        plexNeedsSignIn = false
        plexServers = []
        defaults.removeObject(forKey: Self.plexServersCheckedKey)
        await savePlex()
        for id in ids { await library?.removeSource(.plex(serverID: id)) }
        onChange?()
    }

    /// Hides a server (kept in the list, not read or shown) or shows it again.
    public func setHidden(_ hidden: Bool, serverID: String) async {
        guard let index = plexServers.firstIndex(where: { $0.serverID == serverID }), plexServers[index].isHidden != hidden else { return }
        plexServers[index].isHidden = hidden
        await savePlex()
        if hidden { await library?.removeSource(.plex(serverID: serverID)) }
        onChange?()
    }

    /// The address a server answered at, kept for the next launch (the source already uses it).
    func rememberConnection(_ url: URL, serverID: String) async {
        guard let index = plexServers.firstIndex(where: { $0.serverID == serverID }), plexServers[index].connection != url else { return }
        plexServers[index].connection = url
        await savePlex()
    }

    private func savePlex() async {
        let (account, saved) = (plexAccount, plexServers)
        await store.update { $0.plexAccount = account; $0.plexServers = saved }
    }

    /// The source for one Plex server (nil when its token is gone).
    func plexSource(for server: PlexServerRecord) -> PlexSource? {
        guard let token = tokens.read(account: Self.plexTokenAccount(server.serverID)) else { return nil }
        if let cached = plexCache[server.serverID], cached.name == server.name, cached.connections == server.connections,
           cached.token == token {
            return cached.source
        }
        let factory = factory, auth = plexAuth(token: nil), serverID = server.serverID
        let source = PlexSource(server: server, makeClient: { factory.makePlexServer($0, token, auth) },
                                onConnection: { [weak self] url in await self?.rememberConnection(url, serverID: serverID) },
                                onLibraryRead: { [weak self] in await self?.plexLibraryRead() })
        plexCache[server.serverID] = PlexCached(name: server.name, connections: server.connections, token: token, source: source)
        return source
    }
}

/// Why a picked folder isn't added.
public enum FolderAddError: Error, LocalizedError, Equatable {
    /// It's in the library already: the same folder, one inside an added folder, or the app's own Documents folder
    /// (listed by itself as On This iPhone).
    case alreadyAdded
    /// A folder inside it is in the library already.
    case holdsAdded

    public var errorDescription: String? {
        switch self {
        case .alreadyAdded: "This folder is already in your library."
        case .holdsAdded: "A folder inside this one is already in your library. Remove it first, then add this one."
        }
    }
}

/// How a folder is told apart from another: its paths (as given and with links resolved, each ending in "/") and the
/// file system's identifier for it. Made on `FolderIO`'s queue (it reads from the file system); immutable after.
private struct FolderIdentity: @unchecked Sendable {
    let paths: [String]
    let identifier: NSObject?

    init(_ url: URL, access: any FolderAccessing) {
        let started = access.startAccess(url)
        defer { if started { access.stopAccess(url) } }
        var paths: [String] = []
        for candidate in [url.standardizedFileURL, url.resolvingSymlinksInPath().standardizedFileURL] {
            var path = candidate.path(percentEncoded: false)
            if !path.hasSuffix("/") { path += "/" }
            if !paths.contains(path) { paths.append(path) }
        }
        self.paths = paths
        identifier = (try? url.resourceValues(forKeys: [.fileResourceIdentifierKey]))?.fileResourceIdentifier as? NSObject
    }

    /// A path as stored in a bookmark (nothing is looked at on disk).
    init(storedPath path: String) {
        let standardized = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL.path(percentEncoded: false)
        paths = [standardized.hasSuffix("/") ? standardized : standardized + "/"]
        identifier = nil
    }

    func isSame(as other: FolderIdentity) -> Bool {
        if let identifier, let theirs = other.identifier, identifier.isEqual(theirs) { return true }
        return paths.contains { other.paths.contains($0) }
    }

    /// Below `other` (not the same folder).
    func isInside(_ other: FolderIdentity) -> Bool {
        paths.contains { path in other.paths.contains { path.count > $0.count && path.hasPrefix($0) } }
    }
}

/// A folder's current bookmark, shared by its source's resolve step and the registry.
private final class BookmarkBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data: Data

    init(_ data: Data) { self.data = data }

    var value: Data { lock.withLock { data } }
    func replace(_ new: Data) { lock.withLock { data = new } }
}

/// Never used: a folder source is only built where folders are supported.
private struct NoFolderAccess: FolderAccessing {
    func bookmark(for url: URL) throws -> Data { throw FolderAccessError.unresolvable }
    func resolve(_ bookmark: Data) throws -> FolderLocation { throw FolderAccessError.unresolvable }
    func startAccess(_ url: URL) -> Bool { false }
    func stopAccess(_ url: URL) {}
    var documents: URL? { nil }
    var documentsName: String { "" }
}
