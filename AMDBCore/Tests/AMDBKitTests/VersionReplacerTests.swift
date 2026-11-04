import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// Uses `RoomFixture`'s library (MakeRoomPlannerTests).
@Suite struct VersionReplacerTests {
    func entry(_ id: Int64, parent: Int64, _ match: LibraryMatch) -> LibraryEntry {
        LibraryEntry(file: RoomFixture.video(id, "new-\(id).mkv", parent: parent, size: 100, added: "2026-11-04T00:00:00"),
                     match: match, folderName: nil)
    }

    @Test func aNewMovieReplacesTheOldMoviesWholeDownload() {
        let folders = RoomFixture.folders + [RoomFixture.folder(90, "Old Movie 2160p", parent: 10)]
        let new = entry(901, parent: 90, RoomFixture.movie(1))
        let removals = VersionReplacer.removals(newEntries: [new], library: RoomFixture.entries + [new], folders: folders)
        #expect(removals == [.init(deleteID: 11, isFolder: true, oldFileIDs: [111], carries: [.init(from: 111, to: 901)])])
    }

    @Test func aLooseOldMovieGoesAsItsFile() {
        let new = entry(902, parent: 10, RoomFixture.movie(2))
        let removals = VersionReplacer.removals(newEntries: [new], library: RoomFixture.entries + [new], folders: RoomFixture.folders)
        #expect(removals.map(\.deleteID) == [12] && removals.first?.isFolder == false)
    }

    @Test func aNewEpisodeTakesOnlyItsOldFileOutOfASeasonPack() {
        // TV Series/Show/Season 1/Pack/ e1, e2 (one download); a new S1E1 alone.
        let folders = RoomFixture.folders + [RoomFixture.folder(28, "Show.S01.Pack", parent: 22)]
        let pack = [entry(281, parent: 28, RoomFixture.episode(1, 1)), entry(282, parent: 28, RoomFixture.episode(1, 2))]
        let new = entry(903, parent: 22, RoomFixture.episode(1, 1))
        let library = RoomFixture.entries.filter { $0.match?.season != 1 } + pack + [new]
        let removals = VersionReplacer.removals(newEntries: [new], library: library, folders: folders)
        #expect(removals == [.init(deleteID: 281, isFolder: false, oldFileIDs: [281], carries: [.init(from: 281, to: 903)])])
    }

    @Test func aNewSeasonPackReplacesTheOldSeasonDownloadWhole() {
        let folders = RoomFixture.folders + [RoomFixture.folder(28, "Show.S01.720p", parent: 22), RoomFixture.folder(29, "Show.S01.1080p", parent: 22)]
        let old = [entry(281, parent: 28, RoomFixture.episode(1, 1)), entry(282, parent: 28, RoomFixture.episode(1, 2))]
        let new = [entry(291, parent: 29, RoomFixture.episode(1, 1)), entry(292, parent: 29, RoomFixture.episode(1, 2))]
        let library = RoomFixture.entries.filter { $0.match?.season != 1 } + old + new
        let removals = VersionReplacer.removals(newEntries: new, library: library, folders: folders)
        #expect(removals.map(\.deleteID) == [28] && removals.first?.oldFileIDs.sorted() == [281, 282])
        #expect(Set(removals.first?.carries ?? []) == [.init(from: 281, to: 291), .init(from: 282, to: 292)])
    }

    /// A copy on Plex, Jellyfin, WebDAV or a folder (negative id) is never deleted, even where put.io's would be.
    @Test func copiesOnOtherLibrariesAreNeverReplaced() {
        let folders = RoomFixture.folders + [RoomFixture.folder(90, "Old Movie 2160p", parent: 10)]
        let new = entry(901, parent: 90, RoomFixture.movie(1))
        let server = entry(-111, parent: 11, RoomFixture.movie(1))
        let removals = VersionReplacer.removals(newEntries: [new], library: RoomFixture.entries + [server, new], folders: folders)
        #expect(removals == [.init(deleteID: 11, isFolder: true, oldFileIDs: [111], carries: [.init(from: 111, to: 901)])])
        // Only a server copy: nothing goes.
        let onlyServer = VersionReplacer.removals(newEntries: [new], library: [server, new], folders: folders)
        #expect(onlyServer.isEmpty)
    }

    @Test func nothingElseIsTouched() {
        let new = entry(904, parent: 10, RoomFixture.movie(999))
        #expect(VersionReplacer.removals(newEntries: [new], library: RoomFixture.entries + [new], folders: RoomFixture.folders).isEmpty)
    }

    func running(_ id: Int64, _ kind: MediaKind, tmdb: Int, season: Int? = nil, episode: Int? = nil) -> TrackedTransfer {
        TrackedTransfer(pending: PendingTransfer(transferID: id, tmdbID: tmdb, kind: kind, title: "T", posterPath: nil, backdropPath: nil,
                                                 season: season, episode: episode, createdAt: Date(), link: "magnet:"),
                        transfer: nil, phase: .downloading)
    }

    func target(_ kind: MediaKind, tmdb: Int, season: Int? = nil, episode: Int? = nil) -> TransferTarget {
        TransferTarget(tmdbID: tmdb, kind: kind, title: "T", posterPath: nil, backdropPath: nil, season: season, episode: episode)
    }

    @Test func aNewGetReplacesRunningDownloadsItCovers() {
        let all = [running(1, .movie, tmdb: 5), running(2, .movie, tmdb: 6), running(3, .tv, tmdb: 9, season: 2),
                   running(4, .tv, tmdb: 9, season: 2, episode: 3), running(5, .tv, tmdb: 9, season: 3, episode: 1)]
        #expect(VersionReplacer.superseded(by: target(.movie, tmdb: 5), running: all).map(\.id) == [1])
        // An episode never cancels its season's download.
        #expect(VersionReplacer.superseded(by: target(.tv, tmdb: 9, season: 2, episode: 3), running: all).map(\.id) == [4])
        #expect(VersionReplacer.superseded(by: target(.tv, tmdb: 9, season: 2), running: all).map(\.id) == [3, 4])
        #expect(VersionReplacer.superseded(by: target(.tv, tmdb: 9, season: 4), running: all).isEmpty)
        // An unknown title (tmdb 0) replaces nothing.
        #expect(VersionReplacer.superseded(by: target(.movie, tmdb: 0), running: [running(7, .movie, tmdb: 0)]).isEmpty)
    }
}

@Suite struct KeepOneVersionSettingTests {
    @Test func onByDefaultAndForOlderSettings() throws {
        let old = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
        #expect(old.keepOneVersion)
        var off = old
        off.keepOneVersion = false
        let back = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(off))
        #expect(!back.keepOneVersion)
    }
}
