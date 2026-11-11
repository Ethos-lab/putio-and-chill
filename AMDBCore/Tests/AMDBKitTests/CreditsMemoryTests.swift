import Foundation
import Testing
@testable import AMDBKit

@MainActor @Suite struct CreditsMemoryTests {
    private func memory() -> CreditsMemory { CreditsMemory(store: LocalStore(fileURL: nil)) }

    @Test func oneSampleIsNotEnough() {
        let m = memory()
        m.record(showTMDBID: 1, position: 2520, duration: 2600)
        #expect(m.learnedLength(showTMDBID: 1) == nil)
    }

    @Test func twoSamplesGiveTheirMean() {
        let m = memory()
        m.record(showTMDBID: 1, position: 2520, duration: 2600)
        m.record(showTMDBID: 1, position: 2510, duration: 2600)
        #expect(m.learnedLength(showTMDBID: 1) == 85)
    }

    @Test func onlyTheLastSixCount() {
        let m = memory()
        m.record(showTMDBID: 1, position: 2500, duration: 2600) // 100, dropped
        for length in [20.0, 30, 40, 50, 60, 70] { m.record(showTMDBID: 1, position: 2600 - length, duration: 2600) }
        #expect(m.learnedLength(showTMDBID: 1) == 45)
    }

    @Test func samplesOutsideTheWindowAreIgnored() {
        let m = memory()
        m.record(showTMDBID: 1, position: 2595, duration: 2600) // 5 s
        m.record(showTMDBID: 1, position: 1400, duration: 2700) // 1300 s of a 45-min episode
        m.record(showTMDBID: 1, position: 2300, duration: 2700) // 400 s, over 15% of... no: 15% = 405, kept
        m.record(showTMDBID: 1, position: 2290, duration: 2700) // 410 s, over 15%
        #expect(m.learnedLength(showTMDBID: 1) == nil)
        m.record(showTMDBID: 1, position: 2310, duration: 2700) // 390 s
        #expect(m.learnedLength(showTMDBID: 1) == 395)
    }

    @Test func valueSurvivesANewInstance() async {
        let url = FileManager.default.temporaryDirectory.appending(path: "amdb-\(UUID().uuidString)/state.json")
        let first = CreditsMemory(store: LocalStore(fileURL: url))
        first.record(showTMDBID: 7, position: 2520, duration: 2600)
        first.record(showTMDBID: 7, position: 2500, duration: 2600)
        await first.flush()
        let second = CreditsMemory(store: LocalStore(fileURL: url))
        #expect(second.learnedLength(showTMDBID: 7) == 90)
    }
}
