import Foundation
import Testing
@testable import AMDBKit

@Suite struct SidecarSubtitlesTests {
    struct Case: Sendable, CustomTestStringConvertible {
        let subtitle: String
        /// nil: not the video's.
        let language: String??
        let forced: Bool
        let sdh: Bool
        var testDescription: String { subtitle }

        init(_ subtitle: String, _ language: String?? = .some(nil), forced: Bool = false, sdh: Bool = false) {
            self.subtitle = subtitle; self.language = language; self.forced = forced; self.sdh = sdh
        }

        static func notIts(_ subtitle: String) -> Case { Case(subtitle, .none) }
    }

    nonisolated static let cases: [Case] = [
        Case("Sintel (2010).srt"),
        Case("Sintel (2010).vtt"),
        Case("Sintel (2010).SRT"),
        Case("sintel (2010).srt"),
        Case("Sintel (2010).en.srt", "en"),
        Case("Sintel (2010).eng.srt", "eng"),
        Case("Sintel (2010).fre.srt", "fre"),
        Case("Sintel (2010).per.srt", "per"),
        Case("Sintel (2010).pt-BR.srt", "pt-BR"),
        Case("Sintel (2010).English.srt", "en"),
        Case("Sintel (2010).persian.vtt", "fa"),
        Case("Sintel (2010).Farsi.srt", "fa"),
        Case("Sintel (2010).en.forced.srt", "en", forced: true),
        Case("Sintel (2010).forced.en.srt", "en", forced: true),
        Case("Sintel (2010).forced.srt", .some(nil), forced: true),
        Case("Sintel (2010).en.sdh.srt", "en", sdh: true),
        Case("Sintel (2010).German.SDH.forced.vtt", "de", forced: true, sdh: true),
        // "hi" after a language is SDH; alone it's Hindi.
        Case("Sintel (2010).en.hi.srt", "en", sdh: true),
        Case("Sintel (2010).hi.srt", "hi"),
        Case("Sintel (2010).en.default.srt", "en"),
        Case("Sintel (2010).en.foreign.srt", "en", forced: true),
        Case("Sintel (2010).ext.srt"),
        Case("Sintel (2010).und.srt"),
        Case("Sintel (2010).zxx.srt"),
        Case("Sintel (2010).mul.srt"),
        Case("Sintel (2010).en.sdh.forced.srt", "en", forced: true, sdh: true),
        .notIts("Sintel (2010) Extras.srt"),
        .notIts("Sintel (2010).Directors Cut.srt"),
        .notIts("Sintel (2010).xyz.srt"),
        .notIts("Sintel (2010).2010.srt"),
        .notIts("Sintel (2010).en.fr.srt"),
        .notIts("Sintel (2010).en.ass"),
        .notIts("Sintel (2010).en.sub"),
        .notIts("Sintel.en.srt"),
        .notIts("Other.en.srt"),
        .notIts(".Sintel (2010).en.srt"),
        .notIts("Sintel (2010)..srt"),
    ]

    @Test(arguments: cases) func readsTheSubtitlesName(_ c: Case) {
        let tags = SidecarSubtitles.tags(of: c.subtitle, for: "Sintel (2010).mkv")
        switch c.language {
        case .none:
            #expect(tags == nil)
        case let .some(language):
            #expect(tags?.language == language)
            #expect(tags?.isForced == c.forced)
            #expect(tags?.isSDH == c.sdh)
        }
    }

    @Test func subtitleFilesAndTheOnesAVideoHas() {
        #expect(SidecarSubtitles.isSubtitle("a.srt") && SidecarSubtitles.isSubtitle("a.VTT"))
        #expect(!SidecarSubtitles.isSubtitle("a.ass") && !SidecarSubtitles.isSubtitle("._a.srt") && !SidecarSubtitles.isSubtitle("srt"))
        let names = ["E01.mkv", "E01.en.srt", "E01.srt", "E02.en.srt", "E01 extra.srt", "notes.txt"]
        #expect(SidecarSubtitles.matching("E01.mkv", among: names) == ["E01.en.srt", "E01.srt"])
        #expect(SidecarSubtitles.matching("E02.mp4", among: names) == ["E02.en.srt"])
        // A video whose name has dots of its own.
        #expect(SidecarSubtitles.tags(of: "Dune.Part.Two.2024.1080p.en.srt", for: "Dune.Part.Two.2024.1080p.mkv")?.language == "en")
        #expect(SidecarSubtitles.tags(of: "Dune.Part.Two.2024.1080p.srt", for: "Dune.Part.Two.2024.mkv") == nil)
    }
}
