import AMDBCore
import Foundation

/// What a natural-language request ("a twisty 90s thriller under 2 hours") means as filters. Apple Intelligence fills
/// this in on iPhone and iPad; everything after that is plain TMDB.
public struct AskRequest: Sendable, Equatable {
    public enum Kind: String, Sendable { case movie, tv, any }
    public enum Sort: String, Sendable { case popular, rating, newest }

    public var kind: Kind
    /// TMDB genre names ("Thriller", "Science Fiction", "Sci-Fi & Fantasy", …).
    public var genres: [String]
    /// "scary or funny": one of the genres is enough. Otherwise a title needs them all.
    public var anyGenre = false
    public var withoutGenres: [String] = []
    public var yearFrom: Int?
    public var yearTo: Int?
    public var maxRuntime: Int?
    public var minRuntime: Int?
    public var minRating: Double?
    public var maxRating: Double?
    /// "hidden gem": not many people have voted for it.
    public var maxVotes: Int?
    /// "a movie like Batman": the ways to read what comes after "like", best first.
    public var likeOptions: [LikeOption] = []
    /// Topics ("gore", "time travel"), matched to TMDB keywords.
    public var keywords: [String]
    public var withoutTopics: [String] = []
    /// ISO 639-1 ("ko" for Korean films); several are joined with "|".
    public var language: String?
    /// "not Korean".
    public var withoutLanguages: [String] = []
    public var sort: Sort
    /// Titles Apple Intelligence thinks of; each is looked up on TMDB before it's shown.
    public var titles: [String] = []
    /// Words that weren't understood: tried as topics, then as people.
    public var unread: [String] = []

    public init(kind: Kind = .any, genres: [String] = [], yearFrom: Int? = nil, yearTo: Int? = nil, maxRuntime: Int? = nil,
                minRating: Double? = nil, similarTo: String? = nil, keywords: [String] = [], language: String? = nil,
                sort: Sort = .popular) {
        self.kind = kind; self.genres = genres; self.yearFrom = yearFrom; self.yearTo = yearTo; self.maxRuntime = maxRuntime
        self.minRating = minRating; self.keywords = keywords; self.language = language; self.sort = sort
        if let similarTo { likeOptions = [LikeOption(titles: [similarTo])] }
    }

    /// Kinds to search: both for "any".
    public var kinds: [MediaKind] { kind == .tv ? [.tv] : kind == .movie ? [.movie] : [.movie, .tv] }

    /// How many things it asks for, not counting movie or show.
    var conceptCount: Int {
        let choices: [Bool] = [yearFrom != nil || yearTo != nil, maxRuntime != nil || minRuntime != nil, minRating != nil || maxRating != nil,
                               language != nil, sort == .newest, !likeOptions.isEmpty, !titles.isEmpty]
        return genres.count + keywords.count + withoutGenres.count + withoutTopics.count + withoutLanguages.count + choices.filter { $0 }.count
    }

    /// Everything in the sentence was understood without Apple Intelligence.
    public var isComplete: Bool { unread.isEmpty && conceptCount > 0 }

    /// "Thriller · 1990–1999 · under 2 h · 7+" — shown above the results so you can see how it was understood.
    public var summary: String {
        var parts: [String] = []
        if kind != .any { parts.append(kind == .tv ? "Series" : "Movies") }
        if anyGenre, genres.count > 1 { parts.append(genres.joined(separator: " or ")) } else { parts += genres }
        switch (yearFrom, yearTo) {
        case let (from?, to?): parts.append(from == to ? "\(from)" : "\(from)–\(to)")
        case let (from?, nil): parts.append("since \(from)")
        case let (nil, to?): parts.append("before \(to + 1)")
        default: break
        }
        func length(_ minutes: Int) -> String { minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes) min" }
        if let maxRuntime { parts.append("under \(length(maxRuntime))") }
        if let minRuntime { parts.append("over \(length(minRuntime))") }
        if let minRating { parts.append(String(format: "%g+", minRating)) }
        if let maxRating { parts.append(String(format: "rated under %g", maxRating)) }
        if maxVotes != nil { parts.append("lesser known") }
        if let language {
            parts.append(language.contains("|") ? "Not in English" : Locale(identifier: "en").localizedString(forLanguageCode: language) ?? language)
        }
        parts += keywords.map { "\u{201C}\($0)\u{201D}" }
        parts += (withoutGenres.map { $0.lowercased() } + withoutTopics).map { "no \($0)" }
        parts += withoutLanguages.map { "not \(Locale(identifier: "en").localizedString(forLanguageCode: $0) ?? $0)" }
        return parts.joined(separator: " · ")
    }

    /// Adds what Apple Intelligence understood. What the words said plainly stays: the model only fills the gaps.
    func adding(_ plan: AskRequest, for text: String) -> AskRequest {
        var all = self
        if all.kind == .any { all.kind = plan.kind }
        if all.genres.isEmpty { all.genres = plan.genres }
        if all.yearFrom == nil, all.yearTo == nil { all.yearFrom = plan.yearFrom; all.yearTo = plan.yearTo }
        if all.maxRuntime == nil, all.minRuntime == nil { all.maxRuntime = plan.maxRuntime }
        if all.minRating == nil, all.maxRating == nil { all.minRating = plan.minRating }
        if all.language == nil { all.language = plan.language }
        if all.sort == .popular { all.sort = plan.sort }
        // A title the person never said is the model's guess, not a "like".
        let plain = AskText.plain(text)
        if all.likeOptions.isEmpty {
            all.likeOptions = plan.likeOptions.filter { option in option.titles.allSatisfy { AskText.contains(plain, phrase: AskText.plain($0)) } }
        }
        all.titles = plan.titles
        if !unread.isEmpty {
            all.keywords += plan.keywords.filter { !all.keywords.contains($0) }
            if !plan.keywords.isEmpty || !plan.titles.isEmpty { all.unread = [] }
        }
        return all
    }

    /// The filters TMDB's /discover knows, without topics, for one kind.
    func filters(for kind: MediaKind, genres: [String], littleKnown: Bool = false) -> [String: String] {
        let tv = kind == .tv, dateKey = tv ? "first_air_date" : "primary_release_date"
        // By votes: titles people know. By popularity, this week's unknown releases came first.
        let known = sort == .rating ? (maxVotes != nil ? 100 : genres.isEmpty && keywords.isEmpty && language == nil && !tv ? 2000 : 300) : sort == .newest ? 20 : 50
        var p: [String: String] = [
            "sort_by": sort == .rating ? "vote_average.desc" : sort == .newest ? "\(dateKey).desc" : "vote_count.desc",
            "vote_count.gte": String(littleKnown ? (sort == .rating ? 50 : 5) : known),
        ]
        let ids = genres.compactMap { Self.genreID($0, kind: kind) }
        if !ids.isEmpty { p["with_genres"] = ids.map(String.init).joined(separator: anyGenre ? "|" : ",") }
        let without = withoutGenres.compactMap { Self.genreID($0, kind: kind) }
        if !without.isEmpty { p["without_genres"] = without.map(String.init).joined(separator: ",") }
        if let yearFrom { p["\(dateKey).gte"] = "\(yearFrom)-01-01" }
        if let yearTo { p["\(dateKey).lte"] = "\(yearTo)-12-31" }
        // Episodes are short anyway: "under 2 hours" is about movies, and TMDB has no length for many shows.
        if !tv, let maxRuntime { p["with_runtime.lte"] = String(maxRuntime); p["with_runtime.gte"] = "40" }
        if !tv, let minRuntime { p["with_runtime.gte"] = String(minRuntime) }
        if let minRating { p["vote_average.gte"] = String(format: "%.1f", minRating) }
        if let maxRating { p["vote_average.lte"] = String(format: "%.1f", maxRating) }
        if littleKnown { p["vote_count.lte"] = String(known - 1) } else if let maxVotes { p["vote_count.lte"] = String(tv ? maxVotes / 4 : maxVotes) } // Fewer people vote for shows.
        if let language { p["with_original_language"] = language }
        return p
    }

    /// TMDB genre id for a name, per kind (movie and TV genre lists differ; a few names map across).
    public static func genreID(_ name: String, kind: MediaKind) -> Int? {
        let key = name.lowercased().trimmingCharacters(in: .whitespaces)
        let table = kind == .tv ? tvGenres : movieGenres
        if let id = table[key] { return id }
        // Movie words for TV and back.
        let aliases: [String: String] = kind == .tv
            ? ["science fiction": "sci-fi & fantasy", "fantasy": "sci-fi & fantasy", "sci-fi": "sci-fi & fantasy",
               "action": "action & adventure", "adventure": "action & adventure", "war": "war & politics"]
            : ["sci-fi": "science fiction", "sci-fi & fantasy": "science fiction", "action & adventure": "action",
               "war & politics": "war", "kids": "family", "scary": "horror", "romcom": "romance"]
        return aliases[key].flatMap { table[$0] }
    }

    public static let genreNames = ["Action", "Adventure", "Animation", "Comedy", "Crime", "Documentary", "Drama", "Family",
                                    "Fantasy", "History", "Horror", "Music", "Mystery", "Romance", "Science Fiction",
                                    "Thriller", "War", "Western"]

    static let movieGenres: [String: Int] = [
        "action": 28, "adventure": 12, "animation": 16, "comedy": 35, "crime": 80, "documentary": 99, "drama": 18,
        "family": 10751, "fantasy": 14, "history": 36, "horror": 27, "music": 10402, "mystery": 9648, "romance": 10749,
        "science fiction": 878, "thriller": 53, "war": 10752, "western": 37,
    ]
    static let tvGenres: [String: Int] = [
        "action & adventure": 10759, "animation": 16, "comedy": 35, "crime": 80, "documentary": 99, "drama": 18,
        "family": 10751, "kids": 10762, "mystery": 9648, "reality": 10764, "sci-fi & fantasy": 10765, "war & politics": 10768,
        "western": 37,
    ]
}

/// One way to read what comes after "like": the title (or titles), and what else was said about it ("from the 90s").
public struct LikeOption: Sendable, Equatable {
    public var titles: [String]
    public var rest: String
    public init(titles: [String], rest: String = "") { self.titles = titles; self.rest = rest }
}
