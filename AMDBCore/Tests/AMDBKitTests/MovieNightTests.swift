import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

struct MovieNightRoomTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    private func room(_ count: Int = 5) -> MovieNightRoom {
        MovieNightRoom(movies: (1...count).map { MovieNightMovie(id: $0, title: "Movie \($0)", rating: Double($0)) }, code: "4821")
    }

    /// A started room with these people.
    private func started(_ names: [String], movies: Int = 5) throws -> (MovieNightRoom, [String]) {
        var room = room(movies)
        let ids = try names.map { try room.join(name: $0, code: "4821", now: now) }
        room.start(now: now)
        return (room, ids)
    }

    @Test func startsWithTwoPeopleAndOffersTwentyAtATime() throws {
        var room = room(45)
        #expect(room.movies.map(\.id) == Array(1...20))
        _ = try room.join(name: "Ana", code: "4821", now: now)
        room.start(now: now)
        #expect(room.phase == .lobby)
        _ = try room.join(name: "Ben", code: "4821", now: now)
        room.start(now: now)
        #expect(room.phase == .voting)
    }

    @Test func joiningNeedsTheCodeAndAName() throws {
        var room = room()
        #expect(throws: MovieNightRoom.JoinProblem.wrongCode) { try room.join(name: "Ana", code: "0000", now: now) }
        #expect(throws: MovieNightRoom.JoinProblem.noName) { try room.join(name: " \n\u{202E} ", code: "4821", now: now) }
        _ = try room.join(name: "  Ana\n<b>\u{202E}  ", code: "4821", now: now)
        _ = try room.join(name: "Ana<b>", code: "4821", now: now)
        _ = try room.join(name: String(repeating: "x", count: 50), code: "4821", now: now)
        #expect(room.guests.map(\.name) == ["Ana<b>", "Ana<b> 2", String(repeating: "x", count: 20)])
        #expect(Set(room.guests.map(\.id)).count == 3)
        #expect(room.guests.allSatisfy { $0.id.count == 32 })
    }

    @Test func guessingTheCodeIsStopped() throws {
        var room = room()
        for _ in 0..<10 { #expect(throws: MovieNightRoom.JoinProblem.wrongCode) { try room.join(name: "X", code: "1", now: now) } }
        #expect(throws: MovieNightRoom.JoinProblem.tooManyTries) { try room.join(name: "X", code: "4821", now: now) }
        _ = try room.join(name: "X", code: "4821", now: now + 61)
    }

    @Test func twelvePeopleAtMostAndSomeoneWhoLeftMakesPlace() throws {
        var room = room()
        var ids: [String] = []
        for n in 1...12 { ids.append(try room.join(name: "P\(n)", code: "4821", now: now)) }
        #expect(throws: MovieNightRoom.JoinProblem.full) { try room.join(name: "Late", code: "4821", now: now) }
        for id in ids.dropFirst() { _ = room.seen(id, now: now + 50) }
        _ = try room.join(name: "Late", code: "4821", now: now + 70)
        #expect(room.guests.count == 12)
        #expect(!room.guests.contains { $0.name == "P1" })
    }

    @Test func theFirstMovieEveryoneLikesIsTheMatch() throws {
        var (room, ids) = try started(["Ana", "Ben", "Cam"])
        for id in ids { room.vote(id, movie: 1, like: id != ids[2], round: 1, now: now) }
        room.vote(ids[0], movie: 2, like: true, round: 1, now: now)
        room.vote(ids[1], movie: 2, like: true, round: 1, now: now)
        #expect(room.phase == .voting)
        room.vote(ids[2], movie: 2, like: true, round: 1, now: now)
        #expect(room.phase == .match(2))
        // Votes stop with the match.
        room.vote(ids[0], movie: 3, like: true, round: 1, now: now)
        #expect(room.guests[0].votes[3] == nil)
        // Not this one: it never comes back.
        room.refuseMatch(now: now)
        #expect(room.phase == .voting)
        for id in ids { room.vote(id, movie: 3, like: true, round: 1, now: now) }
        #expect(room.phase == .match(3))
    }

    @Test func noMatchGivesTheThreeMostLiked() throws {
        var (room, ids) = try started(["Ana", "Ben", "Cam"])
        let likes: [Int: [Int]] = [1: [0], 2: [0, 1], 3: [], 4: [1], 5: [1, 2]]
        for movie in 1...5 {
            for (n, id) in ids.enumerated() { room.vote(id, movie: movie, like: likes[movie]!.contains(n), round: 1, now: now) }
        }
        // Two likes: the better rated first; then one like each: again the better rated.
        #expect(room.phase == .results([5, 2, 4]))
    }

    @Test func anotherRoundStartsCleanAndIgnoresLateVotes() throws {
        var (room, ids) = try started(["Ana", "Ben"], movies: 22)
        for movie in 1...20 { for id in ids { room.vote(id, movie: movie, like: false, round: 1, now: now) } }
        #expect(room.phase == .results([]))
        #expect(room.hasMore)
        room.nextRound()
        #expect(room.movies.map(\.id) == [21, 22])
        #expect(!room.hasMore)
        for id in ids { room.vote(id, movie: 21, like: true, round: 1, now: now) }
        #expect(room.phase == .voting)
        for id in ids { room.vote(id, movie: 21, like: true, round: 2, now: now) }
        #expect(room.phase == .match(21))
    }

    @Test func theFavoritesCanBeShownEarlyOnceThereIsOne() throws {
        var (room, ids) = try started(["Ana", "Ben"])
        room.finish()
        #expect(room.phase == .voting)
        room.vote(ids[0], movie: 3, like: true, round: 1, now: now)
        room.finish()
        #expect(room.phase == .results([3]))
    }

    @Test func someoneWhoLeftDoesNotHoldUpTheRoom() throws {
        var (room, ids) = try started(["Ana", "Ben", "Cam"])
        for id in ids.prefix(2) { room.vote(id, movie: 1, like: true, round: 1, now: now + 50) }
        room.tick(now: now + 59)
        #expect(room.phase == .voting)
        room.tick(now: now + 61)
        #expect(room.phase == .match(1))
    }

    @Test func someoneDoneWithThePhoneAwayStillCounts() throws {
        var (room, ids) = try started(["Ana", "Ben", "Cam"])
        for movie in 1...5 { room.vote(ids[0], movie: movie, like: movie == 4, round: 1, now: now) }
        let later = now + 300
        for id in ids.dropFirst() {
            let known = room.seen(id, now: later)
            #expect(known)
            room.vote(id, movie: 1, like: true, round: 1, now: later)
        }
        #expect(room.phase == .voting)   // Ana passed on it
        for id in ids.dropFirst() { room.vote(id, movie: 4, like: true, round: 1, now: later) }
        #expect(room.phase == .match(4))
    }

    @Test func onePersonLeftNeverMatchesAlone() throws {
        var (room, ids) = try started(["Ana", "Ben"])
        _ = room.seen(ids[0], now: now + 100)
        room.vote(ids[0], movie: 1, like: true, round: 1, now: now + 100)
        #expect(room.phase == .voting)
        for movie in 2...5 { room.vote(ids[0], movie: movie, like: false, round: 1, now: now + 100) }
        #expect(room.phase == .results([1]))
    }

    @Test func strangersCannotVote() throws {
        var (room, _) = try started(["Ana", "Ben"])
        let known = room.seen("nobody", now: now)
        #expect(!known)
        room.vote("nobody", movie: 1, like: true, round: 1, now: now)
        room.vote(room.guests[0].id, movie: 99, like: true, round: 1, now: now)
        #expect(room.guests.allSatisfy { $0.votes.isEmpty })
    }
}

struct MovieNightParseTests {
    private func parse(_ text: String) -> MovieNightServer.Parsed { MovieNightServer.parse(Data(text.utf8)) }

    @Test func readsAWholeRequestOnly() throws {
        guard case let .request(request) = parse("POST /vote?x=1 HTTP/1.1\r\nX-Guest: abc\r\nContent-Length: 2\r\n\r\n{}extra") else {
            Issue.record("not read"); return
        }
        #expect(request.method == "POST")
        #expect(request.path == "/vote")
        #expect(request.headers["x-guest"] == "abc")
        #expect(request.body == Data("{}".utf8))
        guard case .incomplete = parse("GET / HTTP/1.1\r\nHost: x") else { Issue.record("head cut"); return }
        guard case .incomplete = parse("POST / HTTP/1.1\r\nContent-Length: 5\r\n\r\n{}") else { Issue.record("body cut"); return }
    }

    @Test(arguments: [("POST / HTTP/1.1\r\nContent-Length: 4097\r\n\r\n", 413), ("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n", 400),
                      ("POST / HTTP/1.1\r\nContent-Length: 99999999999999999999\r\n\r\n", 400),
                      ("POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n", 411), ("hello\r\n\r\n", 400), ("\r\n\r\n", 400),
                      ("GET http://x/ HTTP/1.1\r\n\r\n", 400), (String(repeating: "a", count: 17_000), 431)])
    func refuses(text: String, status: Int) {
        guard case let .bad(found) = parse(text) else { Issue.record("read: \(text.prefix(40))"); return }
        #expect(found == status)
    }
}

@MainActor
struct MovieNightTests {
    private final class Clock { var now = Date(timeIntervalSince1970: 1_000_000) }
    private let clock = Clock()

    private func night(_ count: Int = 3) -> MovieNight {
        MovieNight(movies: (1...count).map { MovieNightMovie(id: $0, title: "Movie \($0)", poster: "/p\($0).jpg") }, ports: [],
                   host: { "127.0.0.1" }, now: { [clock] in clock.now }, details: { id in (100 + id, 7.5) })
    }

    private struct Phone {
        let base: String
        var guest: String?
        func send(_ path: String, _ body: [String: any Sendable]? = nil) async throws -> (Int, [String: Any], HTTPURLResponse) {
            var request = URLRequest(url: try #require(URL(string: "http://\(base)\(path)")))
            if let guest { request.setValue(guest, forHTTPHeaderField: "X-Guest") }
            if let body { request.httpMethod = "POST"; request.httpBody = try JSONSerialization.data(withJSONObject: body) }
            let (data, response) = try await URLSession.shared.data(for: request)
            let http = try #require(response as? HTTPURLResponse)
            return (http.statusCode, (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:], http)
        }
        mutating func join(_ name: String, _ code: String) async throws -> Int {
            let (status, data, _) = try await send("/join", ["name": name, "code": code])
            guest = data["guest"] as? String
            return status
        }
    }

    @Test func aWholeEveningOverHTTP() async throws {
        let night = night()
        await night.open()
        defer { night.close() }
        let address = try #require(night.address)
        #expect(night.link?.absoluteString == "http://\(address)/#\(night.room.code)")

        var ana = Phone(base: address), ben = Phone(base: address)
        let (page, _, response) = try await ana.send("/")
        #expect(page == 200)
        #expect(response.value(forHTTPHeaderField: "Content-Type") == "text/html; charset=utf-8")
        #expect(response.value(forHTTPHeaderField: "Content-Security-Policy")?.contains("default-src 'none'") == true)
        // Nothing about the movies without joining.
        #expect(try await ana.send("/state").0 == 401)
        #expect(try await ana.join("Ana", "nope") == 403)
        #expect(try await ana.join("Ana", night.room.code) == 200)
        #expect(try await ben.join("Ben", night.room.code) == 200)
        #expect(try await ana.send("/state").1["phase"] as? String == "lobby")
        #expect((try await ana.send("/state").1["movies"] as? [Any])?.isEmpty == true)

        night.start()
        let voting = try await ana.send("/state").1
        #expect(voting["phase"] as? String == "voting")
        #expect((voting["movies"] as? [[String: Any]])?.count == 3)
        #expect(try await ana.send("/vote", ["movie": 1, "like": true, "round": 1]).1["voted"] as? [Int] == [1])
        #expect(try await ben.send("/vote", ["movie": 1, "like": true, "round": 1]).1["phase"] as? String == "match")
        #expect((try await ana.send("/state").1["pick"] as? [String: Any])?["title"] as? String == "Movie 1")
        #expect(night.secondsLeft == 10)
        clock.now += 4
        night.tick()
        #expect(night.secondsLeft == 6)
        clock.now += 6
        night.tick()
        #expect(night.room.phase == .playing(1))
        #expect(try await ben.send("/state").1["phase"] as? String == "playing")
    }

    @Test func refusesEverythingElse() async throws {
        let night = night()
        await night.open()
        defer { night.close() }
        let phone = Phone(base: try #require(night.address))
        #expect(try await phone.send("/../etc/passwd").0 == 404)
        #expect(try await phone.send("/state", [:]).0 == 405)
        #expect(try await phone.send("/vote", ["movie": 1]).0 == 401)
        #expect(try await phone.send("/join", ["name": 5]).0 == 400)
        #expect(try await phone.send("/join", ["name": String(repeating: "x", count: 5000), "code": "1"]).0 == 413)
    }

    @Test func closedStopsAnsweringAndOpensAgainAtTheSameAddressWithEveryoneStillThere() async throws {
        let night = night()
        await night.open()
        let address = try #require(night.address)
        var ana = Phone(base: address)
        _ = try await ana.join("Ana", night.room.code)
        night.close()
        #expect(night.address == nil)
        await #expect(throws: URLError.self) { try await ana.send("/state") }
        await night.open()
        defer { night.close() }
        #expect(night.address == address)
        #expect(try await ana.send("/state").1["me"] as? String == "Ana")
    }

    @Test func notThisOneStopsTheCountdown() async throws {
        let night = night()
        await night.open()
        defer { night.close() }
        var phones = [Phone(base: try #require(night.address)), Phone(base: try #require(night.address))]
        for index in phones.indices { _ = try await phones[index].join("P\(index)", night.room.code) }
        night.start()
        for phone in phones { _ = try await phone.send("/vote", ["movie": 2, "like": true, "round": 1]) }
        #expect(night.room.phase == .match(2))
        night.refuseMatch()
        #expect(night.secondsLeft == nil)
        clock.now += 20
        night.tick()
        #expect(night.room.phase == .voting)
    }

    @Test func detailsAreLookedUp() async throws {
        let night = night()
        await night.open()
        defer { night.close() }
        for _ in 0..<100 where night.room.movies.contains(where: { $0.minutes == nil }) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(night.room.movies.map(\.minutes) == [101, 102, 103])
        #expect(night.room.movies[0].rating == 7.5)
    }

    @Test func noNetworkSaysSo() async {
        let night = MovieNight(movies: [], host: { nil })
        await night.open()
        #expect(night.address == nil)
        #expect(night.problem != nil)
    }

    @Test func candidatesAreEachMovieOnceUnwatchedFirst() {
        func entry(_ id: Int64, _ tmdb: Int?, _ kind: MediaKind = .movie) -> LibraryEntry {
            LibraryEntry(file: PutioFile(id: id, name: "f\(id).mkv", fileType: "VIDEO"),
                         match: tmdb.map { LibraryMatch(tmdbID: $0, mediaType: kind, season: nil, episode: nil, confidence: 1, title: "T\($0)") },
                         folderName: nil)
        }
        let entries = [entry(1, 10), entry(2, 20), entry(3, 20), entry(4, nil), entry(5, 30, .tv), entry(6, 40), entry(7, 50)]
        // One copy of 20 watched is enough.
        let found = MovieNight.candidates(entries) { [3, 6].contains($0.id) }.map(\.id)
        #expect(Set(found.prefix(2)) == [10, 50])
        #expect(Set(found.suffix(2)) == [20, 40])
        #expect(found.count == 4)
    }
}
