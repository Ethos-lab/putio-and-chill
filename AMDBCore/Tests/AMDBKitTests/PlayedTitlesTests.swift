import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// What was played here, for Surprise Me and Blast from the Past.
@MainActor @Suite struct PlayedTitlesTests {
    func library(_ file: PutioFile) async -> LibraryIndex {
        let library = LibraryIndex(store: LocalStore(fileURL: nil))
        library.configure(putio: FakePutio(), catalog: TitleModelTests.catalog)
        await library.record(file: file, match: SwitchVersionResumeTests.dune)
        return library
    }

    /// Watched on another device: put.io's position is in the credits, but nobody here saw when. It was watched after
    /// the file arrived, so it's at least that recent (Blast from the Past took a movie added this week for one seen
    /// over a year ago).
    @Test func watchedElsewhereIsAsRecentAsItsFile() async {
        let library = await library(PutioFile(id: 1, name: "Dune.2021.mkv", fileType: "VIDEO", createdAt: "2026-10-31T04:38:17",
                                              startFrom: 6787, videoMetadata: .init(duration: 7257)))
        let played = library.playedTitles
        #expect(played.map(\.finished) == [true])
        #expect(played.first?.lastSeen == PutioDate.parse("2026-10-31T04:38:17"))
    }

    @Test func watchedHereKeepsWhenItWas() async {
        let library = await library(PutioFile(id: 1, name: "Dune.2021.mkv", fileType: "VIDEO", createdAt: "2026-10-31T04:38:17",
                                              startFrom: 0, videoMetadata: .init(duration: 7257)))
        let watched = Date(timeIntervalSince1970: 1_800_000_000)
        library.noteProgress(fileID: 1, seconds: 0, now: watched, watched: true)
        #expect(library.playedTitles.first?.lastSeen == watched)
    }
}
