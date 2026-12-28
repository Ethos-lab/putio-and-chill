import AMDBCore
import Foundation

/// Plain text for comparing titles and reading requests: lower case, no accents or punctuation.
public enum AskText {
    /// "Ocean's Eleven (2001)".
    public static func name(_ item: CatalogItem) -> String { item.year.map { "\(item.title) (\($0))" } ?? item.title }

    /// "Like Alien (1979) and The Thing (1982)".
    public static func comparison(_ sources: [AskSearch.Source]) -> String { "Like " + sources.map { name($0.item) }.formatted(.list(type: .and)) }

    /// Says which words weren't used.
    public static func ignored(_ words: [String]) -> String? {
        words.isEmpty ? nil : "Couldn't use " + words.map { "\u{201C}\($0)\u{201D}" }.formatted(.list(type: .and))
    }

    static func plain(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US")).lowercased()
            .replacingOccurrences(of: "&", with: " and ")
        var out = ""
        for character in folded {
            if character.isLetter || character.isNumber { out.append(character) }
            else if character == "'" || character == "\u{2019}" || character == "\u{2018}" { continue }
            else { out.append(" ") }
        }
        return out.split(separator: " ").joined(separator: " ")
    }

    /// Whole words only: "it" isn't in "Rabbit".
    static func contains(_ text: String, phrase: String) -> Bool { !phrase.isEmpty && " \(text) ".contains(" \(phrase) ") }

    static let numbers = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
                          "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"]
    private static let roman = [2: "ii", 3: "iii", 4: "iv", 5: "v", 6: "vi", 7: "vii", 8: "viii", 9: "ix", 10: "x"]

    /// The ways a title with a number in it may be written, as typed first: "11" is also "eleven", "rocky 4" is also "rocky iv".
    static func variants(_ phrase: String) -> [String] {
        let words = phrase.split(separator: " ").map(String.init)
        var found = [phrase]
        func add(_ words: [String]) { let text = words.joined(separator: " "); if !found.contains(text) { found.append(text) } }
        add(words.map { word in Int(word).flatMap { numbers.indices.contains($0) ? numbers[$0] : nil } ?? word })
        add(words.map { word in numbers.firstIndex(of: word).map(String.init) ?? word })
        if words.count > 1, let last = words.last.flatMap({ Int($0) }), let numeral = roman[last] { add(words.dropLast() + [numeral]) }
        if words == ["7"] || words == ["seven"] { add(["se7en"]) }
        return found
    }
}

/// Reads a request in plain words ("a scary and gory movie", "something like Batman from the 90s") without any AI, so it
/// works on every device. What it can't read is left in `AskRequest.unread`.
public struct AskReader: Sendable {
    let year: Int

    public init(year: Int = Calendar(identifier: .gregorian).component(.year, from: Date())) { self.year = year }

    // MARK: Is it a request?

    /// Whether the text asks for something to watch, rather than being (part of) a title.
    public func looksLikeRequest(_ text: String) -> Bool {
        let plain = AskText.plain(text)
        guard plain.contains(" ") else { return false }
        if like(in: plain) != nil { return true }
        let request = read(text)
        let concepts = request.conceptCount
        let named = plain.split(separator: " ").contains { AskWords.kindNouns.contains(String($0)) }
        if Self.openings.contains(where: { (plain + " ").hasPrefix($0 + " ") }), plain.contains("watch") || plain.contains("bored") || concepts > 0 || !request.unread.isEmpty { return true }
        if named, concepts > 0 || !request.unread.isEmpty { return true }
        // "leonardo dicaprio thriller"
        if plain.split(separator: " ").count >= 3, !request.genres.isEmpty, request.unread.count <= 1 { return true }
        return request.unread.isEmpty && concepts >= 2
    }

    /// Whether the words themselves ask ("scary movies", "find me…"). "Dark knight" doesn't, though both words are topics.
    func asksOutright(_ text: String) -> Bool {
        let plain = AskText.plain(text)
        return plain.split(separator: " ").contains { AskWords.kindNouns.contains(String($0)) } || Self.openings.contains { (plain + " ").hasPrefix($0 + " ") }
            || like(in: plain) != nil
    }

    private static let openings = ["i need", "i want", "i wanna", "i am looking for", "im looking for", "i am in the mood for", "im in the mood for",
                                   "i feel like", "id like", "i would like", "find me", "find", "show me", "give me", "get me", "looking for",
                                   "in the mood for", "recommend", "suggest", "something", "anything", "what should i watch", "can you",
                                   "could you", "we want", "we need", "lets watch", "any good", "im bored", "i am bored", "the one where", "the one with", "the one about", "one where",
                                   "that one where", "that one with", "a story about", "story about"]

    // MARK: Reading

    public func read(_ text: String) -> AskRequest {
        let plain = AskText.plain(text)
        if let like = like(in: plain) {
            var request = readWords(like.head)
            request.likeOptions = Self.options(for: like.tail)
            return request
        }
        return readWords(plain)
    }

    /// "a movie like X", "similar to X", "I loved X": what comes before, and X with anything said after it.
    func like(in plain: String) -> (head: String, tail: String)? {
        let phrases = #"\b(?:similar to|reminds me of|reminiscent of|in the style of|in the vein of|along the lines of|same (?:vibes?|feel|feeling|style|mood) as|(?:for )?fans? of|if (?:i|you|we) (?:like|liked|love|loved|enjoyed)|(?:i|we) (?:really |just |absolutely )?(?:liked|loved|enjoyed)) (.+)$"#
        if let regex = try? NSRegularExpression(pattern: phrases),
           let match = regex.firstMatch(in: plain, range: NSRange(plain.startIndex..., in: plain)),
           let whole = Range(match.range, in: plain), let tail = Range(match.range(at: 1), in: plain) {
            return (String(plain[..<whole.lowerBound]).trimmingCharacters(in: .whitespaces), String(plain[tail]))
        }
        // "scarier than Hereditary"
        if let regex = try? NSRegularExpression(pattern: #"\b(?:[a-z]+er|(?:more|less|as) [a-z]+) (?:than|as) (?:the (?:movie|film|show) )?(?!\d+ (?:hour|minute|min))(.+)$"#),
           let match = regex.firstMatch(in: plain, range: NSRange(plain.startIndex..., in: plain)), let tail = Range(match.range(at: 1), in: plain) {
            let head = plain[..<tail.lowerBound].replacingOccurrences(of: #" (?:than|as) (?:the (?:movie|film|show) )?$"#, with: "", options: .regularExpression)
            let title = String(plain[tail])
            // "shorter than two hours", "newer than 2010", "older than me": not titles.
            if !["shorter", "longer", "newer", "older", "higher", "better", "later", "earlier"].contains(where: { head.hasSuffix($0) }) || title.first?.isLetter == true && head.hasSuffix("better") {
                return (head, title)
            }
        }
        // "I like Batman", but not "I like scary movies".
        if let regex = try? NSRegularExpression(pattern: #"\b(?:i|we) (?:really |also )?(?:like|love) (.+)$"#),
           let match = regex.firstMatch(in: plain, range: NSRange(plain.startIndex..., in: plain)),
           let whole = Range(match.range, in: plain), let tail = Range(match.range(at: 1), in: plain) {
            let read = readWords(String(plain[tail]))
            if read.conceptCount == 0, !read.unread.isEmpty {
                return (String(plain[..<whole.lowerBound]).trimmingCharacters(in: .whitespaces), String(plain[tail]))
            }
        }
        let words = plain.split(separator: " ").map(String.init)
        // "I'd like a comedy" and "movies I like" aren't comparisons.
        let people: Set = ["i", "you", "we", "they", "would", "id", "youd", "wed", "to", "dont", "really", "also", "who", "kids", "people",
                           "do", "might", "may", "will", "ill", "feel", "not", "didnt", "always", "usually"]
        for (index, word) in words.enumerated() where word == "like" && index + 1 < words.count {
            if index > 0, people.contains(words[index - 1]) { continue }
            return (words[..<index].joined(separator: " "), words[(index + 1)...].joined(separator: " "))
        }
        return nil
    }

    /// The title could end at any "with", "from", "but"…, or hold one ("Gone with the Wind"): the longest comes first, and
    /// the search takes the first one TMDB has.
    static func options(for tail: String) -> [LikeOption] {
        var words = tail.split(separator: " ").map(String.init)
        while let last = words.last, words.count > 1, ["please", "thanks", "thank", "you", "tonight", "now", "pls"].contains(last) { words.removeLast() }
        if words.count > 2, words[0] == "the", ["movie", "film", "show", "series"].contains(words[1]) { words.removeFirst(2) }
        else if words.count > 1, ["movie", "film", "show"].contains(words[0]) { words.removeFirst() }
        let breaks: Set = ["but", "with", "from", "that", "which", "only", "in", "on", "under", "over", "before", "after", "more", "less", "except",
                           "set", "where", "without", "no", "not", "and", "or", "just", "maybe", "made", "for", "since", "starring", "movie", "movies",
                           "film", "films", "show", "shows", "series"]
        var options: [LikeOption] = []
        func add(_ titles: [String], _ rest: String) {
            let option = LikeOption(titles: titles.filter { !$0.isEmpty }, rest: rest)
            if !option.titles.isEmpty, !options.contains(option) { options.append(option) }
        }
        let cuts = [words.count] + words.indices.reversed().filter { $0 > 0 && breaks.contains(words[$0]) }
        for cut in cuts.prefix(8) {
            let title = words[..<cut], rest = words[cut...].joined(separator: " ")
            add([title.joined(separator: " ")], rest)
            // "Batman and Superman", "Alien or The Thing": several titles.
            let several = title.split { $0 == "and" || $0 == "or" }.map { $0.joined(separator: " ") }
            if several.count > 1 { add(Array(several.prefix(3)), rest) }
        }
        return options
    }

    private func readWords(_ text: String) -> AskRequest {
        var request = AskRequest()
        var rest = " \(text) "
        readLength(&rest, &request)
        readRating(&rest, &request)
        readYears(&rest, &request)
        let words = rest.split(separator: " ").map(String.init)

        var unread: [[String]] = [], run: [String] = []
        func endRun() {
            while let last = run.last, AskWords.connectors.contains(last) { run.removeLast() }
            if !run.isEmpty { unread.append(run) }
            run = []
        }
        var negated = false, afterOr = false, conceptBefore = false
        var index = 0
        while index < words.count {
            var matched = false
            for length in stride(from: min(5, words.count - index), through: 1, by: -1) {
                let phrase = words[index..<(index + length)].joined(separator: " ")
                guard let meaning = AskWords.meaning(of: phrase) else { continue }
                endRun()
                if afterOr, conceptBefore, case .genres = meaning { request.anyGenre = true }
                apply(meaning, to: &request, negated: negated)
                negated = false; afterOr = false
                if case .genres = meaning { conceptBefore = true }
                index += length; matched = true
                break
            }
            if matched { continue }
            let word = words[index]
            index += 1
            if AskWords.negations.contains(word) { endRun(); negated = true; continue }
            if word == "or" { endRun(); afterOr = true; continue }
            if AskWords.connectors.contains(word), !run.isEmpty { run.append(word); continue }
            if AskWords.fillers.contains(word) {
                endRun()
                if !["too", "very", "any", "so", "overly", "really", "a", "that", "much", "lot", "of", "want", "wanna", "like", "need", "watch",
                    "anything", "something", "be", "to", "in", "with"].contains(word) { negated = false }
                continue
            }
            if negated {
                // "no vampires": a topic to leave out.
                request.withoutTopics.append(word)
                negated = false
                continue
            }
            run.append(word)
        }
        endRun()
        // "a short series": how many episodes, not how long they are.
        if request.kind == .tv, request.maxRuntime == 100 { request.maxRuntime = nil; if !request.keywords.contains("miniseries") { request.keywords.append("miniseries") } }
        request.unread = unread.map { $0.joined(separator: " ") }.filter { $0 != "will" }
        return request
    }

    private func apply(_ meaning: AskWords.Meaning, to request: inout AskRequest, negated: Bool) {
        func add(_ item: String, to list: inout [String]) { if !list.contains(item) { list.append(item) } }
        switch meaning {
        case .genres(let genres):
            for genre in genres { if negated { add(genre, to: &request.withoutGenres) } else { add(genre, to: &request.genres) } }
        case .topic(let topic):
            if negated { add(topic, to: &request.withoutTopics) } else { add(topic, to: &request.keywords) }
        case .genreAndTopic(let genre, let topic):
            if negated { add(topic, to: &request.withoutTopics) } else { add(genre, to: &request.genres); add(topic, to: &request.keywords) }
        case .kind(let kind): if !negated { request.kind = request.kind == .any || request.kind == kind ? kind : .any }
        case .show(let genre): request.kind = .tv; add(genre, to: &request.genres)
        case .language(let code):
            if !negated { request.language = code } else if !code.contains("|") { add(code, to: &request.withoutLanguages) }
        case .styled(let language, let genre, let kind):
            request.language = language
            if let genre { add(genre, to: &request.genres) }
            if let kind { request.kind = kind }
        case .rated(let rating): if !negated { request.minRating = max(request.minRating ?? 0, rating) }
        case .best: request.sort = .rating; request.minRating = max(request.minRating ?? 0, 7)
        case .hiddenGem: request.minRating = max(request.minRating ?? 0, 7); request.maxVotes = 2000
        case .bad: if !negated { request.maxRating = 5 }
        case .recent: if negated { request.yearTo = year - 5 } else if request.yearFrom == nil { request.yearFrom = year - 3 }
        case .newest: request.sort = .newest; request.yearTo = request.yearTo ?? year
        case .old: if negated { request.yearFrom = 2000 } else if request.yearTo == nil, request.yearFrom == nil { request.yearTo = 1985 }
        case .popular: request.sort = .popular
        case .short: if negated { request.minRuntime = 100 } else if request.maxRuntime == nil { request.maxRuntime = 100 }
        case .long: if negated { request.maxRuntime = 120 } else if request.minRuntime == nil { request.minRuntime = 150 }
        case .nothing: break
        }
    }

    // MARK: Numbers

    /// The regex's groups when it matches; the match is taken out of the text.
    private func take(_ pattern: String, from text: inout String) -> [String?]? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let whole = Range(match.range, in: text) else { return nil }
        let groups = (0..<match.numberOfRanges).map { Range(match.range(at: $0), in: text).map { String(text[$0]) } }
        text.replaceSubrange(whole, with: " ")
        return groups
    }

    private static let count = #"(\d+|an?|one|two|three|four)"#

    private func number(_ text: String?) -> Int? {
        guard let text else { return nil }
        return Int(text) ?? (text == "a" || text == "an" ? 1 : AskText.numbers.firstIndex(of: text))
    }

    private func readLength(_ text: inout String, _ request: inout AskRequest) {
        let hours = Self.count + #"(?: (?:and a )?(half)| (\d))? ?(?:hours?|hrs?|h)(?: (?:and )?(?:(a half)|(\d{1,2})(?: ?(?:minutes?|mins?|m))?))?"#
        func minutes(_ g: [String?], from first: Int) -> Int? {
            guard let hours = number(g[first]) else { return nil }
            let half = g[first + 1] != nil || g[first + 3] != nil || g[first + 2] == "5"
            return hours * 60 + (half ? 30 : 0) + (g[first + 4].flatMap { Int($0) } ?? 0)
        }
        let below = #"\b(?:under|less than|shorter than|below|max|maximum|at most|no more than|no longer than|not longer than|within|up to) "#
        let above = #"\b(?:over|more than|longer than|above|at least) "#
        if let g = take(below + hours + #"\b"#, from: &text) { request.maxRuntime = minutes(g, from: 1) }
        else if let g = take(below + #"(\d+) ?(?:minutes?|mins?|m)\b"#, from: &text) { request.maxRuntime = number(g[1]) }
        if let g = take(above + hours + #"\b"#, from: &text) { request.minRuntime = minutes(g, from: 1) }
        else if let g = take(above + #"(\d+) ?(?:minutes?|mins?|m)\b"#, from: &text) { request.minRuntime = number(g[1]) }
        if request.maxRuntime == nil, request.minRuntime == nil, let g = take(#"\b(\d{2,3}) ?(?:minutes?|mins?)(?: long)?\b"#, from: &text), let length = number(g[1]) {
            request.maxRuntime = length + 10
        }
    }

    private func readRating(_ text: inout String, _ request: inout AskRequest) {
        guard let g = take(#"\b(?:(?:with )?(?:an? )?(?:imdb )?(?:rated|rating|ratings|score|imdb)(?: of)?(?: (?:over|above|at least|higher than|more than|better than))?) (\d)(?: (\d))?(?: stars?)?(?: (?:or (?:higher|more|above|better)|and (?:up|above|higher)|plus))?(?: out of 10)?\b"#, from: &text),
              let whole = number(g[1]) else { return }
        request.minRating = min(9, Double(whole) + Double(number(g[2]) ?? 0) / 10)
    }

    private func readYears(_ text: inout String, _ request: inout AskRequest) {
        let y = #"((?:19|20)\d\d)"#
        for (word, decade) in [("twenties", "20s"), ("thirties", "30s"), ("forties", "40s"), ("fifties", "50s"), ("sixties", "60s"), ("seventies", "70s"),
                               ("eighties", "80s"), ("nineties", "90s"), ("noughties", "2000s")] {
            text = text.replacingOccurrences(of: " \(word) ", with: " \(decade) ")
        }
        // The time it's set in, not when it was made.
        if let g = take(#"\bset (?:in|during) (?:the )?((?:19)\d)\ds?\b"#, from: &text), let decade = g[1] { request.keywords.append(decade + "0s") }
        else if let g = take(#"\bset (?:in|during) (?:the )?([3-9])0s\b"#, from: &text), let decade = g[1] { request.keywords.append("19" + decade + "0s") }
        while let g = take(#"\b(?:from |in |of )?(?:the )?(early |mid |late )?((?:19|20)\d0|\d0)s\b"#, from: &text), let number = g[2].flatMap({ Int($0) }) {
            // "the 20s" is this century's; "the 30s" the last one's.
            let start = number > 100 ? number : number <= 20 ? 2000 + number : 1900 + number
            let part = g[1]?.trimmingCharacters(in: .whitespaces)
            let from = part == "late" ? start + 5 : part == "mid" ? start + 3 : start
            let to = part == "early" ? start + 4 : part == "mid" ? start + 7 : start + 9
            request.yearFrom = min(request.yearFrom ?? from, from)
            request.yearTo = max(request.yearTo ?? to, to)
        }
        if let g = take(#"\b(?:between |from )?"# + y + #" (?:and |to |until |through |till )?"# + y + #"\b"#, from: &text), let a = number(g[1]), let b = number(g[2]) {
            request.yearFrom = min(a, b); request.yearTo = max(a, b)
        }
        if let g = take(#"\b(?:after|newer than|later than) (?:the year )?"# + y + #"\b"#, from: &text) { request.yearFrom = number(g[1]).map { $0 + 1 } }
        if let g = take(#"\b(?:since|from) "# + y + #" (?:on|onwards?|and later|or later|or newer)\b"#, from: &text) { request.yearFrom = number(g[1]) }
        if let g = take(#"\bsince "# + y + #"\b"#, from: &text) { request.yearFrom = number(g[1]) }
        if let g = take(#"\b(?:before|older than|earlier than|until|pre) (?:the year )?"# + y + #"\b"#, from: &text) { request.yearTo = number(g[1]).map { $0 - 1 } }
        if let g = take(#"\b(?:in |of )?(?:the )?(?:last|past) (\d+|two|three|four|five|ten|few|couple) (?:of )?years\b"#, from: &text) {
            request.yearFrom = year - (number(g[1]) ?? 3)
        }
        if take(#"\b(?:from |of )?this year\b"#, from: &text) != nil { request.yearFrom = year; request.yearTo = year }
        if take(#"\b(?:from |of )?last year\b"#, from: &text) != nil { request.yearFrom = year - 1; request.yearTo = year - 1 }
        if request.yearFrom == nil, request.yearTo == nil, let g = take(#"\b(?:from |in |of |made in )?"# + y + #"\b"#, from: &text), let only = number(g[1]) {
            request.yearFrom = only; request.yearTo = only
        }
    }
}
