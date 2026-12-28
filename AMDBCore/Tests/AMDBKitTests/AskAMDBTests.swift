import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

@Suite struct AskReaderTests {
    let reader = AskReader(year: 2026)

    @Test(arguments: [
        ("I need a scary and gory movie", ["Horror"], ["gore"]),
        ("scary and comedy", ["Horror", "Comedy"], []),
        ("something funny and romantic", ["Comedy", "Romance"], []),
        ("a mind-bending sci-fi movie", ["Science Fiction"], ["mind-bending"]),
        ("a movie where he relives the same day", [], ["time loop"]),
        ("zombie movies", [], ["zombies"]),
        ("a feel good family movie for tonight please", ["Family"], ["feel-good"]),
        ("WW2 movies based on a true story", [], ["world war ii", "true story"]),
        ("dark comedy", ["Comedy"], ["dark comedy"]),
        ("What's a good heist film?", [], ["heist"]),
    ]) func genresAndTopics(_ text: String, _ genres: [String], _ topics: [String]) {
        let request = reader.read(text)
        #expect(request.genres == genres)
        #expect(request.keywords == topics)
        #expect(request.unread.isEmpty)
        #expect(reader.looksLikeRequest(text))
    }

    @Test func twisty90sThrillerUnderTwoHours() {
        let request = reader.read("a twisty 90s thriller under 2 hours")
        #expect(request.genres == ["Thriller"])
        #expect(request.keywords == ["plot twist"])
        #expect(request.yearFrom == 1990 && request.yearTo == 1999 && request.maxRuntime == 120)
        #expect(request.isComplete)
        #expect(request.summary == "Thriller · 1990–1999 · under 2 h · “plot twist”")
    }

    @Test func years() {
        func years(_ text: String) -> [Int?] { let request = reader.read(text); return [request.yearFrom, request.yearTo] }
        #expect(years("80s or 90s action") == [1980, 1999])
        #expect(years("horror after 2015") == [2016, nil])
        #expect(years("comedies since 2010") == [2010, nil])
        #expect(years("westerns before 1970") == [nil, 1969])
        #expect(years("drama between 1990 and 2005") == [1990, 2005])
        #expect(years("early 2000s comedies") == [2000, 2004])
        #expect(years("horror from the eighties") == [1980, 1989])
        #expect(years("thrillers from this year") == [2026, 2026])
        #expect(years("horror from the last 5 years") == [2021, nil])
        #expect(years("action movies from 1999") == [1999, 1999])
        // Where it's set isn't when it was made.
        #expect(years("horror set in the 80s") == [nil, nil])
        #expect(reader.read("horror set in the 80s").keywords == ["1980s"])
    }

    @Test func lengthAndRating() {
        #expect(reader.read("comedy under 90 minutes").maxRuntime == 90)
        #expect(reader.read("comedy under an hour and a half").maxRuntime == 90)
        #expect(reader.read("comedy under 1 hour 45 minutes").maxRuntime == 105)
        #expect(reader.read("drama over 3 hours").minRuntime == 180)
        #expect(reader.read("horror rated over 7.5").minRating == 7.5)
        #expect(reader.read("best horror movies").sort == .rating)
        #expect(reader.read("underrated thrillers").maxVotes != nil)
    }

    @Test func notAndOr() {
        let request = reader.read("scary but not gory")
        #expect(request.genres == ["Horror"])
        #expect(request.withoutTopics == ["gore"])
        #expect(request.keywords.isEmpty)
        #expect(reader.read("I don't want anything scary, just a comedy").withoutGenres == ["Horror"])
        #expect(reader.read("I don't want anything scary, just a comedy").genres == ["Comedy"])
        #expect(reader.read("scary or funny").anyGenre)
        #expect(!reader.read("scary and funny").anyGenre)
    }

    @Test func kindAndLanguage() {
        #expect(reader.read("korean thriller series").kind == .tv)
        #expect(reader.read("korean thriller series").language == "ko")
        #expect(reader.read("a french movie").kind == .movie)
        #expect(reader.read("movie or show about zombies").kind == .any)
        #expect(reader.read("show me a scary movie").kind == .movie)
    }

    @Test(arguments: [
        ("I need a movie like 11", "11", ""), ("I need a movie like Batman", "batman", ""), ("something similar to Severance", "severance", ""),
        ("I loved Inception", "inception", ""), ("I like Batman", "batman", ""), ("movies like The Notebook please", "the notebook", ""),
        ("shows like the show Dark", "dark", ""), ("like Gone with the Wind", "gone with the wind", ""),
    ]) func like(_ text: String, _ title: String, _ rest: String) {
        #expect(reader.read(text).likeOptions.first == LikeOption(titles: [title], rest: rest))
        #expect(reader.looksLikeRequest(text))
    }

    @Test func likeWithMore() {
        let request = reader.read("a scary movie like Batman but from the 90s")
        #expect(request.genres == ["Horror"] && request.kind == .movie)
        #expect(request.likeOptions.contains(LikeOption(titles: ["batman"], rest: "but from the 90s")))
        #expect(reader.read("something like Alien or The Thing").likeOptions.contains(LikeOption(titles: ["alien", "the thing"])))
    }

    @Test(arguments: ["I'd like a scary movie", "I would like something funny", "I like scary movies", "scary movies I like"])
    func likingIsNotComparing(_ text: String) {
        #expect(reader.read(text).likeOptions.isEmpty)
        #expect(!reader.read(text).genres.isEmpty)
    }

    @Test(arguments: ["Batman", "Dune Part Two", "Tom Hanks", "Ocean's Eleven", "Up", "horror"])
    func titlesAndNamesAreNotRequests(_ text: String) { #expect(!reader.looksLikeRequest(text)) }

    @Test func whatItCannotReadIsLeft() {
        #expect(reader.read("a movie with Tom Hanks").unread == ["tom hanks"])
        #expect(reader.read("a comedy with Will Smith").unread == ["will smith"])
        #expect(!reader.read("a movie with Tom Hanks").isComplete)
    }

    @Test func everyTopicHasKeywords() {
        for topic in ["gore", "horror", "time loop"] { #expect(!AskWords.keywordNames(for: topic).isEmpty) }
        #expect(AskWords.keywordNames(for: "gore").contains("gore"))
        #expect(AskWords.keywordNames(for: "beekeeping") == ["beekeeping"])
    }

    @Test func numbersInTitles() {
        #expect(AskText.variants("11") == ["11", "eleven"])
        #expect(AskText.variants("seven") == ["seven", "7", "se7en"])
        #expect(AskText.variants("rocky 4") == ["rocky 4", "rocky four", "rocky iv"])
        #expect(!AskText.contains("the rabbit", phrase: "it"))
    }
}

@Suite struct AskSearchTests {
    static func keyword(_ id: Int, _ name: String) -> CatalogKeyword { CatalogKeyword(id: id, name: name) }
    static func pageful(_ start: Int, _ name: String, kind: MediaKind = .movie, count: Int = 20) -> [CatalogItem] {
        (0..<count).map { kind == .movie ? movie(start + $0, "\(name) \($0)") : show(start + $0, "\(name) \($0)") }
    }
    private func ask(_ text: String, _ catalog: FakeCatalog) async throws -> (AskSearch, AskSearch.Batch) {
        let search = try await AskSearch.start(AskReader(year: 2026).read(text), catalog: catalog)
        return (search, try await search.next())
    }

    /// "11": TMDB's own first answers are a police series and the news. The movie people know wins.
    @Test func elevenIsOceansEleven() async throws {
        var catalog = FakeCatalog()
        let oceans = movie(161, "Ocean's Eleven", year: 2001)
        catalog.ranked = ["movie:11": [RankedTitle(item: movie(1, "Fahrenheit 9/11"), votes: 1623), RankedTitle(item: movie(2, "11"), votes: 3)],
                          "movie:eleven": [RankedTitle(item: movie(3, "Eleven"), votes: 36), RankedTitle(item: oceans, votes: 13298)],
                          "tv:11": [RankedTitle(item: show(4, "11"), votes: 9)]]
        catalog.recommendationPages = [161: [[RankedTitle(item: movie(10, "Now You See Me"), votes: 17000), RankedTitle(item: movie(11, "Obscure"), votes: 4)]]]
        let (search, first) = try await ask("I need a movie like 11", catalog)
        #expect(search.sources.first?.item == oceans)
        #expect(search.sources.first?.others.map(\.title) == ["Fahrenheit 9/11", "Eleven", "11"])
        #expect(first.exact.map(\.title) == ["Now You See Me"])
    }

    @Test func likeThenFromTheNineties() async throws {
        var catalog = FakeCatalog()
        catalog.discoverAnswer = { _, _ in [] }
        catalog.ranked = ["movie:batman": [RankedTitle(item: movie(1, "Batman Begins"), votes: 23799), RankedTitle(item: movie(2, "Batman", year: 1989), votes: 9063)]]
        catalog.recommendationPages = [2: [[RankedTitle(item: movie(5, "New", year: 2020), votes: 900), RankedTitle(item: movie(6, "Old", year: 1994), votes: 900)]]]
        let (search, first) = try await ask("a movie like Batman from the 90s", catalog)
        #expect(search.sources.first?.item.tmdbID == 2)
        #expect(first.exact.map(\.title) == ["Old"])
        #expect(search.request.yearFrom == 1990)
    }

    @Test func anotherTitleCanBePicked() async throws {
        var catalog = FakeCatalog()
        catalog.discoverAnswer = { _, _ in [] }
        let begins = movie(1, "Batman Begins")
        catalog.ranked = ["movie:batman": [RankedTitle(item: begins, votes: 23799), RankedTitle(item: movie(2, "Batman"), votes: 9063)]]
        catalog.recommendationPages = [1: [[RankedTitle(item: movie(7, "The Prestige"), votes: 900)]]]
        let search = try await AskSearch.start(AskReader().read("a movie like Batman"), catalog: catalog, source: begins)
        #expect(search.sources.first?.item == begins)
        #expect(search.sources.first?.others.map(\.tmdbID) == [2])
        #expect(try await search.next().exact.map(\.title) == ["The Prestige"])
    }

    /// "gory" once took TMDB's first keyword, "góry" (mountains).
    @Test func onlyKeywordsWithThatNameCount() async throws {
        var catalog = FakeCatalog()
        catalog.keywordNames = ["gore": [Self.keyword(367142, "gore fest"), Self.keyword(10292, "gore")], "gory": [Self.keyword(250395, "góry")]]
        #expect(try await AskSearch.keywordIDs("gore", catalog: catalog) == [10292])
        catalog.keywordNames["volcanoes"] = []; catalog.keywordNames["volcanoe"] = []
        #expect(try await AskSearch.keywordIDs("volcanoes", catalog: catalog) == [])
    }

    @Test func scaryAndGoryNeedsBoth() async throws {
        var catalog = FakeCatalog()
        catalog.keywordNames = ["gore": [Self.keyword(10292, "gore")], "splatter": [Self.keyword(344603, "splatter")]]
        catalog.discoverAnswer = { _, query in
            query.parameters["with_genres"] == "27" && query.parameters["with_keywords"] == "10292|344603" && query.parameters["page"] == "1"
                && query.parameters["vote_count.gte"] == "50" ? Self.pageful(1, "Gory") : []
        }
        let (_, first) = try await ask("I need a scary and gory movie", catalog)
        #expect(first.exact.count == 20)
        #expect(first.close.isEmpty)
    }

    @Test func scaryAndComedyNeedsBothGenres() async throws {
        var catalog = FakeCatalog()
        catalog.discoverAnswer = { _, query in query.parameters["with_genres"] == "27,35" && query.parameters["page"] == "1" ? [movie(1, "Shaun of the Dead")] : [] }
        let (_, first) = try await ask("scary and comedy movie", catalog)
        #expect(first.exact.map(\.title) == ["Shaun of the Dead"])
    }

    /// Too much asked for: it once said "Nothing matched". Now what matches most of it follows, marked as close.
    @Test func looserMatchesFollow() async throws {
        var catalog = FakeCatalog()
        catalog.keywordNames = ["boxing": [Self.keyword(209, "boxing")]]
        catalog.discoverAnswer = { _, query in
            guard query.parameters["page"] == "1" else { return [] }
            return query.parameters["with_keywords"] == "209" && query.parameters["with_genres"] == nil ? [movie(1, "Rocky")] : []
        }
        let (_, first) = try await ask("a scary western boxing movie", catalog)
        #expect(first.exact.isEmpty)
        #expect(first.close.map(\.title) == ["Rocky"])
    }

    @Test func moreLoadsUntilTheEnd() async throws {
        var catalog = FakeCatalog()
        catalog.discoverAnswer = { _, query in
            guard query.parameters["vote_count.gte"] == "50" else { return [] }
            switch query.parameters["page"] { case "1": return Self.pageful(1, "A"); case "2": return Self.pageful(101, "B", count: 5); default: return [] }
        }
        let (search, first) = try await ask("horror movies", catalog)
        #expect(first.exact.count == 20)
        #expect(await search.hasMore)
        #expect(try await search.next().exact.count == 5)
        #expect(await !search.hasMore)
        #expect(try await search.next() == AskSearch.Batch())
    }

    /// Shows have no horror genre: the keyword stands in, instead of "mystery" or nothing.
    @Test func scaryShows() async throws {
        var catalog = FakeCatalog()
        catalog.discoverAnswer = { kind, query in kind == .tv && query.parameters["with_keywords"] == "315058" && query.parameters["with_genres"] == "35" ? [show(1, "Wednesday")] : [] }
        let (_, first) = try await ask("a scary and funny series", catalog)
        #expect(first.exact.map(\.title) == ["Wednesday"])
        catalog.discoverAnswer = { _, query in query.parameters["with_keywords"] == "315058" ? [show(1, "Scary")] : query.parameters["with_genres"] == "35" ? [show(2, "Funny")] : [] }
        #expect(try await ask("a scary or funny series", catalog).1.exact.map(\.title) == ["Scary", "Funny"])
    }

    @Test func aPersonsTitles() async throws {
        var catalog = FakeCatalog(multi: ["tom hanks": [CatalogItem(tmdbID: 31, mediaType: .person, title: "Tom Hanks")]])
        catalog.people = [31: PersonDetail(id: 31, name: "Tom Hanks", biography: "", profilePath: nil, department: nil, birthday: nil, placeOfBirth: nil,
                                           credits: [movie(2, "Big"), show(3, "Bosom Buddies")], knownFor: [movie(1, "Forrest Gump")])]
        let (_, first) = try await ask("a movie with Tom Hanks", catalog)
        #expect(first.exact.map(\.title) == ["Forrest Gump", "Big"])
    }

    @Test func wordsNothingMatchesAreNamed() async throws {
        var catalog = FakeCatalog()
        catalog.discoverAnswer = { _, query in query.parameters["with_genres"] == "35" ? [movie(1, "Funny")] : [] }
        let (search, first) = try await ask("a comedy about xylotomy", catalog)
        #expect(search.ignored == ["xylotomy"])
        #expect(first.exact.map(\.title) == ["Funny"])
    }

    /// The model's titles come first, but only ones TMDB has and that fit.
    @Test func suggestedTitlesAreChecked() async throws {
        var catalog = FakeCatalog()
        catalog.discoverAnswer = { _, _ in [] }
        catalog.ranked = ["movie:groundhog day": [RankedTitle(item: movie(137, "Groundhog Day", year: 1993), votes: 8000)],
                          "movie:palm springs": [RankedTitle(item: movie(9, "Palm Springs", year: 2020), votes: 3000)]]
        var plan = AskRequest(kind: .movie)
        plan.titles = ["Groundhog Day", "The Invented Movie", "Palm Springs"]
        plan.yearTo = 1999
        let request = AskReader().read("the one where he wakes up over again").adding(plan, for: "the one where he wakes up over again")
        let first = try await AskSearch.start(request, catalog: catalog).next()
        #expect(first.exact.map(\.title) == ["Groundhog Day"])
    }

    @Test func theModelOnlyFillsGaps() {
        let text = "a scary movie my cousin mentioned"
        let read = AskReader().read(text)
        let merged = read.adding(AskRequest(kind: .tv, genres: ["Drama"], similarTo: "Hereditary", keywords: ["cousin"]), for: text)
        #expect(merged.kind == .movie && merged.genres == ["Horror"])
        #expect(merged.likeOptions.isEmpty)
        #expect(merged.unread.isEmpty)
    }

    /// TMDB unreachable once said "Nothing matched".
    @Test func noConnectionIsAnError() async {
        var catalog = FakeCatalog()
        catalog.failAll = true
        await #expect(throws: AppError.self) { _ = try await self.ask("horror movies", catalog) }
        await #expect(throws: AppError.self) { _ = try await self.ask("a movie like Batman", catalog) }
    }
}

@MainActor @Suite struct AskModelTests {
    private func search(_ catalog: FakeCatalog) -> SearchModel {
        SearchModel(catalog: catalog, store: LocalStore(fileURL: nil), debounce: .zero, askDelay: .zero)
    }

    @Test func aSentenceIsAnsweredWhileTyping() async throws {
        var catalog = FakeCatalog()
        catalog.discoverAnswer = { _, query in query.parameters["with_genres"] == "27,35" ? [movie(1, "Gremlins")] : [] }
        let search = search(catalog)
        search.query = "scary and comedy"
        try await waitUntil { !search.ask.exact.isEmpty }
        #expect(search.ask.summary == "Horror · Comedy")
        search.query = "scary"
        #expect(!search.ask.isActive)
        #expect(search.ask.exact.isEmpty)
    }

    @Test func aTitleStaysATitle() async throws {
        let search = search(FakeCatalog(multi: ["scary movie": [movie(4247, "Scary Movie")], "something bor": [movie(2, "Something Borrowed")],
                                                 "dark knight": [movie(3, "The Dark Knight")]]))
        for text in ["scary movie", "something bor", "dark knight"] {
            search.query = text
            try await waitUntil { !search.isSearching && !search.results.isEmpty }
            try await Task.sleep(for: .milliseconds(30))
            #expect(!search.ask.isActive)
            await search.submit()
            #expect(!search.ask.isActive)
        }
        // Unless it's asked for.
        search.query = "scary movie"
        await search.submit(asking: true)
        #expect(search.ask.isActive)
    }

    @Test func theModelIsAskedOnlyForWhatWordsDoNotSay() async throws {
        var catalog = FakeCatalog()
        catalog.discoverAnswer = { _, _ in [] }
        let search = search(catalog)
        let asked = Counter()
        search.ask.planner = { _ in await asked.add(); return AskRequest(keywords: ["memory"]) }
        search.query = "scary and comedy"
        await search.submit()
        #expect(await asked.count == 0)
        search.query = "a movie about a man who forgets everything"
        await search.submit()
        #expect(await asked.count == 1)
    }

    @Test func aModelThatFailsStillLeavesTheWords() async throws {
        var catalog = FakeCatalog()
        catalog.discoverAnswer = { _, query in query.parameters["with_genres"] == "27" ? [movie(1, "Hereditary")] : [] }
        let search = search(catalog)
        search.ask.planner = { _ in throw AppError.transport("model") }
        search.query = "a scary movie about xylotomy"
        await search.submit()
        #expect(search.ask.exact.map(\.title) == ["Hereditary"])
        #expect(search.ask.plannerError != nil)
    }

    @Test func noConnectionThenTryAgain() async throws {
        var catalog = FakeCatalog()
        let outage = FakeCatalog.Outage()
        catalog.outage = outage
        catalog.discoverAnswer = { _, _ in [movie(1, "Alien")] }
        let model = AskModel(catalog: catalog)
        await model.ask("horror movies", usingPlanner: false)
        #expect(model.error == .transport("offline") && !model.isAsking)
        outage.isOn = false
        await model.retry()
        #expect(model.error == nil && model.exact.map(\.title) == ["Alien"])
    }

    @Test func aPersonIsNamedAndNothingIsLeftToAsk() async throws {
        var catalog = FakeCatalog(multi: ["will smith": [CatalogItem(tmdbID: 2888, mediaType: .person, title: "Will Smith")]])
        catalog.people = [2888: PersonDetail(id: 2888, name: "Will Smith", biography: "", profilePath: nil, department: nil, birthday: nil, placeOfBirth: nil,
                                             credits: [], knownFor: [movie(607, "Men in Black")])]
        let model = AskModel(catalog: catalog)
        model.planner = { _ in AskRequest() }
        await model.ask("comedy with Will Smith", usingPlanner: false)
        #expect(model.summary == "Comedy · Will Smith")
        #expect(!model.couldAskMore)
        await model.ask("comedy about xylotomy", usingPlanner: false)
        #expect(model.couldAskMore)
    }

    @Test func aLanguageIsLeftOut() async throws {
        var catalog = FakeCatalog()
        catalog.discoverAnswer = { _, _ in [CatalogItem(tmdbID: 1, mediaType: .movie, title: "Oldboy", language: "ko"),
                                            CatalogItem(tmdbID: 2, mediaType: .movie, title: "Memento", language: "en")] }
        let model = AskModel(catalog: catalog)
        await model.ask("a thriller movie but not korean", usingPlanner: false)
        #expect(model.titles.map(\.title) == ["Memento"])
        #expect(model.summary == "Movies · Thriller · not Korean")
    }

    @Test func aLongDayIsNotALongMovie() {
        let request = AskReader(year: 2026).read("something light and funny after a long day")
        #expect(request.minRuntime == nil && request.unread.isEmpty)
        #expect(request.genres == ["Comedy"] && request.keywords == ["feel-good"])
        #expect(AskReader(year: 2026).read("a long movie").minRuntime == 150)
    }

    @Test func theOneWhereIsARequest() {
        #expect(AskReader(year: 2026).looksLikeRequest("the one where they steal dreams"))
    }

    @Test func sadMoviesAreDramas() {
        let request = AskReader(year: 2026).read("sad movies that make you cry")
        #expect(request.genres == ["Drama"] && request.keywords == ["sad"])
    }

    private actor Counter { var count = 0; func add() { count += 1 } }
}
