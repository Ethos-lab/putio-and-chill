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

    /// Only stops close to the end teach: 10 s to min(5% of the running time, 150 s) before it. A viewer who stops a
    /// 45-minute episode 5 minutes early teaches nothing (the card would otherwise come minutes early).
    @Test func samplesOutsideTheWindowAreIgnored() {
        let m = memory()
        m.record(showTMDBID: 1, position: 2595, duration: 2600) // 5 s
        m.record(showTMDBID: 1, position: 1400, duration: 2700) // 1300 s of a 45-min episode
        m.record(showTMDBID: 1, position: 2400, duration: 2700) // 300 s: 5 minutes early
        m.record(showTMDBID: 1, position: 2460, duration: 2700) // 240 s
        m.record(showTMDBID: 1, position: 2564, duration: 2700) // 136 s, over 5% (135 s)
        #expect(m.learnedLength(showTMDBID: 1) == nil)
        m.record(showTMDBID: 1, position: 2565, duration: 2700) // 135 s, inside 5%
        m.record(showTMDBID: 1, position: 2575, duration: 2700) // 125 s
        #expect(m.learnedLength(showTMDBID: 1) == 130)
    }

    /// A long episode: 5% is more than 150 s, so 150 s is the most that's kept.
    @Test func noSampleIsLongerThan150Seconds() {
        let m = memory()
        m.record(showTMDBID: 1, position: 6000 - 151, duration: 6000)
        m.record(showTMDBID: 1, position: 6000 - 160, duration: 6000)
        #expect(m.learnedLength(showTMDBID: 1) == nil)
        m.record(showTMDBID: 1, position: 6000 - 150, duration: 6000)
        m.record(showTMDBID: 1, position: 6000 - 140, duration: 6000)
        #expect(m.learnedLength(showTMDBID: 1) == 145)
    }

    /// Samples an older build kept from a wider window (up to 8 minutes) are passed over when read.
    @Test func olderLongSamplesAreIgnored() async {
        let url = FileManager.default.temporaryDirectory.appending(path: "amdb-\(UUID().uuidString)/state.json")
        let store = LocalStore(fileURL: url)
        await store.update { $0.creditsSamples = [1: [300, 240], 2: [300, 240, 100, 90], 3: [151, 400, 60, 70, 80]] }
        let m = CreditsMemory(store: LocalStore(fileURL: url))
        #expect(m.learnedLength(showTMDBID: 1) == nil)
        #expect(m.learnedLength(showTMDBID: 2) == 95)
        #expect(m.learnedLength(showTMDBID: 3) == 70)
        // A new sample joins the ones still kept.
        m.record(showTMDBID: 1, position: 2600, duration: 2700)
        m.record(showTMDBID: 1, position: 2590, duration: 2700)
        #expect(m.learnedLength(showTMDBID: 1) == 105)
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
