import Testing
@testable import AMDBKit

@Suite struct CreditsLearningTests {
    /// A 2600 s episode; by default its credits are expected at 2540 s (learned).
    let estimate = CreditsStart(seconds: 2510, source: .estimate)

    func sample(position: Double, startedAt: Double = 0, credits: CreditsStart? = CreditsStart(seconds: 2540, source: .learned),
                pressedNext: Bool = false, choseWatchCredits: Bool = false, isEpisode: Bool = true) -> Double? {
        CreditsLearning.sample(position: position, duration: 2600, playStartedAt: startedAt, credits: credits,
                               pressedNext: pressedNext, choseWatchCredits: choseWatchCredits, isEpisode: isEpisode)
    }

    @Test func nextPressedBeforeTheCreditsTeachesWhereItWas() {
        #expect(sample(position: 2500, pressedNext: true) == 2500)
        #expect(sample(position: 2500, credits: estimate, pressedNext: true) == 2500)
    }

    @Test func aCloseBeforeTheCreditsTeachesWhereItWas() {
        #expect(sample(position: 2500) == 2500)
    }

    @Test func moviesTeachNothing() {
        #expect(sample(position: 2500, pressedNext: true, isEpisode: false) == nil)
        #expect(sample(position: 2500, isEpisode: false) == nil)
    }

    @Test func watchCreditsTeachesNothing() {
        #expect(sample(position: 2500, pressedNext: true, choseWatchCredits: true) == nil)
        #expect(sample(position: 2580, choseWatchCredits: true) == nil)
    }

    @Test func nothingIsLearnedWithoutAStart() {
        #expect(sample(position: 2500, credits: nil) == nil)
    }

    @Test func aServerMarkerOrAChapterAlreadyKnows() {
        #expect(sample(position: 2500, credits: CreditsStart(seconds: 2540, source: .server)) == nil)
        #expect(sample(position: 2500, credits: CreditsStart(seconds: 2540, source: .chapter), pressedNext: true) == nil)
    }

    @Test func aResumeAndCloseTeachesNothing() {
        #expect(sample(position: 2505, startedAt: 2500) == nil)
        #expect(sample(position: 2504, startedAt: 2500, pressedNext: true) == nil)
        #expect(sample(position: 2506, startedAt: 2500) == 2506)
    }

    @Test func nextPressedOnTheCardTeachesNothing() {
        #expect(sample(position: 2540, pressedNext: true) == nil)
        #expect(sample(position: 2580, pressedNext: true) == nil)
        #expect(sample(position: 2539, pressedNext: true) == 2539)
    }

    @Test func aCloseJustAsTheCardAppearsTeachesNothing() {
        #expect(sample(position: 2540) == nil)
        #expect(sample(position: 2554) == nil)
        #expect(sample(position: 2510, credits: estimate) == nil)
    }

    @Test func aCloseWellIntoTheCreditsStillCounts() {
        #expect(sample(position: 2555) == 2555)
        #expect(sample(position: 2590) == 2590)
    }

    @Test func aLateCloseAfterTheEstimateStillCounts() {
        #expect(sample(position: 2524, credits: estimate) == nil)
        #expect(sample(position: 2525, credits: estimate) == 2525)
        #expect(sample(position: 2580, credits: estimate) == 2580)
    }
}
