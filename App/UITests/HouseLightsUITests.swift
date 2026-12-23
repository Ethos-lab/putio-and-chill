import XCTest

/// House Lights with a pretend home (`-demoLights`): picked in Settings, then a video plays, pauses and closes. The
/// lights' changes are logged ("HouseLights demo: …").
@MainActor
final class HouseLightsUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    func testPickLightsThenPlayPauseClose() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoLights", "-demoScreen", "settings"]
        app.launch()
        let row = app.buttons["settings-house-lights"].firstMatch
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let enabled = app.switches["house-lights-enabled"].firstMatch
        XCTAssertTrue(enabled.waitForExistence(timeout: 5))
        if enabled.value as? String == "0" { flip(enabled) }
        let all = app.switches["All lights here"].firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 5), "a room with two lights offers all of them")
        if all.value as? String == "0" { flip(all) }
        XCTAssertEqual(app.switches["Sofa Lamp"].firstMatch.value as? String, "1")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "house-lights"; shot.lifetime = .keepAlways
        add(shot)
        // All lights off: the kitchen (not chosen) goes off with the others when the video plays.
        let allOff = app.switches["house-lights-all-off"].firstMatch
        XCTAssertTrue(allOff.waitForExistence(timeout: 5))
        if allOff.value as? String == "0" { flip(allOff) }
        XCTAssertEqual(allOff.value as? String, "1")
        let offShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        offShot.name = "house-lights-all-off"; offShot.lifetime = .keepAlways
        add(offShot)
        app.terminate()

        app.launchArguments = ["-demo", "-demoLights", "-demoScreen", "player"]
        app.launch()
        let startOver = app.buttons["Start over"]
        XCTAssertTrue(startOver.waitForExistence(timeout: 20))
        startOver.tap()
        sleep(8)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        let pause = app.buttons["Pause"]
        XCTAssertTrue(pause.waitForExistence(timeout: 4))
        pause.tap()
        sleep(3)
        let close = app.buttons["Close"]
        if !close.exists { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap() }
        XCTAssertTrue(close.waitForExistence(timeout: 4))
        close.tap()
        sleep(6)
    }

    /// A Form's switch: tapped on the switch itself (the row's middle does nothing).
    private func flip(_ toggle: XCUIElement) {
        toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
    }
}
