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

    /// Skip intros automatically, resuming at 29:05 in an episode whose intro starts at 0:00, in Apple's player
    /// (`-demoStream`): it reports 0:00 until the seek to 29:05 lands (`-demoSlowStart` holds that back 3 s after the
    /// stream is ready, as on a slow connection), and that must not count as being inside the intro. The resume
    /// stands, and "Intro skipped" doesn't show (watched until a few seconds past 29:05: at the credits, Next Episode
    /// plays the next one, whose intro is skipped).
    func testAutoSkipLeavesAResumeAlone() {
        let app = launch(intro: "0-60", skipIntros: true, resume: true, stream: true, slowStart: true)
        let skipped = introSkipped(app)
        // Long enough for the stream to start, the intro lookup and the late resume seek; not for Next Episode.
        XCTAssertFalse(skipped.waitForExistence(timeout: 9), "a resume isn't inside the intro: nothing is skipped")
        XCTAssertGreaterThanOrEqual(clock(app), 29 * 60 + 5, "the clock stays at the resume point or later")
        XCTAssertFalse(skipped.exists, "and \"Intro skipped\" still hasn't shown")
    }

    /// Skip intros automatically, from the start in Apple's player: the intro (0:00 to 1:00) is skipped once, "Intro
    /// skipped" shows, and the clock is past 1:00.
    func testAutoSkipSkipsTheIntroFromTheStart() {
        let app = launch(intro: "0-60", skipIntros: true, stream: true)
        let skipped = introSkipped(app)
        XCTAssertTrue(skipped.waitForExistence(timeout: 40), "the intro is skipped automatically")
        shot("intro-skipped")
        XCTAssertGreaterThanOrEqual(clock(app), 60, "the clock is past the intro's end")
    }

    private func launch(intro: String = "5-40", skipIntros: Bool = false, resume: Bool = false, stream: Bool = false,
                        slowStart: Bool = false) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoResetSettings", "-demoScreen", "player-episode", "-demoIntro", intro]
        if skipIntros { app.launchArguments.append("-demoSkipIntros") }
        if stream { app.launchArguments.append("-demoStream") }
        if slowStart { app.launchArguments.append("-demoSlowStart") }
        app.launch()
        let startOver = app.buttons["Start over"]
        XCTAssertTrue(startOver.waitForExistence(timeout: 20), "resume prompt before playback")
        if resume {
            let resumeButton = app.buttons["Resume from 29:05"]
            XCTAssertTrue(resumeButton.exists, "the prompt offers the saved position")
            resumeButton.tap()
        } else {
            startOver.tap()
        }
        return app
    }

    /// The notice after the automatic skip (a label, not a button).
    private func introSkipped(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Intro skipped")).firstMatch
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
