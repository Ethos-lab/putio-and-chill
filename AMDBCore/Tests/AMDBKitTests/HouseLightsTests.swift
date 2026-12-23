import Foundation
import Testing
@testable import AMDBKit

@MainActor
private final class FakeLights: LightControl {
    var lights: [String: LightState]
    var sets: [(id: String, state: LightState)] = []
    /// The lights of each home ("all lights off").
    var homes: [String: Set<String>] = [:]
    func allLights(inHome home: String?) async -> Set<String> {
        homes.count == 1 ? homes.values.first! : home.flatMap { homes[$0] } ?? []
    }
    init(_ lights: [String: LightState]) { self.lights = lights }
    func state(of id: String) async -> LightState? { lights[id] }
    func set(_ state: LightState, for id: String) async -> Bool {
        guard lights[id] != nil else { return false }
        lights[id] = state
        sets.append((id, state))
        return true
    }
}

@MainActor
private final class Clock {
    var now = Date(timeIntervalSince1970: 1_000_000)
    var slept: [Duration] = []
}

@MainActor
struct HouseLightsTests {
    private let clock = Clock()
    private let player = NSObject()

    private func on(_ brightness: Int?) -> LightState { LightState(isOn: true, brightness: brightness) }
    private let off = LightState(isOn: false, brightness: nil)

    private func director(_ lights: FakeLights, level: Int = 5, enabled: Bool = true) -> HouseLightsDirector {
        director(lights, HouseLightsSettings(enabled: enabled, lightIDs: Set(lights.lights.keys), level: level))
    }

    private func director(_ lights: FakeLights, _ settings: HouseLightsSettings) -> HouseLightsDirector {
        HouseLightsDirector(settings: settings,
                            control: lights,
                            sleep: { [clock] in clock.slept.append($0); clock.now += Double($0.components.seconds); await Task.yield() },
                            now: { [clock] in clock.now })
    }

    @Test func dimsOnPlayRaisesOnPauseAndGoesBackOnClose() async {
        let lights = FakeLights(["lamp": on(80)])
        let director = director(lights)
        director.opened(player)
        director.report(.playing, by: player); await director.settled()
        #expect(lights.lights["lamp"] == on(5))
        director.report(.paused, by: player); await director.settled()
        #expect(lights.lights["lamp"] == on(30))
        director.report(.playing, by: player); await director.settled()
        #expect(lights.lights["lamp"] == on(5))
        director.closed(player); await director.settled()
        #expect(lights.lights["lamp"] == on(80))
    }

    @Test func neverTurnsOnALightThatWasOffOrMakesOneBrighter() async {
        let lights = FakeLights(["off": LightState(isOn: false, brightness: 60), "low": on(3)])
        let director = director(lights, level: 20)
        director.opened(player)
        for phase in [HouseLightsDirector.Phase.playing, .paused, .credits] {
            director.report(phase, by: player); await director.settled()
        }
        director.closed(player); await director.settled()
        #expect(!lights.sets.contains { $0.id == "off" })
        #expect(lights.sets.allSatisfy { ($0.state.brightness ?? 0) <= 3 })
        #expect(lights.lights["low"] == on(3))
    }

    @Test func levelOffTurnsTheLightOff() async {
        let lights = FakeLights(["lamp": on(80)])
        let director = director(lights, level: 0)
        director.opened(player)
        director.report(.playing, by: player); await director.settled()
        #expect(lights.lights["lamp"]?.isOn == false)
        director.closed(player); await director.settled()
        #expect(lights.lights["lamp"] == on(80))
    }

    @Test func aLightThatCannotDimStaysOffThroughAPauseAndComesBackWithTheCredits() async {
        let lights = FakeLights(["switch": on(nil)])
        let director = director(lights)
        director.opened(player)
        director.report(.playing, by: player); await director.settled()
        #expect(lights.lights["switch"] == off)
        director.report(.paused, by: player); await director.settled()
        #expect(lights.lights["switch"] == off)
        director.report(.credits, by: player); await director.settled()
        #expect(lights.lights["switch"] == on(nil))
    }

    @Test func creditsRiseInStepsToWhereItWas() async {
        let lights = FakeLights(["lamp": on(65)])
        let director = director(lights)
        director.opened(player)
        director.report(.playing, by: player); await director.settled()
        lights.sets = []
        director.report(.credits, by: player); await director.settled()
        #expect(lights.sets.map { $0.state.brightness } == [15, 25, 35, 45, 55, 65])
        #expect(clock.slept.filter { $0 == .seconds(10) }.count == 5)
    }

    @Test func nextEpisodeKeepsTheLightsDimmed() async {
        let lights = FakeLights(["lamp": on(80)])
        let director = director(lights)
        let next = NSObject()
        director.opened(player)
        director.report(.playing, by: player); await director.settled()
        director.closed(player)
        director.opened(next)
        director.report(.playing, by: next); await director.settled()
        #expect(!lights.sets.contains { $0.state == on(80) })
        // The old player's late reports change nothing; the new one's close brings back the first brightness.
        director.report(.paused, by: player); director.closed(player); await director.settled()
        #expect(lights.lights["lamp"] == on(5))
        director.closed(next); await director.settled()
        #expect(lights.lights["lamp"] == on(80))
    }

    @Test func theNextPlayerNeverPlayingStillGoesBackOnItsClose() async {
        let lights = FakeLights(["lamp": on(80)])
        let director = director(lights)
        let next = NSObject()
        director.opened(player)
        director.report(.playing, by: player); await director.settled()
        director.closed(player)
        director.opened(next)
        director.closed(next); await director.settled()
        #expect(lights.lights["lamp"] == on(80))
    }

    @Test func aLightChangedByHandIsLeftAlone() async {
        let lights = FakeLights(["lamp": on(80), "other": on(80)])
        let director = director(lights)
        director.opened(player)
        director.report(.playing, by: player); await director.settled()
        clock.now += 60
        lights.lights["lamp"] = on(50)
        director.report(.paused, by: player); await director.settled()
        director.closed(player); await director.settled()
        #expect(lights.lights["lamp"] == on(50))
        #expect(lights.lights["other"] == on(80))
    }

    @Test func aLightStillFadingIsNotTakenForAChangeByHand() async {
        let lights = FakeLights(["lamp": on(80)])
        let director = director(lights)
        director.opened(player)
        director.report(.playing, by: player); await director.settled()
        lights.lights["lamp"] = on(40)   // on its way down
        director.closed(player)
        clock.now -= 3                   // the close delay's sleep brings it back to under 4 s since the dim
        await director.settled()
        #expect(lights.lights["lamp"] == on(80))
    }

    @Test func offOrTurnedOffMidPlay() async {
        let lights = FakeLights(["lamp": on(80)])
        let disabled = director(lights, enabled: false)
        disabled.opened(player)
        disabled.report(.playing, by: player); await disabled.settled()
        #expect(lights.sets.isEmpty)

        let director = director(lights)
        director.opened(player)
        director.report(.playing, by: player); await director.settled()
        director.settings.enabled = false; await director.settled()
        #expect(lights.lights["lamp"] == on(80))
    }

    @Test func leavingTheAppPausedGoesBackAndPlayingDimsAgain() async {
        let lights = FakeLights(["lamp": on(80)])
        let director = director(lights)
        director.opened(player)
        director.report(.playing, by: player); await director.settled()
        director.appLeft(); await director.settled()
        #expect(lights.lights["lamp"] == on(5))   // still playing (AirPlay, Picture in Picture)
        director.report(.paused, by: player); director.appLeft(); await director.settled()
        #expect(lights.lights["lamp"] == on(80))
        director.report(.playing, by: player); await director.settled()
        #expect(lights.lights["lamp"] == on(5))
    }

    @Test func allLightsOffTurnsOffTheWholeHomeAndPutsItBack() async {
        let before = ["lamp": on(80), "kitchen": on(100), "switch": on(nil), "hall": LightState(isOn: false, brightness: 40)]
        let lights = FakeLights(before)
        lights.homes = ["home": Set(before.keys)]
        // Only the lamp is picked: every light goes off, and only the lamp comes up on a pause.
        let director = director(lights, HouseLightsSettings(enabled: true, lightIDs: ["lamp"], level: 5, allOff: true))
        director.opened(player)
        director.report(.playing, by: player); await director.settled()
        #expect(lights.lights.values.allSatisfy { !$0.isOn })
        #expect(!lights.sets.contains { $0.id == "hall" })
        director.report(.paused, by: player); await director.settled()
        #expect(lights.lights["lamp"] == on(30))
        #expect(lights.lights["kitchen"]?.isOn == false)
        director.report(.playing, by: player); await director.settled()
        #expect(lights.lights["lamp"]?.isOn == false)
        director.closed(player); await director.settled()
        #expect(lights.lights == before)
    }

    @Test func allLightsOffNeedsNoPickedLightAndRisesWithTheCredits() async {
        let lights = FakeLights(["lamp": on(60)])
        lights.homes = ["home": ["lamp"]]
        let director = director(lights, HouseLightsSettings(enabled: true, allOff: true))
        director.opened(player)
        director.report(.playing, by: player); await director.settled()
        #expect(lights.lights["lamp"]?.isOn == false)
        lights.sets = []
        director.report(.credits, by: player); await director.settled()
        #expect(lights.sets.map { $0.state.brightness } == [10, 20, 30, 40, 50, 60])
    }

    @Test func allLightsOffNeverTouchesAnotherHome() async {
        let lights = FakeLights(["here": on(80), "cabin": on(80)])
        lights.homes = ["home": ["here"], "cabin": ["cabin"]]
        let unchosen = director(lights, HouseLightsSettings(enabled: true, allOff: true))
        unchosen.opened(player)
        unchosen.report(.playing, by: player); await unchosen.settled()
        #expect(lights.sets.isEmpty)   // two homes and none chosen: nothing is guessed
        let chosen = director(lights, HouseLightsSettings(enabled: true, allOff: true, homeID: "home"))
        chosen.opened(player)
        chosen.report(.playing, by: player); await chosen.settled()
        #expect(lights.lights["here"]?.isOn == false)
        #expect(lights.lights["cabin"] == on(80))
    }

    @Test func aPauseToldAfterTheAppLeftPutsEverythingBack() async {
        let lights = FakeLights(["lamp": on(80), "kitchen": on(60)])
        lights.homes = ["home": ["lamp", "kitchen"]]
        let director = director(lights, HouseLightsSettings(enabled: true, lightIDs: ["lamp"], allOff: true))
        director.opened(player)
        director.report(.playing, by: player); await director.settled()
        director.appLeft(); await director.settled()
        #expect(lights.lights["kitchen"]?.isOn == false)
        director.report(.paused, by: player); await director.settled()
        #expect(lights.lights == ["lamp": on(80), "kitchen": on(60)])
        // Back, and on with it; a pause on screen is the usual one again.
        director.appReturned()
        director.report(.playing, by: player); await director.settled()
        #expect(lights.lights["kitchen"]?.isOn == false)
        director.report(.paused, by: player); await director.settled()
        #expect(lights.lights["lamp"] == on(30))
        #expect(lights.lights["kitchen"]?.isOn == false)
    }

    @Test func creditsOnlyFromAFoundStartOrNearTheEnd() {
        typealias D = HouseLightsDirector
        let film = 7200.0
        let found = CreditsStart(seconds: 6600, source: .chapter), guess = CreditsStart(seconds: 6600, source: .estimate)
        #expect(D.phase(position: 6700, duration: film, isPlaying: true, credits: found) == .credits)
        #expect(D.phase(position: 6700, duration: film, isPlaying: false, credits: found) == .credits)
        #expect(D.phase(position: 6700, duration: film, isPlaying: true, credits: guess) == .playing)
        #expect(D.phase(position: 7081, duration: film, isPlaying: true, credits: guess) == .credits)
        #expect(D.phase(position: 1300, duration: 1380, isPlaying: true, credits: nil) == .playing)
        #expect(D.phase(position: 1355, duration: 1380, isPlaying: true, credits: nil) == .credits)
        #expect(D.phase(position: 0, duration: 0, isPlaying: false, credits: nil) == .paused)
    }

    @Test func settingsAreSavedPerDevice() throws {
        let defaults = try #require(UserDefaults(suiteName: "house-lights-\(UUID())"))
        #expect(HouseLightsSettings.load(from: defaults) == HouseLightsSettings())
        let saved = HouseLightsSettings(enabled: true, lightIDs: ["a", "b"], level: 10, allOff: true, homeID: "h")
        saved.save(to: defaults)
        #expect(HouseLightsSettings.load(from: defaults) == saved)
    }
}
