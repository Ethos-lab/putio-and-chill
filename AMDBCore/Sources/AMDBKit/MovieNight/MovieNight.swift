import AMDBCore
import Foundation
import Observation

/// Movie Night on the TV: the room, and the web page its guests vote on. The page is up only between `open` and `close`.
@Observable @MainActor
public final class MovieNight {
    /// What a guest's phone gets.
    struct Snapshot: Codable, Equatable {
        struct Top: Codable, Equatable { let movie: MovieNightMovie; let likes: Int }
        let phase: String
        let round: Int
        let me: String
        let people: [String]
        let movies: [MovieNightMovie]
        let voted: [Int]
        let pick: MovieNightMovie?
        let top: [Top]
    }
    private struct Join: Codable { let name: String; let code: String }
    private struct Vote: Codable { let movie: Int; let like: Bool; let round: Int }

    /// On the TV before the movie starts by itself.
    public static let countdown: TimeInterval = 10

    public private(set) var room: MovieNightRoom
    /// "192.168.1.20:8080", to type on a phone that can't scan; nil while the page isn't up.
    public private(set) var address: String?
    /// No Wi-Fi or Ethernet, or the page couldn't start.
    public private(set) var problem: String?
    /// Seconds until the match plays.
    public private(set) var secondsLeft: Int?

    @ObservationIgnored private var server: MovieNightServer?
    @ObservationIgnored private var ports: [UInt16]
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var playsAt: Date?
    @ObservationIgnored private let details: @Sendable (Int) async -> (minutes: Int?, rating: Double?)?
    @ObservationIgnored private let host: @MainActor () -> String?
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var loadedRound = 0

    /// `details`: a movie's length and score, looked up while people join.
    public init(movies: [MovieNightMovie], ports: [UInt16] = [8080],
                host: @escaping @MainActor () -> String? = { LocalNetworkAddress.current() },
                now: @escaping @MainActor () -> Date = Date.init,
                details: @escaping @Sendable (Int) async -> (minutes: Int?, rating: Double?)? = { _ in nil }) {
        room = MovieNightRoom(movies: movies)
        self.ports = ports; self.host = host; self.now = now; self.details = details
    }

    /// The QR code: the page with the room's code already in it (after the #, so it isn't sent anywhere).
    public var link: URL? { address.flatMap { URL(string: "http://\($0)/#\(room.code)") } }

    public func open() async {
        guard server == nil else { return }
        guard let host = host() else {
            problem = "This Apple TV isn't on a network. Connect it to the Wi-Fi your phones use."
            return
        }
        let server = MovieNightServer { [weak self] request in await self?.answer(request) ?? .init(status: 404) }
        self.server = server
        do {
            let port = try await server.start(ports: ports)
            // Closed meanwhile.
            guard self.server === server else { server.stop(); return }
            // The same address when it opens again: the phones find their way back.
            ports = [port]
            address = "\(host):\(port)"
            problem = nil
        } catch {
            if self.server === server { self.server = nil }
            problem = "Movie Night couldn't start. Go back and open it again."
            return
        }
        loadDetails()
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// `after`: time for the phones to hear the last news (the movie starts).
    public func close(after delay: Duration = .zero) {
        ticker?.cancel()
        ticker = nil
        address = nil
        guard let server else { return }
        self.server = nil
        guard delay > .zero else { server.stop(); return }
        Task {
            // Holds on to the room too: the server answers from it.
            try? await Task.sleep(for: delay)
            server.stop()
            withExtendedLifetime(self) {}
        }
    }

    // MARK: The remote

    public func start() { change { $0.start(now: self.now()) } }
    public func refuseMatch() { change { $0.refuseMatch(now: self.now()) } }
    public func finish() { change { $0.finish() } }
    public func nextRound() { change { $0.nextRound() }; loadDetails() }
    public func play(_ id: Int) { change { $0.play(id) } }

    private func change(_ body: (inout MovieNightRoom) -> Void) {
        body(&room)
        guard case .match = room.phase else { playsAt = nil; secondsLeft = nil; return }
        if playsAt == nil {
            playsAt = now().addingTimeInterval(Self.countdown)
            secondsLeft = Int(Self.countdown)
        }
    }

    func tick() {
        change { $0.tick(now: self.now()) }
        guard case let .match(id) = room.phase, let playsAt else { return }
        let left = playsAt.timeIntervalSince(now())
        if left <= 0 { play(id) } else { secondsLeft = Int(left.rounded(.up)) }
    }

    private func loadDetails() {
        guard loadedRound != room.roundNumber else { return }
        loadedRound = room.roundNumber
        let ids = room.movies.map(\.id)
        let details = details
        Task { [weak self] in
            await withTaskGroup(of: (Int, (minutes: Int?, rating: Double?)?).self) { group in
                for id in ids { group.addTask { (id, await details(id)) } }
                for await (id, found) in group {
                    if let found { self?.room.setDetails(id, minutes: found.minutes, rating: found.rating) }
                }
            }
        }
    }

    // MARK: The phones

    func answer(_ request: MovieNightServer.Request) -> MovieNightServer.Response {
        switch (request.method, request.path) {
        case ("GET", "/"), ("HEAD", "/"):
            return .init(type: "text/html", body: Data(MovieNightPage.html.utf8), headers: ["Content-Security-Policy": MovieNightPage.policy])
        case ("POST", "/join"):
            guard let join = try? JSONDecoder().decode(Join.self, from: request.body) else { return .init(status: 400) }
            do {
                return json(["guest": try room.join(name: join.name, code: join.code, now: now())])
            } catch {
                switch error {
                case .wrongCode: return json(["problem": "That code isn't right. It's on the TV."], status: 403)
                case .tooManyTries: return json(["problem": "Too many tries. Wait a minute."], status: 429)
                case .noName: return json(["problem": "Type your name first."], status: 400)
                case .full: return json(["problem": "The room is full."], status: 409)
                }
            }
        case ("GET", "/state"), ("POST", "/vote"):
            guard let guest = request.headers["x-guest"], room.seen(guest, now: now()) else { return .init(status: 401) }
            if request.method == "POST" {
                guard let vote = try? JSONDecoder().decode(Vote.self, from: request.body) else { return .init(status: 400) }
                change { $0.vote(guest, movie: vote.movie, like: vote.like, round: vote.round, now: self.now()) }
            }
            return json(snapshot(for: guest))
        case (_, "/"), (_, "/join"), (_, "/state"), (_, "/vote"):
            return .init(status: 405)
        default:
            return .init(status: 404)
        }
    }

    private func json(_ value: some Encodable, status: Int = 200) -> MovieNightServer.Response {
        .init(status: status, body: (try? JSONEncoder().encode(value)) ?? Data())
    }

    private func snapshot(for id: String) -> Snapshot {
        let guest = room.guests.first { $0.id == id }
        let (phase, pick, top): (String, Int?, [Int]) = switch room.phase {
        case .lobby: ("lobby", nil, [])
        case .voting: ("voting", nil, [])
        case let .match(id): ("match", id, [])
        case let .results(ids): ("results", nil, ids)
        case let .playing(id): ("playing", id, [])
        }
        return Snapshot(phase: phase, round: room.roundNumber, me: guest?.name ?? "", people: room.guests.map(\.name),
                        movies: phase == "voting" ? room.movies : [], voted: guest.map { Array($0.votes.keys).sorted() } ?? [],
                        pick: pick.flatMap(room.movie), top: top.compactMap { id in
                            room.movie(id).map { Snapshot.Top(movie: $0, likes: room.likes(id)) }
                        })
    }
}

extension MovieNight {
    /// The library's movies for Movie Night, each once: unwatched ones first, both parts shuffled. `entries` are what
    /// the profile may see.
    public static func candidates(_ entries: [LibraryEntry], isWatched: (LibraryEntry) -> Bool) -> [MovieNightMovie] {
        var seen: Set<Int> = []
        var fresh: [MovieNightMovie] = [], watched: [MovieNightMovie] = []
        let watchedIDs = Set(entries.filter(isWatched).compactMap { $0.match?.tmdbID })
        for entry in entries {
            guard let match = entry.match, match.mediaType == .movie, seen.insert(match.tmdbID).inserted else { continue }
            let movie = MovieNightMovie(id: match.tmdbID, title: entry.displayTitle, year: match.year, poster: match.posterPath,
                                        minutes: entry.file.duration.map { $0 / 60 }.flatMap { $0 > 0 ? $0 : nil })
            if watchedIDs.contains(match.tmdbID) { watched.append(movie) } else { fresh.append(movie) }
        }
        return fresh.shuffled() + watched.shuffled()
    }
}
