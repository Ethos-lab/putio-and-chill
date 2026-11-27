import AMDBCore
import Foundation
import Testing
@testable import AMDBKit

/// Counts lookups and how many ran at once.
actor LookupLog {
    private(set) var calls: [String] = []
    private(set) var peak = 0
    private var running = 0
    func start(_ key: String) { calls.append(key); running += 1; peak = max(peak, running) }
    func end() { running -= 1 }
}

final class CertClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_800_000_000)
}

@MainActor
@Suite struct CertificationStoreTests {
    static let pg = AgeRating(certification: "PG", country: "US")
    static let up = TitleRef(tmdbID: 1, kind: .movie)

    func store(file: URL? = nil, clock: CertClock = CertClock(), log: LookupLog = LookupLog(),
               answers: [String: AgeRating] = ["movie-1": pg], fails: Bool = false,
               delay: Duration = .milliseconds(20)) -> CertificationStore {
        let store = CertificationStore(fileURL: file, now: { clock.now })
        store.configure { ref in
            await log.start(ref.key)
            try? await Task.sleep(for: delay)
            await log.end()
            if fails { throw AppError.transport("offline") }
            return answers[ref.key]
        }
        return store
    }

    @Test func unknownUntilLookedUpThenKnown() async {
        let store = store()
        let before = store.version
        #expect(store.answer(for: Self.up) == .unknown)
        await store.ensure([Self.up])
        #expect(store.answer(for: Self.up) == .known(Self.pg))
        #expect(store.version > before)
        #expect(store.lookups == 1)
    }

    @Test func atMostFourLookupsAtOnce() async {
        let log = LookupLog()
        let store = store(log: log, delay: .milliseconds(50))
        let refs = (1...10).map { TitleRef(tmdbID: $0, kind: .movie) }
        await store.ensure(refs)
        #expect(await log.peak == 4)
        #expect(await log.calls.count == 10)
        #expect(refs.allSatisfy { store.answer(for: $0) != .unknown })
    }

    @Test func knownRatingsKeepThirtyDays() async {
        let clock = CertClock()
        let store = store(clock: clock)
        await store.ensure([Self.up])
        clock.now += 29 * 86_400
        #expect(store.answer(for: Self.up) == .known(Self.pg))
        await store.idle()
        #expect(store.lookups == 1)
        clock.now += 2 * 86_400
        #expect(store.answer(for: Self.up) == .known(Self.pg), "stale: still shown while it's looked up again")
        await store.idle()
        #expect(store.lookups == 2)
    }

    @Test func noRatingKeepsSevenDays() async {
        let clock = CertClock()
        let store = store(clock: clock, answers: [:])
        await store.ensure([Self.up])
        #expect(store.answer(for: Self.up) == .known(nil))
        clock.now += 6 * 86_400
        _ = store.answer(for: Self.up)
        await store.idle()
        #expect(store.lookups == 1)
        clock.now += 2 * 86_400
        _ = store.answer(for: Self.up)
        await store.idle()
        #expect(store.lookups == 2)
    }

    @Test func aFailedLookupIsntKeptAndIsTriedAgainAfterAMinute() async {
        let clock = CertClock()
        let store = store(clock: clock, fails: true)
        await store.ensure([Self.up])
        #expect(store.answer(for: Self.up) == .unknown)
        await store.idle()
        #expect(store.lookups == 1, "not again right away")
        clock.now += 61
        _ = store.answer(for: Self.up)
        await store.idle()
        #expect(store.lookups == 2)
    }

    @Test func answersSurviveANewInstance() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "certs-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: file) }
        let first = store(file: file)
        await first.ensure([Self.up])
        first.flush()
        let second = store(file: file)
        #expect(second.answer(for: Self.up) == .known(Self.pg))
        await second.idle()
        #expect(second.lookups == 0)
    }

    @Test func notedAnswersNeedNoLookup() async {
        let store = store()
        store.note(Self.pg, for: Self.up)
        #expect(store.answer(for: Self.up) == .known(Self.pg))
        await store.idle()
        #expect(store.lookups == 0)
    }
}
