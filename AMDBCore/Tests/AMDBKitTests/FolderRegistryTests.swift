import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@MainActor private struct Rig {
    let tokens: any TokenStore
    let store: LocalStore
    let registry: SourceRegistry
    let library: LibraryIndex

    init(tokens: any TokenStore = InMemoryTokenStore(), store: LocalStore = LocalStore(fileURL: nil),
         access: FakeFolderAccess? = FakeFolderAccess()) {
        self.tokens = tokens
        self.store = store
        library = LibraryIndex(store: store)
        let tree = DAVTree(davLibrary)
        let factory = ServiceFactory(makePutio: { _ in FakePutio() }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil },
                                     makeWebDAV: { WebDAVClient(baseURL: $0, credentials: $1, transport: tree) })
        registry = SourceRegistry(tokens: tokens, store: store, defaults: testDefaults(), factory: factory, library: library,
                                  deviceName: "iPhone", appVersion: "1.0", folderAccess: access)
    }
}

private func temporaryStateURL() -> URL {
    FileManager.default.temporaryDirectory.appending(path: "state-\(UUID().uuidString).json")
}

@MainActor @Suite struct FolderRegistryTests {
    @Test func localStateRoundTripsFoldersAndDropsOnlyABadRecord() throws {
        let record = FolderRecord(id: "F1", name: "Movies", bookmark: Data([1, 2, 3]))
        var state = LocalState()
        state.folders = [record]
        let decoded = try JSONDecoder().decode(LocalState.self, from: JSONEncoder().encode(state))
        #expect(decoded.folders == [record])
        let old = try JSONDecoder().decode(LocalState.self, from: Data(#"{"recentSearches":["dune"]}"#.utf8))
        #expect(old.folders.isEmpty)
        let json = #"{"recentSearches":["x"],"folders":[{"id":"F1","name":"Movies","bookmark":"AQID"},{"name":"broken"}]}"#
        let lenient = try JSONDecoder().decode(LocalState.self, from: Data(json.utf8))
        #expect(lenient.folders == [record])
        #expect(lenient.recentSearches == ["x"])
        let wrongType = try JSONDecoder().decode(LocalState.self, from: Data(#"{"recentSearches":["y"],"folders":7}"#.utf8))
        #expect(wrongType.folders.isEmpty)
        #expect(wrongType.recentSearches == ["y"])
    }

    @Test func twoAddsOfTheSameFolderAtOnceAddItOnce() async throws {
        let tree = try TempTree()
        let rig = Rig()
        let registry = rig.registry
        let root = tree.root
        let first = Task { @MainActor in try await registry.addFolder(url: root) }
        let second = Task { @MainActor in try await registry.addFolder(url: root) }
        let results = [await first.result, await second.result]
        #expect(results.filter { if case .success = $0 { true } else { false } }.count == 1)
        #expect(results.contains { if case .failure(FolderAddError.alreadyAdded) = $0 { true } else { false } })
        #expect(rig.registry.folders.count == 1)
    }

    @Test func addingAFolderBuildsItsSourceAndSurvivesARestart() async throws {
        let tree = try TempTree()
        try tree.file("Sintel (2010)/Sintel (2010).mkv")
        let url = temporaryStateURL()
        defer { try? FileManager.default.removeItem(at: url) }
        let access = FakeFolderAccess()
        let rig = Rig(store: LocalStore(fileURL: url), access: access)
        #expect(rig.registry.supportsFolders)
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        let record = try await rig.registry.addFolder(url: tree.root)
        #expect(record.name == tree.root.lastPathComponent)
        #expect(record.bookmark == FakeFolderAccess.bookmark(tree.root))
        #expect(rig.registry.folders == [record])
        #expect(await rig.store.snapshot.folders == [record])
        #expect(changes == 1)
        let other = try TempTree()
        let named = try await rig.registry.addFolder(url: other.root, name: "  Films  ")
        #expect(named.name == "Films")
        let sources = rig.registry.sources(putio: nil)
        #expect(sources.map(\.key) == [.folder(id: record.id), .folder(id: named.id)])
        let source = try #require(sources.first as? FolderSource)
        #expect(source.displayName == record.name)
        #expect(try await source.library().map(\.entry.file.name) == ["Sintel (2010).mkv"])
        // One instance per folder while its name stays.
        #expect(rig.registry.folderSource(for: record).id == record.id)
        #expect(LocalStore(fileURL: url).initialFolders == [record, named])
        #expect(Rig(store: LocalStore(fileURL: url), access: access).registry.folders == [record, named])
    }

    @Test func anUnresolvableBookmarkIsTheSourcesError() async throws {
        let record = FolderRecord(id: "F1", name: "NAS", bookmark: FakeFolderAccess.gone)
        let url = temporaryStateURL()
        defer { try? FileManager.default.removeItem(at: url) }
        await LocalStore(fileURL: url).update { $0.folders = [record] }
        let restarted = Rig(store: LocalStore(fileURL: url))
        let source = restarted.registry.folderSource(for: record)
        await #expect(throws: FolderAccessError.unresolvable) { try await source.library() }
        await #expect(throws: FolderAccessError.unresolvable) { try await source.playback(for: folderEntry(), prefer: .original) }
        #expect(await source.beginAccess() == nil)
        // Sources shows it with what to do.
        restarted.library.configure(sources: restarted.registry.sources(putio: nil), putio: nil, catalog: FakeCatalog())
        await restarted.library.refresh()
        #expect(restarted.library.sourceErrors[.folder(id: "F1")] == .transport("Reconnect the server in Files, then refresh."))
    }

    @Test func aFolderOnAServerThatHangsDoesntHoldUpRefreshAddOrPlay() async throws {
        let tree = try TempTree()
        try tree.file("Film.mkv")
        let access = FakeFolderAccess()
        let rig = Rig(access: access)
        rig.registry.folderLimits = FolderSource.Limits(reachTimeout: .milliseconds(200))
        let hanging = try await rig.registry.addFolder(url: tree.root, name: "NAS")
        access.blocking = [hanging.bookmark]
        defer { access.release() }
        let clock = ContinuousClock()
        let start = clock.now
        // Refresh finishes, with the folder's error to show.
        rig.library.configure(sources: rig.registry.sources(putio: nil), putio: nil, catalog: FakeCatalog())
        await rig.library.refresh()
        #expect(rig.library.sourceErrors[.folder(id: hanging.id)] == .transport(FolderAccessError.reconnect))
        // Play gives up too.
        let source = try #require(rig.registry.sources(putio: nil).first as? FolderSource)
        await #expect(throws: FolderAccessError.unreadable) {
            try await source.playback(for: folderEntry("Film.mkv", id: hanging.id), prefer: .original)
        }
        #expect(await source.beginAccess() == nil)
        // Adding another folder passes over the one that doesn't answer.
        let other = try TempTree()
        let added = try await rig.registry.addFolder(url: other.root)
        #expect(rig.registry.folders.map(\.id) == [hanging.id, added.id])
        #expect(clock.now - start < .seconds(10))
        // Refreshing again doesn't start another blocked resolve: only the first one is still waiting on the server.
        await rig.library.refresh()
        await rig.library.refresh()
        #expect(rig.library.sourceErrors[.folder(id: hanging.id)] == .transport(FolderAccessError.reconnect))
        #expect(access.resolves(hanging.bookmark) == 1)
        #expect(rig.registry.folderJobs.count(hanging.id) == 1)
    }

    @Test func aStaleBookmarkIsRefreshedAndSaved() async throws {
        let tree = try TempTree()
        try tree.file("Film.mkv")
        let access = FakeFolderAccess()
        let bookmark = FakeFolderAccess.bookmark(tree.root)
        access.stale = [bookmark]
        let rig = Rig(access: access)
        let record = try await rig.registry.addFolder(url: tree.root)
        let source = try #require(rig.registry.sources(putio: nil).first as? FolderSource)
        #expect(try await source.library().count == 1)
        for _ in 0..<50 where rig.registry.folders.first?.bookmark != FakeFolderAccess.fresh { await Task.yield() }
        #expect(rig.registry.folders.first?.bookmark == FakeFolderAccess.fresh)
        // Saved to the store right after (its own await).
        for _ in 0..<100 where await rig.store.snapshot.folders.first?.bookmark != FakeFolderAccess.fresh {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await rig.store.snapshot.folders.first?.bookmark == FakeFolderAccess.fresh)
        #expect(rig.registry.folders.first?.id == record.id)
        // The same source keeps working (it resolves the new bookmark, which in this fake is no folder).
        #expect(rig.registry.sources(putio: nil).first as? FolderSource != nil)
    }

    @Test func removeForgetsTheFolderAndItsEntries() async throws {
        let tree = try TempTree()
        try tree.file("A/Film.mkv")
        try tree.file("B/Other.mp4")
        let rig = Rig()
        let record = try await rig.registry.addFolder(url: tree.root)
        rig.library.configure(sources: rig.registry.sources(putio: nil), putio: nil, catalog: FakeCatalog())
        await rig.library.refresh()
        #expect(rig.library.entries.count == 2)
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        await rig.registry.removeFolder(id: record.id)
        #expect(rig.registry.folders.isEmpty)
        #expect(await rig.store.snapshot.folders.isEmpty)
        #expect(rig.library.entries.isEmpty)
        #expect(changes == 1)
        #expect(rig.registry.sources(putio: nil).isEmpty)
        // The files are never touched.
        #expect(FileManager.default.fileExists(atPath: tree.root.appending(path: "A/Film.mkv").path(percentEncoded: false)))
    }

    @Test func documentsIsASourceOnlyWithAVideo() async throws {
        let documents = try TempTree()
        let rig = Rig(access: FakeFolderAccess(documents: documents.root))
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        #expect(rig.registry.sources(putio: nil).isEmpty)
        #expect(!rig.registry.documentsListed)
        try documents.file("Inbox/readme.txt")
        #expect(await rig.registry.checkDocuments() == false)
        #expect(changes == 0)
        try documents.file("Big Buck Bunny.mp4")
        // Building the sources doesn't look into the folder (that's checkDocuments', off the main actor).
        #expect(rig.registry.sources(putio: nil).isEmpty)
        #expect(await rig.registry.checkDocuments())
        #expect(changes == 1)
        let sources = rig.registry.sources(putio: nil)
        #expect(sources.map(\.key) == [.folder(id: "documents")])
        #expect(rig.registry.documentsListed)
        let source = try #require(sources.first as? FolderSource)
        #expect(source.displayName == "On This iPhone")
        let items = try await source.library()
        #expect(items.map(\.entry.id) == [SourceID.stable("dir:documents:Big Buck Bunny.mp4")])
        await rig.registry.checkDocuments()
        #expect(changes == 1)
        // Kept for the next launch: the source is there from the start.
        let defaults = testDefaults()
        let first = SourceRegistry(tokens: InMemoryTokenStore(), store: LocalStore(fileURL: nil), defaults: defaults,
                                   factory: ServiceFactory(makePutio: { _ in FakePutio() }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil }),
                                   library: LibraryIndex(store: LocalStore(fileURL: nil)), deviceName: "iPhone", appVersion: "1.0",
                                   folderAccess: FakeFolderAccess(documents: documents.root))
        #expect(!first.documentsListed)
        await first.checkDocuments()
        let relaunched = SourceRegistry(tokens: InMemoryTokenStore(), store: LocalStore(fileURL: nil), defaults: defaults,
                                        factory: ServiceFactory(makePutio: { _ in FakePutio() }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil }),
                                        library: LibraryIndex(store: LocalStore(fileURL: nil)), deviceName: "iPhone", appVersion: "1.0",
                                        folderAccess: FakeFolderAccess(documents: documents.root))
        #expect(relaunched.documentsListed)
        #expect(relaunched.sources(putio: nil).map(\.key) == [.folder(id: "documents")])
        // The last video gone: it goes too.
        try FileManager.default.removeItem(at: documents.root.appending(path: "Big Buck Bunny.mp4"))
        #expect(rig.registry.sources(putio: nil).count == 1)
        await rig.registry.checkDocuments()
        #expect(changes == 2)
        #expect(rig.registry.sources(putio: nil).isEmpty)
        #expect(!rig.registry.documentsListed)
    }

    @Test func sourcesComeInOrderPutioJellyfinWebDAVFoldersDocuments() async throws {
        let documents = try TempTree()
        try documents.file("Film.mkv")
        let tree = try TempTree(), other = try TempTree()
        let rig = Rig(access: FakeFolderAccess(documents: documents.root))
        await rig.registry.checkDocuments()
        let first = try await rig.registry.addFolder(url: tree.root, name: "First")
        await rig.registry.addWebDAV(WebDAVServer(id: "D1", name: "NAS", address: URL(string: "http://nas.local:8097")!), password: nil)
        let second = try await rig.registry.addFolder(url: other.root, name: "Second")
        await rig.registry.add(server: JellyfinServer(serverID: "SID", name: "Home", address: URL(string: "http://jf.local:8096")!,
                                                      userID: "UID", userName: "me"), token: "TOKEN")
        #expect(rig.registry.sources(putio: FakePutio()).map(\.key)
            == [.putio, .jellyfin(serverID: "SID"), .webdav(id: "D1"), .folder(id: first.id), .folder(id: second.id),
                .folder(id: "documents")])
    }

    @Test func withoutFolderAccessThereAreNoFolders() async throws {
        let url = temporaryStateURL()
        defer { try? FileManager.default.removeItem(at: url) }
        await LocalStore(fileURL: url).update { $0.folders = [FolderRecord(id: "F1", name: "Movies", bookmark: Data())] }
        let rig = Rig(store: LocalStore(fileURL: url), access: nil)
        #expect(!rig.registry.supportsFolders)
        #expect(rig.registry.folders.isEmpty)
        #expect(rig.registry.sources(putio: nil).isEmpty)
        await #expect(throws: FolderAccessError.self) { try await rig.registry.addFolder(url: URL(filePath: "/tmp")) }
        #expect(await rig.registry.checkDocuments() == false)
    }

    @Test func aFolderAlreadyInTheLibraryIsntAddedAgain() async throws {
        let movies = try TempTree()
        try movies.folder("Films/Sci-Fi")
        try movies.folder("Films 2")
        let documents = try TempTree()
        try documents.folder("Inbox")
        let rig = Rig(access: FakeFolderAccess(documents: documents.root))
        var changes = 0
        rig.registry.onChange = { changes += 1 }
        let films = try await rig.registry.addFolder(url: movies.root.appending(path: "Films", directoryHint: .isDirectory))
        // The same folder, spelled differently (no trailing slash, "..", a link to it).
        await #expect(throws: FolderAddError.alreadyAdded) {
            try await rig.registry.addFolder(url: movies.root.appending(path: "Films", directoryHint: .notDirectory))
        }
        await #expect(throws: FolderAddError.alreadyAdded) {
            try await rig.registry.addFolder(url: movies.root.appending(path: "Films/Sci-Fi/..", directoryHint: .isDirectory))
        }
        let link = movies.root.appending(path: "Link", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: movies.root.appending(path: "Films"))
        await #expect(throws: FolderAddError.alreadyAdded) { try await rig.registry.addFolder(url: link) }
        // Inside it, or holding it.
        await #expect(throws: FolderAddError.alreadyAdded) {
            try await rig.registry.addFolder(url: movies.root.appending(path: "Films/Sci-Fi", directoryHint: .isDirectory))
        }
        await #expect(throws: FolderAddError.holdsAdded) { try await rig.registry.addFolder(url: movies.root) }
        // The app's own Documents folder (and what's in it) is On This iPhone already.
        await #expect(throws: FolderAddError.alreadyAdded) { try await rig.registry.addFolder(url: documents.root) }
        await #expect(throws: FolderAddError.alreadyAdded) {
            try await rig.registry.addFolder(url: documents.root.appending(path: "Inbox", directoryHint: .isDirectory))
        }
        #expect(rig.registry.folders == [films])
        #expect(changes == 1)
        #expect(FolderAddError.alreadyAdded.errorDescription == "This folder is already in your library.")
        // A folder whose name only starts the same is another folder; one whose bookmark is gone is passed over.
        let second = try await rig.registry.addFolder(url: movies.root.appending(path: "Films 2", directoryHint: .isDirectory))
        #expect(rig.registry.folders.map(\.id) == [films.id, second.id])
    }

    /// On the Mac a saved folder on a server that isn't mounted doesn't resolve without mounting it, and one on a
    /// server that doesn't answer doesn't resolve in time: the path stored in its bookmark still keeps the same folder
    /// (or one inside it, or one holding it) from being added again.
    @Test func aSavedFolderThatDoesntResolveIsComparedByItsStoredPath() async throws {
        let share = try TempTree()
        try share.folder("Films/Sci-Fi")
        try share.folder("TV")
        let access = FakeFolderAccess()
        let rig = Rig(access: access)
        rig.registry.folderLimits = FolderSource.Limits(reachTimeout: .milliseconds(200))
        let filmsURL = share.root.appending(path: "Films", directoryHint: .isDirectory)
        let films = try await rig.registry.addFolder(url: filmsURL)
        access.unmounted = [films.bookmark]
        await #expect(throws: FolderAddError.alreadyAdded) { try await rig.registry.addFolder(url: filmsURL) }
        await #expect(throws: FolderAddError.alreadyAdded) {
            try await rig.registry.addFolder(url: share.root.appending(path: "Films/Sci-Fi", directoryHint: .isDirectory))
        }
        await #expect(throws: FolderAddError.holdsAdded) { try await rig.registry.addFolder(url: share.root) }
        // Not answering at all: the same.
        access.unmounted = []
        access.blocking = [films.bookmark]
        defer { access.release() }
        await #expect(throws: FolderAddError.alreadyAdded) { try await rig.registry.addFolder(url: filmsURL) }
        // Another folder on that server is fine.
        let tv = try await rig.registry.addFolder(url: share.root.appending(path: "TV", directoryHint: .isDirectory))
        #expect(rig.registry.folders.map(\.id) == [films.id, tv.id])
    }

    @Test func appModelWithOnlyAFolderIsSignedIn() async throws {
        let tree = try TempTree()
        let model = AppModel(tokens: InMemoryTokenStore([.tmdb: "t"]), defaults: testDefaults(), store: LocalStore(fileURL: nil),
                             factory: ServiceFactory(makePutio: { _ in FakePutio() }, makeCatalog: { _ in FakeCatalog() }, makeProvider: { _ in nil }),
                             folderAccess: FakeFolderAccess())
        #expect(!model.isSignedIn)
        let record = try await model.registry.addFolder(url: tree.root)
        #expect(model.isSignedIn)
        await model.registry.removeFolder(id: record.id)
        #expect(!model.isSignedIn)
    }
}

private func folderEntry(_ relativePath: String = "a.mp4", id: String = "F1") -> LibraryEntry {
    LibraryEntry(file: PutioFile(id: FolderSource.itemID(sourceID: id, relativePath: relativePath), name: relativePath), match: nil,
                 folderName: nil, source: .folder(FolderRef(sourceID: id, relativePath: relativePath, size: nil)))
}
