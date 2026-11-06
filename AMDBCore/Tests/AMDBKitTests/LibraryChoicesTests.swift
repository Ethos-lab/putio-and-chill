import Testing
@testable import AMDBKit

@Suite struct LibraryChoicesTests {
    @Test func nothingAdded() {
        let choices = LibraryChoices.make(putio: nil, plex: nil, jellyfin: [], webdav: [], folders: [], includeFolders: true)
        #expect(choices.map(\.kind) == [.putio, .plex, .jellyfin, .webdav, .folder])
        #expect(choices.allSatisfy { !$0.isAdded && $0.detail == nil })
    }

    @Test func addedOnesSayWhoOrHowMany() {
        let choices = LibraryChoices.make(putio: "amir", plex: "amir_plex", jellyfin: ["Home", "Cabin"], webdav: ["NAS"],
                                          folders: ["Movies", "Shows", "Kids"], includeFolders: true)
        #expect(choices.map(\.detail) == ["amir", "amir_plex", "2 servers", "NAS", "3 folders"])
        #expect(choices.allSatisfy { $0.isAdded })
    }

    @Test func putioWithoutANameYet() {
        let choices = LibraryChoices.make(putio: "", plex: nil, jellyfin: [], webdav: [], folders: [], includeFolders: false)
        #expect(choices.first == LibraryChoice(kind: .putio, isAdded: true, detail: "Connected"))
        #expect(choices.map(\.kind) == [.putio, .plex, .jellyfin, .webdav])   // no folders on Apple TV
    }
}
