import Testing
@testable import AMDBCore

@Suite struct TextToolsTests {
    @Test func keywordsDropPunctuation() {
        #expect(TextTools.keywords("Dune: Part Two 2024") == "Dune Part Two 2024")
        #expect(TextTools.keywords("Grey's Anatomy S20E01") == "Greys Anatomy S20E01")
        #expect(TextTools.keywords("Love, Death & Robots S01") == "Love Death Robots S01")
    }

    @Test func sizes() {
        #expect(TextTools.bytes("1.5", unit: "GB") == 1_610_612_736)
        #expect(TextTools.bytes("500", unit: "MB") == 524_288_000)
        #expect(TextTools.bytes("1,024", unit: "KB") == 1_048_576)
        #expect(TextTools.bytes("584", unit: "bytes") == 584)
        #expect(TextTools.bytes("x", unit: "GB") == nil)
    }

    @Test func plainText() {
        #expect(TextTools.plainText("<b>A&amp;B</b>  x") == "A&B x")
        #expect(TextTools.decodeEntities("&#39;&#x41;") == "'A")
    }
}
