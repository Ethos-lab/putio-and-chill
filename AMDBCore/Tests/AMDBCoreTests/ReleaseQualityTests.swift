import Testing
@testable import AMDBCore

@Suite struct ReleaseQualityTests {
    private func issues(_ name: String, gb: Double? = nil) -> [QualityIssue] {
        Release(name: name, link: name, sizeBytes: gb.map { Int64($0 * 1_000_000_000) }, sources: []).issues
    }

    @Test(arguments: [
        "Club.Kid.2026.1080p.HDCAM.x264-ABC", "Club Kid 2026 CAM x264", "Club.Kid.2026.HQ.CAM.1080p", "Club Kid (2026) 1080p CAMRip",
        "Club.Kid.2026.1080p.TS.x264-ABC", "Club.Kid.2026.HDTS.1080p", "Club Kid 2026 TELESYNC", "Club_Kid_2026_V2_HD-TS_x264",
        "Club.Kid.2026.HDCAM.1080p.WEB-DL.x264", "Club Kid 2026 Hindi PreDVD Rip 720p", "Club.Kid.CAM.x264",
    ])
    func cinemaRecordings(name: String) {
        #expect(issues(name) == [.camera])
        #expect(ReleaseNameParser.parse(name).source == "CAM")
        #expect(ReleaseNameParser.parse(name).title == "Club Kid")
    }

    @Test(arguments: [
        "Club.Kid.2026.DVDSCR.x264-ABC", "Club Kid 2026 1080p SCREENER", "Club.Kid.2026.HDTC.1080p", "Club.Kid.2026.TELECINE.x264",
        "Club.Kid.1996.VHSRip", "Club.Kid.2026.R5.XviD",
    ])
    func earlyCopies(name: String) { #expect(issues(name) == [.lowPicture]) }

    @Test(arguments: [
        "Club.Kid.2026.1080p.WEBRip.LiNE.x264", "Club.Kid.2026.1080p.HDRip.LINE.AUDIO", "Club.Kid.2026.German.MD.1080p.WEB.x264-ABC",
        "Club Kid 2026 1080p WEB Mic Dubbed", "Club.Kid.2026.German.LD.720p.BluRay",
    ])
    func poorSound(name: String) { #expect(issues(name) == [.lowSound]) }

    /// Titles, groups and ordinary tags that only look like those words.
    @Test(arguments: [
        "Cam.2018.1080p.NF.WEB-DL.DDP5.1.x264-NTG", "Walk.the.Line.2005.1080p.BluRay.x264", "The.Thin.Red.Line.1998.720p.BluRay",
        "Club.Kid.2026.1080p.WEB.H264-CAM", "Club.Kid.2026.1080p.BluRay.DTS.x264-TS", "V.H.S.2012.1080p.BluRay.x264", "VHS.2012.1080p.BluRay",
        "Camp.Rock.2008.1080p.WEB", "Severance.S02E04.1080p.WEB.H264-NTb", "Club.Kid.2026.1080p.WEB-DL.DDP5.1.H.264",
        "Finish.Line.S01E02.1080p.WEB", "Screener.S01E01.720p.WEB",
    ])
    func goodOnes(name: String) {
        #expect(issues(name).isEmpty)
    }

    /// Far below what the resolution needs; small copies people like are fine, and so is any episode.
    @Test func filesTooSmallForTheirResolution() {
        #expect(issues("Club.Kid.2026.1080p.WEB.x264", gb: 0.6) == [.lowPicture])
        #expect(issues("Club.Kid.2026.2160p.WEB.x265", gb: 1.2) == [.lowPicture])
        #expect(issues("Club.Kid.2026.720p.WEB.x264", gb: 0.3) == [.lowPicture])
        #expect(issues("Club Kid (2026) [1080p] [WEB] [ABC]", gb: 1.6).isEmpty)
        #expect(issues("Club.Kid.2026.1080p.WEB.x265", gb: 0.7).isEmpty)
        #expect(issues("Club Kid (2026) [720p] [WEB]", gb: 0.8).isEmpty)
        #expect(issues("Severance.S02E04.1080p.WEB.x265", gb: 0.2).isEmpty)
        #expect(issues("Club.Kid.2026.1080p.WEB.x264").isEmpty)
    }
}
