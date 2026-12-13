import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

struct ProfileStoreTests {
    static func profile(_ name: String) -> Profile {
        Profile(name: name, icon: .popcorn, isMain: false, settings: AppSettings.defaults.personal,
                now: Date(timeIntervalSince1970: 1_800_000_000))
    }

    static func folderID(_ putio: FakePutio) async throws -> Int64 {
        let folder = try await putio.listFiles(parentID: 0).files.first { $0.name == ProfileStore.folderName }
        return try #require(folder).id
    }

    @Test func savesListsAndReplacesTheOldFile() async throws {
        let putio = FakePutio()
        let store = ProfileStore(putio: putio)
        #expect(try await store.list().isEmpty)
        var sara = Self.profile("Sara")
        try await store.save(sara)
        sara.name = "Sara K"
        try await store.save(sara)
        let listed = try await store.list()
        #expect(listed.map(\.name) == ["Sara K"])
        let files = try await putio.listFiles(parentID: try await Self.folderID(putio)).files
        #expect(files.filter { $0.name.hasSuffix(".json") }.count == 1)
        // A copy per save doesn't pile up in put.io's trash.
        #expect(try await putio.trash().files.isEmpty)
    }

    @Test func photoAndDelete() async throws {
        let putio = FakePutio()
        let store = ProfileStore(putio: putio)
        let kid = Self.profile("Kid")
        try await store.save(kid)
        try await store.savePhoto(Data([1, 2, 3]), profileID: kid.id)
        #expect(try await store.photo(profileID: kid.id) == Data([1, 2, 3]))
        try await store.delete(profileID: kid.id)
        #expect(try await store.list().isEmpty)
        #expect(try await store.photo(profileID: kid.id) == nil)
    }

    @Test func aDuplicateFileIsResolvedToTheNewestAndTheOldOneDeleted() async throws {
        let putio = FakePutio()
        let store = ProfileStore(putio: putio)
        var sara = Self.profile("Sara")
        let folder = try await putio.createFolder(name: ProfileStore.folderName, parentID: 0).id
        _ = try await putio.uploadFile(try ProfileFile.encode(sara), name: "\(sara.id).json", parentID: folder)
        sara.name = "Sara K"
        _ = try await putio.uploadFile(try ProfileFile.encode(sara), name: "\(sara.id) (1).json", parentID: folder)
        #expect(try await store.list().map(\.name) == ["Sara K"])
        #expect(putio.names(in: folder) == ["\(sara.id) (1).json"])
    }

    @Test func anUnreadableFileIsSkipped() async throws {
        let putio = FakePutio()
        let store = ProfileStore(putio: putio)
        try await store.save(Self.profile("Kid"))
        let folder = try await Self.folderID(putio)
        _ = try await putio.uploadFile(Data("nope".utf8), name: "\(UUID().uuidString.lowercased()).json", parentID: folder)
        _ = try await putio.uploadFile(Data("{}".utf8), name: "notes.json", parentID: folder)
        #expect(try await store.list().map(\.name) == ["Kid"])
    }

    /// Files that are a profile's by name but can't be taken for it (unreadable, or holding another profile) are
    /// reported, so nobody takes put.io for having no profiles.
    @Test func filesThatCannotBeReadAreReported() async throws {
        let putio = FakePutio()
        let store = ProfileStore(putio: putio)
        try await store.save(Self.profile("Kid"))
        let folder = try await Self.folderID(putio)
        let junk = UUID().uuidString.lowercased()
        _ = try await putio.uploadFile(Data("nope".utf8), name: "\(junk).json", parentID: folder)
        let misnamed = UUID().uuidString.lowercased()
        _ = try await putio.uploadFile(try ProfileFile.encode(Self.profile("Sara")), name: "\(misnamed).json", parentID: folder)
        let listing = try await store.listing()
        #expect(listing.profiles.map(\.name) == ["Kid"])
        #expect(listing.unreadable == [junk, misnamed])
    }

    /// Two profile folders (two devices made one at once): every device uses the same one, the lowest id.
    @Test func twoFoldersOfTheSameNameMeanTheOldestOne() async throws {
        let putio = FakePutio()
        putio.add(PutioFile(id: 500, name: ProfileStore.folderName, fileType: "FOLDER", parentId: 0), to: 0)
        putio.add(PutioFile(id: 400, name: ProfileStore.folderName, fileType: "FOLDER", parentId: 0), to: 0)
        let kid = Self.profile("Kid")
        try await ProfileStore(putio: putio).save(kid)
        #expect(putio.names(in: 400) == ["\(kid.id).json"])
        #expect(putio.names(in: 500).isEmpty)
    }

    @Test func listingFailureThrows() async throws {
        let putio = FakePutio()
        putio.failsListing = true
        await #expect(throws: (any Error).self) { try await ProfileStore(putio: putio).list() }
    }

    /// A few at a time, not one by one: up to six profile files are read at once.
    @Test func readsUpToSixProfileFilesAtOnce() async throws {
        let putio = FakePutio()
        let store = ProfileStore(putio: putio)
        for index in 0..<10 { try await store.save(Self.profile("P\(index)")) }
        putio.dataDelay = .milliseconds(80)
        let listed = try await store.list()
        #expect(listed.count == 10)
        #expect(putio.mostReadsAtOnce == ProfileStore.readsAtOnce)
        #expect(ProfileStore.readsAtOnce == 6)
    }

    /// The listing says how many profile files there are once the folder is read, then each one read.
    @MainActor @Test func theListingReportsEachProfileFileRead() async throws {
        let putio = FakePutio()
        let store = ProfileStore(putio: putio)
        for name in ["A", "B", "C"] { try await store.save(Self.profile(name)) }
        let seen = Reports()
        _ = try await store.listing { read, total in seen.add(read, total) }
        #expect(seen.all.map(\.read) == [0, 1, 2, 3])
        #expect(seen.all.allSatisfy { $0.total == 3 })
    }

    /// No profiles folder: nothing to read, said at once.
    @MainActor @Test func noFolderReportsNothingToRead() async throws {
        let seen = Reports()
        _ = try await ProfileStore(putio: FakePutio()).listing { read, total in seen.add(read, total) }
        #expect(seen.all.map(\.read) == [0])
        #expect(seen.all.map(\.total) == [0])
    }

    @MainActor final class Reports {
        var all: [(read: Int, total: Int)] = []
        func add(_ read: Int, _ total: Int) { all.append((read, total)) }
    }

    @Test func aCorruptNewestFileFallsBackToTheOlderOneWhichIsKept() async throws {
        let putio = FakePutio()
        let store = ProfileStore(putio: putio)
        let sara = Self.profile("Sara")
        let folder = try await putio.createFolder(name: ProfileStore.folderName, parentID: 0).id
        _ = try await putio.uploadFile(try ProfileFile.encode(sara), name: "\(sara.id).json", parentID: folder)
        _ = try await putio.uploadFile(Data("garbage".utf8), name: "\(sara.id) (1).json", parentID: folder)
        #expect(try await store.list().map(\.name) == ["Sara"])
        #expect(putio.names(in: folder) == ["\(sara.id) (1).json", "\(sara.id).json"])
    }

    @Test func aTransportFailureReadingAFileThrows() async throws {
        let putio = FakePutio()
        let store = ProfileStore(putio: putio)
        try await store.save(Self.profile("Kid"))
        let folder = try await Self.folderID(putio)
        let file = try #require(try await putio.listFiles(parentID: folder).files.first)
        putio.failingData = [file.id]
        await #expect(throws: (any Error).self) { try await store.list() }
    }

    @Test func aSaveLeavesANewerCopyUploadedMeanwhile() async throws {
        let putio = FakePutio()
        let store = ProfileStore(putio: putio)
        let sara = Self.profile("Sara")
        try await store.save(sara)
        let folder = try await Self.folderID(putio)
        // Another device's later upload (a higher id).
        putio.add(PutioFile(id: 9_999_999, name: "\(sara.id) (1).json", fileType: "TEXT", parentId: folder), to: folder)
        try await store.save(sara)
        #expect(putio.names(in: folder).contains("\(sara.id) (1).json"))
        #expect(putio.names(in: folder).count == 2)
    }
}
