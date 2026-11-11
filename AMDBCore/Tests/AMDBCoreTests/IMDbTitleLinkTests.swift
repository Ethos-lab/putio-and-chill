import Foundation
import Testing
@testable import AMDBCore

/// "Rate on IMDb" is a plain link to the title's public page; nothing else is ever opened from it.
@Suite struct IMDbTitleLinkTests {
    @Test func aTitlesPage() {
        #expect(IMDbLink.titleURL("tt0816692")?.absoluteString == "https://www.imdb.com/title/tt0816692/")
        #expect(IMDbLink.titleURL("tt11650328")?.absoluteString == "https://www.imdb.com/title/tt11650328/")
    }

    @Test func onlyATitleIDMakesALink() {
        for text in ["javascript:", "javascript:alert(1)", "", "tt", "tt12a", "TT0816692", "nm0000001", " tt0816692",
                     "tt0816692/", "tt0816692?x=1", "tt0816692\n", "https://www.imdb.com/title/tt0816692/", "tt٠١٢"] {
            #expect(IMDbLink.titleURL(text) == nil, "\(text)")
        }
    }
}
