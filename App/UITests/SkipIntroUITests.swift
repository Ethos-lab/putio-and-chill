import XCTest

/// Skip Intro and Go to Time in the app's player: the demo episode (Severance S2 E4) with `-demoIntro 5-40`, an intro
/// from 0:05 to 0:40 as if the server had marked it.
@MainActor
final class SkipIntroUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }

    /// Skip Intro shows inside the intro (even with the controls hidden); pressing it goes past 0:40 and it goes away.
    func testSkipIntroJumpsPastTheIntro() {
        let app = launch()
        let skip = app.buttons["Skip Intro"]
        XCTAssertTrue(skip.waitForExistence(timeout: 40), "Skip Intro shows once playback is inside the intro")
        sleep(1) // let it finish sliding in before the screenshot
        shot("skip-intro")
        skip.tap()
        XCTAssertTrue(skip.waitForNonExistence(timeout: 5), "Skip Intro goes once the intro is skipped")
        XCTAssertGreaterThanOrEqual(clock(app), 40, "the clock is past the intro's end")
    }

    /// Tapping the elapsed time asks for a time; 1:00 goes there. Something that isn't a time says how to type one.
    func testGoToTimeJumps() {
        let app = launch()
        _ = clock(app)
        app.buttons["Go to Time"].tap()
        let alert = app.alerts["Go to Time"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5), "Go to Time asks for a time")
        let field = alert.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 3))
        field.tap()
        field.typeText("soon")
        alert.buttons["Go"].tap()
        let again = app.alerts["Go to Time"]
        XCTAssertTrue(again.waitForExistence(timeout: 5), "an entry that isn't a time keeps it open")
        XCTAssertTrue(again.staticTexts["Type a time like 1:05:30, or 45 for 45 minutes."].exists, "and says how to type one")
        let retry = again.textFields.firstMatch
        retry.tap()
        retry.clearAndType("1:00")
        shot("go-to-time")
        again.buttons["Go"].tap()
        XCTAssertTrue(app.alerts["Go to Time"].waitForNonExistence(timeout: 5))
        XCTAssertGreaterThanOrEqual(clock(app), 60, "the clock is at 1:00 or later")
    }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoResetSettings", "-demoScreen", "player-episode", "-demoIntro", "5-40"]
        app.launch()
        let startOver = app.buttons["Start over"]
        XCTAssertTrue(startOver.waitForExistence(timeout: 20), "resume prompt before playback")
        startOver.tap()
        return app
    }

    /// The elapsed time, in seconds, from the Go to Time button (the controls are brought up if they're hidden).
    private func clock(_ app: XCUIApplication) -> Int {
        let time = app.buttons["Go to Time"]
        if !(time.exists && time.isHittable) {
            // Above the center transport: the video itself, which shows the controls.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap()
        }
        XCTAssertTrue(time.waitForExistence(timeout: 10), "the elapsed time shows with the controls")
        let value = (time.value as? String) ?? ""
        let elapsed = value.components(separatedBy: " ").first ?? ""
        let parts = elapsed.split(separator: ":").compactMap { Int($0) }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
}

private extension XCUIElement {
    func clearAndType(_ text: String) {
        if let current = value as? String, !current.isEmpty, current != placeholderValue {
            typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        typeText(text)
    }
}
