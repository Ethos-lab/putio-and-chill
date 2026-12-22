import Foundation
import Testing
@testable import AMDBCore

@Suite struct MyMovizListTests {
    /// The list layout since December 2026: one `data-feed-row` per title, the English title and "(year)" in the
    /// heading, the IMDb id in the poster's file name.
    static func row(_ id: Int, title: String, year: String?, imdbID: String?) -> String {
        let poster = imdbID.map { #"<img src="https://imgsources.cc/images/cover/10/\#($0).jpg" width="120">"# } ?? ""
        let yearSpan = year.map { #"<span class="en-y">(\#($0))</span>"# } ?? ""
        return """
        <li data-idx="\(id)" class="row" data-feed-row data-id="\(id)">
        <a class="r-pos pos" href="/movies/\(id)/x" tabindex="-1" aria-hidden="true">\(poster)</a>
        <div class="r-body"><h2 class="r-t"><a class="r-a" href="/movies/\(id)/x"><span class="en r-en" dir="ltr" data-title>\
        <span class="en-t">\(title)</span>\(yearSpan)</span><span class="r-sub"><span class="r-fa">عنوان</span></span></a></h2>
        <div class="r-facts"><a href="/genres/comedy">کمدی</a></div></div></li>
        """
    }

    static let page = """
    <ul class="mod feed m-feedA" id="feedA" data-sec="rows-a" data-per="10">
    \(row(225557, title: "Unit 23 Reloaded", year: "2024", imdbID: "tt10303912"))
    \(row(225407, title: "Don&#039;t Move", year: "2026", imdbID: "tt30810705"))
    \(row(1, title: "No Poster", year: nil, imdbID: nil))
    </ul>
    <a class="sc sc-s sc-lnk" href="https://www.imdb.com/title/tt99999999/">IMDb</a>
    """

    static func page(_ titles: Range<Int>) -> String {
        titles.map { row($0, title: "Title \($0)", year: "2026", imdbID: "tt\(1_000_000 + $0)") }.joined(separator: "\n")
    }

    @Test func readsTitleYearAndIMDbIDFromEachRow() {
        let titles = MyMovizClient.parse(Self.page)
        #expect(titles.map(\.title) == ["Unit 23 Reloaded", "Don't Move", "No Poster"])
        #expect(titles.map(\.year) == [2024, 2026, nil])
        #expect(titles.map(\.imdbID) == ["tt10303912", "tt30810705", nil], "an id never leaks from another row")
        #expect(titles.allSatisfy { $0.kind == .movie && $0.source == "MYMOVIZ" })
    }

    /// The layout before December 2026: one `mv-card` link per title, "Title Year" in its title attribute.
    static let cardPage = """
    <article class="mv-ritem">
    <a class="mv-card" href="/movies/225557/unit-23-reloaded-2024" data-guid="225557" title="Unit 23 Reloaded 2024">
    <div class="mv-card__poster"><img class="mv-card__img" src="https://imgsources.cc/./images/cover/10/tt10303912.jpg">
    </div></a></article>
    <article class="mv-ritem">
    <a class="mv-card" href="/movies/225407/dont-move-2026" data-guid="225407" title="Don&#039;t Move 2026">
    <div class="mv-card__poster"><img class="mv-card__img" src="https://imgsources.cc/./images/cover/30/tt30810705.jpg"></div></a></article>
    """

    @Test func stillReadsTheOldCards() {
        let titles = MyMovizClient.parse(Self.cardPage)
        #expect(titles.map(\.title) == ["Unit 23 Reloaded", "Don't Move"])
        #expect(titles.map(\.year) == [2024, 2026])
        #expect(titles.map(\.imdbID) == ["tt10303912", "tt30810705"])
    }

    /// A layout the app has never seen: only the item links and posters are left to go by.
    static let unknownPage = """
    <nav><a href="/tvshows/9/menu-show-2020">menu</a></nav>
    <div class="grid">
      <div class="x"><a href="/movies/300/the-first-one-2026"><img src="/c/tt30000001.jpg"></a>
        <a href="/movies/300/the-first-one-2026">The First One</a></div>
      <div class="x"><a href="/movies/301/no-year-here"><img src="/c/nothing.jpg"></a></div>
      <div class="x"><a href="/movies/302/x-men-97-1997"><img src="/c/tt30000003.jpg"></a></div>
    </div>
    """

    @Test func readsItemLinksWhenTheLayoutIsUnknown() {
        let titles = MyMovizClient.parse(Self.unknownPage, kind: .movie)
        #expect(titles.map(\.title) == ["The First One", "No Year Here", "X Men 97"])
        #expect(titles.map(\.year) == [2026, nil, 1997])
        #expect(titles.map(\.imdbID) == ["tt30000001", nil, "tt30000003"], "an id never leaks from the next item")
        #expect(MyMovizClient.parse(Self.unknownPage, kind: .tv).map(\.title) == ["Menu Show"], "only this list's kind")
    }

    @Test func layoutFreeReadingTakesOnlyTheFirstTen() {
        let links = (0..<25).map { #"<a href="/movies/\#($0)/title-\#($0)-2026"><img src="tt\#(2_000_000 + $0).jpg"></a>"# }
        #expect(MyMovizClient.parse(links.joined(separator: "\n")).count == 10, "later sections on the page are other lists")
    }

    @Test func saysWhichReadingMatched() {
        #expect(MyMovizClient.read(Self.page, kind: .movie).layout == .rows)
        #expect(MyMovizClient.read(Self.cardPage, kind: .movie).layout == .cards)
        #expect(MyMovizClient.read(Self.unknownPage, kind: .movie).layout == .links)
        #expect(MyMovizClient.read("<html></html>", kind: .movie).titles.isEmpty)
    }

    @Test func fetchesPagesUntilItHas24Titles() async throws {
        let stub = StubTransport { request in
            let pageNumber = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "p" }?.value.flatMap(Int.init) ?? 1
            let start = (pageNumber - 1) * 10
            return (200, Data(Self.page(start..<start + 10).utf8))
        }
        let titles = try await MyMovizClient(kind: .movie, transport: stub).latestTitles()
        #expect(titles.count == 24)
        #expect(titles.first?.title == "Title 0")
        #expect(stub.requests.map { $0.url?.absoluteString } == [
            "https://mymoviz.co/main/latest-movies",
            "https://mymoviz.co/main/latest-movies?p=2",
            "https://mymoviz.co/main/latest-movies?p=3",
        ])
    }

    @Test func tvShowsComeFromTheTVPage() async throws {
        let stub = StubTransport { _ in (200, Data(Self.page.utf8)) }
        let titles = try await MyMovizClient(kind: .tv, transport: stub).latestTitles()
        #expect(titles.allSatisfy { $0.kind == .tv })
        #expect(stub.requests.first?.url?.absoluteString == "https://mymoviz.co/tvshows/tv-latest")
    }

    @Test func stopsAtAShortPage() async throws {
        let stub = StubTransport { _ in (200, Data(Self.page.utf8)) }
        let titles = try await MyMovizClient(kind: .movie, transport: stub).latestTitles()
        #expect(titles.count == 3)
        #expect(stub.requests.count == 1, "a page with fewer than 10 titles is the last one")
    }

    @Test func aLaterPageThatFailsKeepsTheFirst() async throws {
        let stub = StubTransport { request in
            request.url?.query == nil ? (200, Data(Self.page(0..<10).utf8)) : (500, Data())
        }
        let titles = try await MyMovizClient(kind: .movie, transport: stub).latestTitles()
        #expect(titles.count == 10)
    }

    @Test func aPageWithNoTitlesIsAFailure() async {
        // When the site changes its layout again, the row keeps what it showed instead of going empty.
        let stub = StubTransport { _ in (200, Data("<html><body>new layout</body></html>".utf8)) }
        await #expect(throws: AppError.self) {
            try await MyMovizClient(kind: .movie, transport: stub).latestTitles()
        }
    }
}
