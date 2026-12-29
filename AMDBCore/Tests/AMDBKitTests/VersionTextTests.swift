import AMDBCore
import Testing
@testable import AMDBKit

@Suite struct VersionTextTests {
    static let movie = MediaQuery.movie(imdbID: nil, title: "Club Kid", year: 2026)

    @Test(arguments: [
        ("Club Kid (2026) [1080p] [WEB] [ABC]", "Web", "ABC"),
        ("Club.Kid.2026.1080p.WEBRip.10Bit.DDP5.1.x265-NeoNoir", "Web Rip", "H.265 · Dolby Digital+ · NeoNoir"),
        ("Club Kid 2026 1080p AMZN WEB-DL DDP5.1 H264-CHORTLE", "Web", "H.264 · Dolby Digital+ · CHORTLE"),
        ("Club.Kid.2026.2160p.UHD.BluRay.REMUX.DV.HDR.HEVC.TrueHD.Atmos-FLUX", "Blu-ray Remux · HDR · Dolby Vision", "H.265 · Dolby Atmos · FLUX"),
        ("Club.Kid.2026.EXTENDED.1080p.BluRay.x264-SPARKS", "Blu-ray · Extended", "H.264 · SPARKS"),
        // A bracket about quality isn't who made it.
        ("Club Kid (2026) WEBRip [1080p]", "Web Rip", nil),
    ] as [(String, String, String?)])
    func saysItInWords(name: String, headline: String, detail: String?) {
        let text = VersionText(name: name, query: Self.movie)
        #expect(text.headline == headline)
        #expect(text.detail == detail)
        #expect(text.issues.isEmpty)
    }

    @Test func warnsAboutCinemaRecordings() {
        let text = VersionText(name: "Club.Kid.2026.1080p.HDCAM.x264-ABC", query: Self.movie)
        #expect(text.issues == [.camera] && text.headline == "Cinema Recording")
    }

    /// A name that says nothing about the copy is shown as it is.
    @Test func fallsBackToTheName() {
        #expect(VersionText(name: "Club Kid 2026", query: Self.movie).headline == "Club Kid 2026")
    }

    /// Another title, year, season or episode is named first, so it isn't taken by mistake.
    @Test func namesAnotherTitle() {
        #expect(VersionText(name: "Club.Kids.Forever.2026.1080p.WEB.H264-ABC", query: Self.movie).headline == "Club Kids Forever (2026)")
        #expect(VersionText(name: "Club.Kid.1999.1080p.WEB.H264-ABC", query: Self.movie).headline == "Club Kid (1999)")
        // A festival year is the same film; accents and punctuation don't matter.
        #expect(VersionText(name: "Club.Kid.2025.1080p.WEB.H264-ABC", query: Self.movie).headline == "Web")
        #expect(VersionText(name: "Amelie.2001.1080p.BluRay", query: .movie(imdbID: nil, title: "Amélie", year: 2001)).headline == "Blu-ray")

        let episode = MediaQuery.episode(imdbID: nil, title: "Grey's Anatomy", season: 2, episode: 5)
        #expect(VersionText(name: "Greys.Anatomy.S02E05.1080p.WEB-ABC", query: episode).headline == "Web")
        #expect(VersionText(name: "Greys.Anatomy.S02E04-E05.1080p.WEB-ABC", query: episode).headline == "Web")
        #expect(VersionText(name: "Greys.Anatomy.S02E06.1080p.WEB-ABC", query: episode).headline == "Greys Anatomy · S02E06")
    }

    @Test func packsSayWhichSeasons() {
        let season = MediaQuery.season(imdbID: nil, title: "Old Show", season: 2)
        #expect(VersionText(name: "Old.Show.S02.1080p.WEB-ABC", query: season, showsResolution: true).headline == "1080p · Web")
        #expect(VersionText(name: "Old.Show.S01-S04.1080p.WEB-ABC", query: season).headline == "Web · Seasons 1–4")
    }

    /// A search by words can find anything, so every version says what it is.
    @Test func searchByWordsNamesTheTitle() {
        let text = VersionText(name: "Club.Kid.2026.1080p.WEB.H264-ABC", query: .text("club"))
        #expect(text.headline == "Club Kid (2026)" && text.detail == "Web · H.264 · ABC")
    }
}
