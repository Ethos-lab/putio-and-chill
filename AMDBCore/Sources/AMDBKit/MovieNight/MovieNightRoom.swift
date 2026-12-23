import Foundation

/// A movie the room votes on: all a guest's phone ever gets to know.
public struct MovieNightMovie: Codable, Sendable, Equatable, Identifiable {
    /// TMDB id.
    public let id: Int
    public let title: String
    public let year: Int?
    public let poster: String?
    public var minutes: Int?
    public var rating: Double?

    public init(id: Int, title: String, year: Int? = nil, poster: String? = nil, minutes: Int? = nil, rating: Double? = nil) {
        self.id = id; self.title = title; self.year = year; self.poster = poster; self.minutes = minutes; self.rating = rating
    }
}

/// Movie Night's rules: people join with the room's code, everyone likes or passes on the same movies, and the first
/// one everybody likes is the match. No match by the end: the three most liked.
public struct MovieNightRoom: Sendable {
    public enum Phase: Sendable, Equatable {
        /// People are joining.
        case lobby
        case voting
        case match(Int)
        /// Nobody agreed: the most liked, best first (empty when nothing was liked).
        case results([Int])
        case playing(Int)
    }

    public struct Guest: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        /// Movie id: liked or not.
        public fileprivate(set) var votes: [Int: Bool] = [:]
        public fileprivate(set) var lastSeen: Date
    }

    public enum JoinProblem: Error, Equatable { case wrongCode, tooManyTries, noName, full }

    public static let maxGuests = 12
    public static let maxName = 20
    static let round = 20
    /// Someone whose phone hasn't asked for this long left the room: the others can agree without them.
    static let away: TimeInterval = 60
    /// Wrong codes allowed in a minute, from everyone together: 10,000 codes would take days.
    static let maxWrongCodes = 10

    public let code: String
    public private(set) var phase = Phase.lobby
    public private(set) var guests: [Guest] = []
    /// This round's movies, in the order everyone gets them.
    public private(set) var movies: [MovieNightMovie] = []
    /// Counts the rounds: a vote for an earlier one is ignored.
    public private(set) var roundNumber = 1
    private var waiting: [MovieNightMovie]
    /// "Not this one".
    private var refused: Set<Int> = []
    private var wrongCodes: [Date] = []

    /// `movies` in the order they're offered (unwatched first).
    public init(movies: [MovieNightMovie], code: String = String(format: "%04d", Int.random(in: 0...9999))) {
        self.code = code
        waiting = movies
        deal()
    }

    public var hasMore: Bool { !waiting.isEmpty }

    private mutating func deal() {
        movies = Array(waiting.prefix(Self.round))
        waiting.removeFirst(movies.count)
    }

    // MARK: The phones

    public mutating func join(name: String, code: String, now: Date) throws(JoinProblem) -> String {
        wrongCodes.removeAll { now.timeIntervalSince($0) > 60 }
        guard wrongCodes.count < Self.maxWrongCodes else { throw .tooManyTries }
        guard code == self.code else { wrongCodes.append(now); throw .wrongCode }
        let clean = Self.clean(name)
        guard !clean.isEmpty else { throw .noName }
        // A full room: someone who left makes place.
        if guests.count >= Self.maxGuests, let gone = guests.firstIndex(where: { !isHere($0, now: now) }) { guests.remove(at: gone) }
        guard guests.count < Self.maxGuests else { throw .full }
        let names = Set(guests.map(\.name))
        let unique = names.contains(clean) ? (2...).lazy.map { "\(clean) \($0)" }.first { !names.contains($0) }! : clean
        var random = SystemRandomNumberGenerator()
        let id = (0..<4).map { _ in String(format: "%08x", UInt32.random(in: .min ... .max, using: &random)) }.joined()
        guests.append(Guest(id: id, name: unique, lastSeen: now))
        return id
    }

    /// One line, no control or invisible characters, at most 20 characters.
    static func clean(_ name: String) -> String {
        let shown = name.unicodeScalars.filter { ![.control, .format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory)
            || $0 == "\u{200D}" }   // joins emoji
        return String(String(String.UnicodeScalarView(shown)).trimmingCharacters(in: .whitespaces).prefix(maxName))
            .trimmingCharacters(in: .whitespaces)
    }

    /// The guest's phone asked for the room. False: not in this room.
    public mutating func seen(_ guest: String, now: Date) -> Bool {
        guard let index = guests.firstIndex(where: { $0.id == guest }) else { return false }
        guests[index].lastSeen = now
        return true
    }

    public mutating func vote(_ guest: String, movie: Int, like: Bool, round: Int, now: Date) {
        guard phase == .voting, round == roundNumber, movies.contains(where: { $0.id == movie }),
              let index = guests.firstIndex(where: { $0.id == guest }) else { return }
        guests[index].votes[movie] = like
        guests[index].lastSeen = now
        settle(now: now)
    }

    // MARK: The TV

    public mutating func start(now: Date) {
        guard phase == .lobby, peopleHere(now: now).count >= 2 else { return }
        phase = .voting
    }

    /// Someone may have left meanwhile.
    public mutating func tick(now: Date) { settle(now: now) }

    /// "Not this one": it's out, and the vote goes on.
    public mutating func refuseMatch(now: Date) {
        guard case let .match(id) = phase else { return }
        refused.insert(id)
        phase = .voting
        settle(now: now)
    }

    /// The most liked so far, without waiting for everyone. Nothing before the first like (a double press on Start).
    public mutating func finish() {
        let favorites = ranking()
        if phase == .voting, !favorites.isEmpty { phase = .results(favorites) }
    }

    /// Another round with movies nobody has voted on.
    public mutating func nextRound() {
        guard case .results = phase, hasMore else { return }
        deal()
        roundNumber += 1
        refused = []
        for index in guests.indices { guests[index].votes = [:] }
        phase = .voting
    }

    public mutating func play(_ id: Int) { phase = .playing(id) }

    public mutating func setDetails(_ id: Int, minutes: Int?, rating: Double?) {
        guard let index = movies.firstIndex(where: { $0.id == id }) else { return }
        if let minutes, minutes > 0 { movies[index].minutes = minutes }
        if let rating, rating > 0 { movies[index].rating = rating }
    }

    public func movie(_ id: Int) -> MovieNightMovie? { movies.first { $0.id == id } }
    public func likes(_ id: Int) -> Int { guests.count { $0.votes[id] == true } }
    public func isDone(_ guest: Guest) -> Bool { movies.allSatisfy { guest.votes[$0.id] != nil } }
    public func isHere(_ guest: Guest, now: Date) -> Bool { now.timeIntervalSince(guest.lastSeen) < Self.away }

    /// Whose likes a match needs: the people here, and those who voted on everything and put the phone away.
    public func peopleHere(now: Date) -> [Guest] {
        guests.filter { isHere($0, now: now) || (phase != .lobby && isDone($0)) }
    }

    private mutating func settle(now: Date) {
        guard phase == .voting else { return }
        let people = peopleHere(now: now)
        if people.count >= 2, let match = movies.first(where: { movie in
            !refused.contains(movie.id) && people.allSatisfy { $0.votes[movie.id] == true }
        }) {
            phase = .match(match.id)
        } else if !people.isEmpty, people.allSatisfy(isDone) {
            phase = .results(ranking())
        }
    }

    private func ranking() -> [Int] {
        movies.enumerated().filter { !refused.contains($0.element.id) && likes($0.element.id) > 0 }
            .sorted { a, b in
                let x = (likes(a.element.id), a.element.rating ?? 0), y = (likes(b.element.id), b.element.rating ?? 0)
                return x == y ? a.offset < b.offset : x > y
            }
            .prefix(3).map(\.element.id)
    }
}
