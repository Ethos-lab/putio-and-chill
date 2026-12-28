import AMDBCore
import Foundation

/// Runs a request against TMDB, a page at a time: first what matches all of it, then, when that runs out, what matches most.
public actor AskSearch {
    /// A title that was compared to, and the others the words could have meant.
    public struct Source: Sendable, Equatable {
        public let item: CatalogItem
        public let others: [CatalogItem]
    }

    public struct Batch: Sendable, Equatable {
        /// Match everything that was asked.
        public var exact: [CatalogItem] = []
        /// Match most of it.
        public var close: [CatalogItem] = []
    }

    public nonisolated let request: AskRequest
    public nonisolated let sources: [Source]
    /// Words nothing on TMDB matched.
    public nonisolated let ignored: [String]
    /// The people, and the words in titles, that were found.
    public nonisolated let named: [String]
    /// Every word was made sense of.
    public nonisolated let isUnderstood: Bool

    /// How it was understood, people included.
    public nonisolated var summary: String { ([request.summary] + named).filter { !$0.isEmpty }.joined(separator: " · ") }

    /// A page's titles that fit, and whether it was the last page.
    private struct Page { let items: [CatalogItem]; let isLast: Bool }
    private typealias Fetch = @Sendable (_ page: Int) async throws -> Page
    private struct Query { let fetch: Fetch; var page = 1; var isDone = false }
    private struct Stage { var queries: [Query]; let isExact: Bool }

    private var stages: [Stage]
    private var seen: Set<String>
    public var hasMore: Bool { !stages.isEmpty }

    /// How many new titles one `next()` tries to bring, how many rounds of pages it may take for them, and for the first one.
    private static let wanted = 18, rounds = 6, roundsForAny = 24

    private init(request: AskRequest, sources: [Source], ignored: [String], named: [String], isUnderstood: Bool, stages: [Stage], seen: Set<String>) {
        self.request = request; self.sources = sources; self.ignored = ignored; self.named = named; self.isUnderstood = isUnderstood; self.stages = stages; self.seen = seen
    }

    // MARK: Paging

    /// The next titles. Throws only when TMDB couldn't be reached and there's nothing to show; the same page is then asked again.
    public func next() async throws -> Batch {
        var batch = Batch()
        var round = 0
        while !stages.isEmpty, batch.exact.count + batch.close.count < Self.wanted,
              round < (batch == Batch() ? Self.roundsForAny : Self.rounds) {
            round += 1
            let running = stages[0].queries.enumerated().filter { !$0.element.isDone }
            guard !running.isEmpty else { stages.removeFirst(); continue }
            let pages = await withTaskGroup(of: (Int, Result<Page, any Error>).self) { group in
                for (index, query) in running {
                    group.addTask { do { return (index, .success(try await query.fetch(query.page))) } catch { return (index, .failure(error)) } }
                }
                var pages: [Int: Result<Page, any Error>] = [:]
                for await (index, result) in group { pages[index] = result }
                return pages
            }
            try Task.checkCancellation()
            var lists: [[CatalogItem]] = [], failure: (any Error)?
            for (index, _) in running {
                switch pages[index] {
                case .success(let page)?:
                    stages[0].queries[index].page += 1
                    if page.isLast { stages[0].queries[index].isDone = true }
                    lists.append(page.items)
                case .failure(let error)?: failure = error
                case nil: break
                }
            }
            // Movies and shows take turns.
            let new = Self.alternate(lists).filter { seen.insert($0.id).inserted }
            if stages[0].isExact { batch.exact += new } else { batch.close += new }
            if let failure {
                if batch == Batch() { throw failure }
                break
            }
            if stages[0].queries.allSatisfy(\.isDone) { stages.removeFirst() }
        }
        return batch
    }

    static func alternate(_ lists: [[CatalogItem]]) -> [CatalogItem] {
        (0..<(lists.map(\.count).max() ?? 0)).flatMap { row in lists.compactMap { $0.indices.contains(row) ? $0[row] : nil } }
    }

    // MARK: Planning

    /// Looks up the titles, topics and people in the request, and plans what to ask TMDB. `source` replaces the title it
    /// would pick ("not that Batman").
    public static func start(_ asked: AskRequest, catalog: any CatalogService, source chosen: CatalogItem? = nil,
                             reader: AskReader = AskReader()) async throws -> AskSearch {
        var request = asked
        var sources: [Source] = [], ignored: [String] = []
        if !asked.likeOptions.isEmpty {
            if let found = try await resolve(asked.likeOptions, kind: asked.kind, catalog: catalog) {
                sources = found.sources
                if let chosen, let first = sources.first {
                    sources[0] = Source(item: chosen, others: ([first.item] + first.others).filter { $0.id != chosen.id })
                }
                request = request.combined(with: reader.read(found.option.rest))
            } else {
                // Not a title: read it as ordinary words.
                let words = asked.likeOptions[0]
                request = request.combined(with: reader.read((words.titles.joined(separator: " and ") + " " + words.rest)))
            }
            request.likeOptions = []
        }

        // Words that weren't understood: a topic, else a person, else ignored.
        var topics: [[Int]] = []
        var people: [PersonDetail] = []
        var titled: [CatalogItem] = []
        var named: [String] = [], isUnderstood = true
        for topic in request.keywords.prefix(4) {
            let ids = try await keywordIDs(topic, catalog: catalog)
            if ids.isEmpty { ignored.append(topic) } else { topics.append(ids) }
        }
        for phrase in request.unread.prefix(4) {
            if let found = try await person(phrase, catalog: catalog) { people.append(found); named.append(found.name); continue }
            let ids = try await keywordIDs(phrase, catalog: catalog)
            if !ids.isEmpty { topics.append(ids); request.keywords.append(phrase); continue }
            if phrase.contains(" ") {
                // "steal dreams": each word that is a topic.
                isUnderstood = false
                var words: [String] = []
                for word in phrase.split(separator: " ").prefix(4).map(String.init) {
                    let ids = try await keywordIDs(word, catalog: catalog)
                    if !ids.isEmpty { topics.append(ids); words.append(word) }
                }
                request.keywords += words
                if !words.isEmpty { continue }
            }
            // "batman movies": titles with the word in them.
            let found = try await titles(phrase, request: request, catalog: catalog)
            if found.isEmpty { ignored.append(phrase) } else { titled += found; named.append("\u{201C}\(phrase)\u{201D}") }
        }
        request.keywords.removeAll { ignored.contains($0) }
        var without: [Int] = []
        for topic in request.withoutTopics { without += try await keywordIDs(topic, catalog: catalog) }

        // "I'm bored", "something to watch": good titles people know.
        if request == AskRequest(kind: request.kind), sources.isEmpty { request.minRating = 7.5 }
        let plan = Plan(request: request, catalog: catalog, topics: topics, without: without)
        var stages: [Stage] = []
        if !request.titles.isEmpty { stages.append(plan.suggested()) }
        if !titled.isEmpty { let titled = titled; stages.append(Stage(queries: [Query { _ in Page(items: titled, isLast: true) }], isExact: true)) }
        if !sources.isEmpty { stages += try await plan.like(sources.map(\.item)) }
        else if !people.isEmpty { stages += plan.people(people) }
        else if request.conceptCount > 0 { stages += plan.filtered() }
        return AskSearch(request: request, sources: sources, ignored: ignored, named: named, isUnderstood: isUnderstood && ignored.isEmpty, stages: stages, seen: Set(sources.map(\.item.id)))
    }

    /// The TMDB keywords a topic stands for: only ones with exactly that name (or its singular). "gory" once found "góry",
    /// Polish for mountains.
    static func keywordIDs(_ topic: String, catalog: any CatalogService) async throws -> [Int] {
        var ids: [Int] = []
        let names = AskWords.keywordNames(for: topic)
        try await withThrowingTaskGroup(of: (Int, Int?).self) { group in
            for (order, name) in names.enumerated() {
                group.addTask {
                    let plain = AskText.plain(name)
                    let singular = plain.hasSuffix("ies") ? String(plain.dropLast(3)) + "y" : plain.hasSuffix("s") ? String(plain.dropLast()) : plain
                    for wanted in names.count == 1 && singular != plain ? [plain, singular] : [plain] {
                        // The accents count: "góry" isn't "gory".
                        if let match = try await catalog.keywords(matching: wanted).first(where: { AskText.plain($0.name) == wanted && $0.name.allSatisfy(\.isASCII) }) {
                            return (order, match.id)
                        }
                    }
                    return (order, nil)
                }
            }
            var found: [(Int, Int)] = []
            for try await (order, id) in group { if let id { found.append((order, id)) } }
            ids = found.sorted { $0.0 < $1.0 }.map(\.1)
        }
        return ids
    }

    private static func person(_ name: String, catalog: any CatalogService) async throws -> PersonDetail? {
        guard let first = try await catalog.searchMulti(name).first(where: { $0.mediaType == .person }) else { return nil }
        let plain = AskText.plain(first.title)
        // The whole name, or the last name of someone well known.
        guard plain == name || (!name.contains(" ") && plain.hasSuffix(" " + name) && first.knownFor.count >= 3) else { return nil }
        return try await catalog.person(id: first.tmdbID)
    }

    /// Titles with these words in them, best known first.
    private static func titles(_ phrase: String, request: AskRequest, catalog: any CatalogService) async throws -> [CatalogItem] {
        var found: [RankedTitle] = []
        for kind in request.kinds {
            for name in AskText.variants(phrase) {
                found += try await catalog.rankedTitles(kind, matching: name).filter {
                    $0.votes >= 20 && request.fits($0.item) && AskText.contains(AskText.plain($0.item.title), phrase: name)
                }
            }
        }
        return found.sorted { $0.votes > $1.votes }.map(\.item)
    }

    /// The first option whose titles TMDB has.
    private static func resolve(_ options: [LikeOption], kind: AskRequest.Kind, catalog: any CatalogService) async throws -> (option: LikeOption, sources: [Source])? {
        for option in options {
            var sources: [Source] = []
            for title in option.titles {
                guard let source = try await self.source(title, kind: kind, catalog: catalog) else { break }
                sources.append(source)
            }
            if sources.count == option.titles.count { return (option, sources) }
        }
        return nil
    }

    /// The best known title with these words in it. "11" finds Ocean's Eleven rather than a news programme called 11.
    static func source(_ title: String, kind: AskRequest.Kind, catalog: any CatalogService) async throws -> Source? {
        let whole = AskText.plain(title)
        var readings: [(phrase: String, year: Int?)] = [(whole, nil)]
        let words = whole.split(separator: " ")
        if words.count > 1, let year = words.last.flatMap({ Int($0) }), (1900...2100).contains(year) { readings.append((words.dropLast().joined(separator: " "), year)) }
        for reading in readings {
            // The kind asked for first; "a movie like Severance" still compares to the show.
            for kinds in kind == .any ? [[MediaKind.movie, .tv]] : kind == .movie ? [[.movie], [.tv]] : [[.tv], [.movie]] {
                var scores: [CatalogItem: Int] = [:]
                for phrase in AskText.variants(reading.phrase) {
                    for kind in kinds {
                        for found in try await catalog.rankedTitles(kind, matching: phrase) {
                            if let year = reading.year, abs((found.item.year ?? 0) - year) > 1 { continue }
                            let name = AskText.plain(found.item.title)
                            guard AskText.contains(name, phrase: phrase), found.votes >= 20 || name == phrase else { continue }
                            // Fewer people vote for shows.
                            let known = max(found.votes, 1) * (kind == .tv ? 2 : 1)
                            scores[found.item] = max(scores[found.item] ?? 0, known * (name == phrase ? 5 : name == "the " + phrase ? 4 : 1))
                        }
                    }
                }
                let ranked = scores.sorted { ($0.value, $1.key.id) > ($1.value, $0.key.id) }.map(\.key)
                if let best = ranked.first { return Source(item: best, others: Array(ranked.dropFirst().prefix(5))) }
            }
        }
        return nil
    }

    // MARK: Stages

    private struct Plan {
        let request: AskRequest
        let catalog: any CatalogService
        let topics: [[Int]]
        let without: [Int]

        /// Titles the model named, looked up on TMDB; made-up ones and ones that don't fit are dropped.
        func suggested() -> Stage {
            let request = request, catalog = catalog
            return Stage(queries: [Query { _ in
                let items = await withTaskGroup(of: (Int, CatalogItem?).self) { group in
                    for (order, title) in request.titles.prefix(12).enumerated() {
                        group.addTask {
                            let plain = AskText.plain(title)
                            var best: RankedTitle?
                            for kind in request.kinds {
                                for found in (try? await catalog.rankedTitles(kind, matching: title)) ?? []
                                where AskText.plain(found.item.title) == plain && request.fits(found.item) && found.votes > best?.votes ?? -1 { best = found }
                            }
                            return (order, best?.item)
                        }
                    }
                    var found: [(Int, CatalogItem)] = []
                    for await (order, item) in group { if let item { found.append((order, item)) } }
                    return found.sorted { $0.0 < $1.0 }.map(\.1)
                }
                return Page(items: items, isLast: true)
            }], isExact: true)
        }

        /// Recommendations of the titles, then titles of the same genres and topics.
        func like(_ items: [CatalogItem]) async throws -> [Stage] {
            let request = request, catalog = catalog
            var stages: [Stage] = []
            // Recommendations can't be filtered by topic or length: those go to the search below.
            if topics.isEmpty, request.kind == .tv || (request.maxRuntime == nil && request.minRuntime == nil), request.withoutTopics.isEmpty {
                let queries = items.filter { item in request.kinds.contains(item.mediaType) }.map { item in
                    Query { page in
                        let found = try await catalog.rankedRecommendations(item.mediaType, id: item.tmdbID, page: page)
                        // TMDB's lists have obscure titles in between.
                        let known = found.filter { $0.votes >= 100 } + (page == 1 ? found.filter { (20..<100).contains($0.votes) } : [])
                        return Page(items: known.map(\.item).filter { request.fits($0) }, isLast: found.isEmpty || page == 15)
                    }
                }
                if !queries.isEmpty { stages.append(Stage(queries: queries, isExact: true)) }
            }
            var queries: [Query] = []
            for item in items {
                let detail = try? await catalog.detail(item.mediaType, id: item.tmdbID)
                let keywords = ((try? await catalog.keywords(of: item.mediaType, id: item.tmdbID)) ?? []).map(\.id)
                let genres = request.genres.isEmpty ? Array((detail?.genres ?? []).prefix(2)) : request.genres
                guard !keywords.isEmpty || !genres.isEmpty else { continue }
                for kind in request.kinds {
                    queries += discover(kind, genres: genres, topics: topics.isEmpty ? (keywords.isEmpty ? [] : [keywords]) : topics)
                }
            }
            if !queries.isEmpty { stages.append(Stage(queries: queries, isExact: true)) }
            // "like Batman but gory", when nothing gory is like Batman.
            if request.conceptCount > 0 { stages += filtered().map { Stage(queries: $0.queries, isExact: false) } }
            return stages
        }

        /// What they were in, or made, best known first.
        func people(_ people: [PersonDetail]) -> [Stage] {
            let request = request
            let queries = people.map { person in
                Query { _ in
                    var seen = Set<String>()
                    return Page(items: (person.knownFor + person.credits).filter { seen.insert($0.id).inserted && request.fits($0) }, isLast: true)
                }
            }
            return [Stage(queries: queries, isExact: true)] + (request.conceptCount > 0 ? filtered().map { Stage(queries: $0.queries, isExact: false) } : [])
        }

        /// Everything asked for, then less and less of it.
        func filtered() -> [Stage] {
            var stages: [Stage] = []
            func add(genres: [String], topics: [[Int]], exact: Bool = false, _ request: AskRequest? = nil, littleKnown: Bool = false) {
                let plan = Plan(request: request ?? self.request, catalog: catalog, topics: topics, without: without)
                let queries = plan.request.kinds.flatMap { plan.discover($0, genres: genres, topics: topics, littleKnown: littleKnown) }
                if !queries.isEmpty { stages.append(Stage(queries: queries, isExact: exact)) }
            }
            let genres = request.genres
            add(genres: genres, topics: topics, exact: true)
            if request.sort != .newest { add(genres: genres, topics: topics, exact: true, littleKnown: true) }
            if topics.count > 1 { for topic in topics { add(genres: genres, topics: [topic]) } }
            if !topics.isEmpty, !genres.isEmpty { add(genres: [], topics: topics); add(genres: genres, topics: []) }
            if genres.count > 2, !request.anyGenre { for index in genres.indices { var fewer = genres; fewer.remove(at: index); add(genres: fewer, topics: topics) } }
            var relaxed = request
            relaxed.minRating = nil; relaxed.maxRating = nil; relaxed.maxRuntime = nil; relaxed.minRuntime = nil; relaxed.maxVotes = nil
            if relaxed != request, !genres.isEmpty || !topics.isEmpty { add(genres: genres, topics: topics, relaxed) }
            return stages
        }

        /// TMDB takes "all of" or "any of" keywords, not both: several topics become one question per combination.
        func discover(_ kind: MediaKind, genres: [String], topics: [[Int]], littleKnown: Bool = false) -> [Query] {
            // "scary or funny" for shows: horror is a keyword there and comedy a genre, so each gets its own question.
            if request.anyGenre, genres.count > 1, genres.contains(where: { AskRequest.genreID($0, kind: kind) == nil }) {
                return genres.flatMap { discover(kind, genres: [$0], topics: topics, littleKnown: littleKnown) }
            }
            var parameters = request.filters(for: kind, genres: genres, littleKnown: littleKnown)
            var topics = topics
            // Shows have no horror, thriller or romance genre on TMDB: a keyword stands in.
            for genre in genres where AskRequest.genreID(genre, kind: kind) == nil {
                guard let id = AskRequest.showKeywords[genre.lowercased()] else { continue }
                topics.append([id])
            }
            var without = without
            for genre in request.withoutGenres where AskRequest.genreID(genre, kind: kind) == nil {
                if let id = AskRequest.showKeywords[genre.lowercased()] { without.append(id) }
            }
            if !without.isEmpty { parameters["without_keywords"] = without.map(String.init).joined(separator: ",") }
            var combinations: [String] = topics.isEmpty ? [""] : topics.count == 1 ? [topics[0].map(String.init).joined(separator: "|")] : [""]
            if topics.count > 1 {
                for topic in topics {
                    combinations = combinations.flatMap { before in topic.prefix(3).map { before.isEmpty ? String($0) : "\(before),\($0)" } }
                }
                combinations = Array(combinations.prefix(9))
            }
            let catalog = catalog, unwanted = request.withoutLanguages
            return combinations.map { keywords in
                var all = parameters
                if !keywords.isEmpty { all["with_keywords"] = keywords }
                let filters = all
                return Query { page in
                    var paged = filters
                    paged["page"] = String(page)
                    let items = try await catalog.discover(kind, query: DiscoverQuery(paged))
                    // TMDB can't leave a language out. Its pages have 20, and there are at most 500.
                    return Page(items: items.filter { !unwanted.contains($0.language ?? "") }, isLast: items.count < 20 || page == 500)
                }
            }
        }
    }
}

extension AskRequest {
    /// TMDB keywords for the genres shows don't have.
    static let showKeywords = ["horror": 315058, "thriller": 316362, "romance": 9840, "history": 282633, "music": 283297]

    /// What a listed title can be checked for: kind, genres, year and rating.
    func fits(_ item: CatalogItem) -> Bool {
        guard kinds.contains(item.mediaType) else { return false }
        if let yearFrom, (item.year ?? yearFrom) < yearFrom { return false }
        if let yearTo, (item.year ?? yearTo) > yearTo { return false }
        if let minRating, (item.voteAverage ?? minRating) < minRating { return false }
        if let maxRating, (item.voteAverage ?? maxRating) > maxRating { return false }
        if let language, let spoken = item.language, !language.split(separator: "|").contains(Substring(spoken)) { return false }
        if withoutLanguages.contains(item.language ?? "") { return false }
        guard !item.genreIDs.isEmpty else { return true }
        let ids = genres.compactMap { Self.genreID($0, kind: item.mediaType) }
        if !ids.isEmpty, !(anyGenre ? ids.contains(where: item.genreIDs.contains) : ids.allSatisfy(item.genreIDs.contains)) { return false }
        return !withoutGenres.compactMap { Self.genreID($0, kind: item.mediaType) }.contains(where: item.genreIDs.contains)
    }

    /// What was said before and after the title, together.
    func combined(with other: AskRequest) -> AskRequest {
        var all = self
        if all.kind == .any { all.kind = other.kind }
        for genre in other.genres where !all.genres.contains(genre) { all.genres.append(genre) }
        for topic in other.keywords where !all.keywords.contains(topic) { all.keywords.append(topic) }
        all.withoutGenres += other.withoutGenres
        all.withoutTopics += other.withoutTopics
        all.withoutLanguages += other.withoutLanguages
        all.anyGenre = all.anyGenre || other.anyGenre
        all.yearFrom = all.yearFrom ?? other.yearFrom; all.yearTo = all.yearTo ?? other.yearTo
        all.maxRuntime = all.maxRuntime ?? other.maxRuntime; all.minRuntime = all.minRuntime ?? other.minRuntime
        all.minRating = all.minRating ?? other.minRating; all.maxRating = all.maxRating ?? other.maxRating
        all.maxVotes = all.maxVotes ?? other.maxVotes
        all.language = all.language ?? other.language
        if all.sort == .popular { all.sort = other.sort }
        all.unread += other.unread
        return all
    }
}
