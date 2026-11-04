import Foundation
import Testing
@testable import AMDBKit
import AMDBCore

@Suite struct SourceIDTests {
    @Test func stableIDsAreNegativeAndDeterministic() {
        let a = SourceID.stable("jf:srv:item1")
        #expect(a < 0)
        #expect(a == SourceID.stable("jf:srv:item1"))
        #expect(a != SourceID.stable("jf:srv:item2"))
        #expect(a != SourceID.stable("jf:other:item1"))
    }

    /// Every device must give a server's item the same id (positions, matches and the library cache are keyed by it):
    /// the value is pinned, so a change to how it's made can't slip through.
    @Test func stableIDIsPinned() {
        #expect(SourceID.stable("jf:srv:item1") == -36_796_797_425_349_581)
    }

    /// How an entry's source is saved (the library cache, other devices' copies): pinned too.
    @Test func entrySourceEncodesAsBefore() throws {
        let ref = JellyfinRef(serverID: "srv", itemID: "abc", mediaSourceID: "m", container: "mkv", videoCodec: "h264",
                              audioCodec: "dts")
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let json = #"{"jellyfin":{"_0":{"audioCodec":"dts","container":"mkv","itemID":"abc","mediaSourceID":"m","serverID":"srv","videoCodec":"h264"}}}"#
        #expect(String(decoding: try encoder.encode(EntrySource.jellyfin(ref)), as: UTF8.self) == json)
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(json.utf8)) == .jellyfin(ref))
        // Only the ids are required.
        let minimal = #"{"jellyfin":{"_0":{"itemID":"abc","serverID":"srv"}}}"#
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(minimal.utf8)) == .jellyfin(JellyfinRef(serverID: "srv", itemID: "abc")))
        // In an entry: under "source", absent for put.io's files.
        let entry = LibraryEntry(file: PutioFile(id: 1, name: "a.mkv"), match: nil, folderName: nil)
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any]
        #expect(object?["source"] == nil)
        let jf = LibraryEntry(file: PutioFile(id: -5, name: "a.mkv"), match: nil, folderName: nil, source: .jellyfin(ref))
        let jfObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(jf)) as? [String: Any]
        #expect((jfObject?["source"] as? [String: Any])?["jellyfin"] != nil)
    }

    /// A Plex server's entries: pinned the same way.
    @Test func plexEntrySourceEncoding() throws {
        let ref = PlexRef(serverID: "srv", ratingKey: "101", partKey: "/library/parts/7001/1/file.mp4", container: "mp4",
                          videoCodec: "h264", audioCodec: "aac")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let json = #"{"plex":{"_0":{"audioCodec":"aac","container":"mp4","partKey":"/library/parts/7001/1/file.mp4","ratingKey":"101","serverID":"srv","videoCodec":"h264"}}}"#
        #expect(String(decoding: try encoder.encode(EntrySource.plex(ref)), as: UTF8.self) == json)
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(json.utf8)) == .plex(ref))
        let minimal = #"{"plex":{"_0":{"ratingKey":"101","serverID":"srv"}}}"#
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(minimal.utf8)) == .plex(PlexRef(serverID: "srv", ratingKey: "101")))
        // Jellyfin's saved form still decodes as Jellyfin.
        let jf = #"{"jellyfin":{"_0":{"itemID":"abc","serverID":"srv"}}}"#
        #expect(try JSONDecoder().decode(EntrySource.self, from: Data(jf.utf8)) == .jellyfin(JellyfinRef(serverID: "srv", itemID: "abc")))
        let id = SourceID.stable("px:srv:101")
        let entry = LibraryEntry(file: PutioFile(id: id, name: "Big Buck Bunny.mp4"), match: nil, folderName: nil, source: .plex(ref))
        let decoded = try JSONDecoder().decode(LibraryEntry.self, from: JSONEncoder().encode(entry))
        #expect(decoded == entry)
        #expect(decoded.sourceKey == .plex(serverID: "srv"))
        #expect(!decoded.isPutio)
        #expect(id != SourceID.stable("jf:srv:101"))
    }

    @Test func oldSnapshotsLoadAsPutioEntries() throws {
        let url = try #require(Bundle.module.url(forResource: "library-v17", withExtension: "json", subdirectory: "Fixtures"))
        let snapshot = try JSONDecoder().decode(LibrarySnapshot.self, from: Data(contentsOf: url))
        #expect(snapshot.entries.count == 2)
        #expect(snapshot.entries.allSatisfy { $0.source == nil && $0.isPutio })
        let again = try JSONDecoder().decode(LibrarySnapshot.self, from: JSONEncoder().encode(snapshot))
        #expect(again == snapshot)
    }

    @Test func oldStateLoadsUnchanged() throws {
        let url = try #require(Bundle.module.url(forResource: "state-v17", withExtension: "json", subdirectory: "Fixtures"))
        let state = try JSONDecoder().decode(LocalState.self, from: Data(contentsOf: url))
        #expect(!state.matches.isEmpty)
        #expect(!state.downloads.isEmpty)
    }

    @Test func jellyfinEntriesRoundTrip() throws {
        let ref = JellyfinRef(serverID: "srv", itemID: "abc", mediaSourceID: "abc", container: "mkv", videoCodec: "h264", audioCodec: "dts")
        let id = SourceID.stable("jf:srv:abc")
        let entry = LibraryEntry(file: PutioFile(id: id, name: "Sintel (2010).mkv"), match: nil, folderName: nil, source: .jellyfin(ref))
        let decoded = try JSONDecoder().decode(LibraryEntry.self, from: JSONEncoder().encode(entry))
        #expect(decoded == entry)
        #expect(!decoded.isPutio)
    }
}
