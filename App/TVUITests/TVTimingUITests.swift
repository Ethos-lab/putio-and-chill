import XCTest

/// Timing in the transport bar, next to Subtitles: it opens our panel over the video, −5 twice leaves the panel open
/// reading "−10.0 s", Reset goes back to "In sync", and Menu closes it.
@MainActor
final class TVTimingUITests: XCTestCase {
    func testTimingPanelStaysOpenAcrossSteps() throws {
        let app = XCUIApplication()
        // French then English preferred: the demo's French put.io track turns on by itself, so Timing shows.
        app.launchArguments = ["-demo", "-demoScreen", "player", "-demoSubtitleLanguages", "fr,en", "-demoResetSettings"]
        app.launch()
        sleep(8)
        let remote = XCUIRemote.shared
        remote.press(.playPause); sleep(2)
        remote.press(.up); sleep(1)
        attach("timing-1-bar")
        remote.press(.right); sleep(1)          // Subtitles → Timing
        remote.press(.select); sleep(2)
        attach("timing-2-open")
        let offset = app.staticTexts["timing-offset"]
        XCTAssertTrue(offset.waitForExistence(timeout: 5), "the Timing panel opens")
        XCTAssertEqual(offset.label, "In sync")
        XCTAssertTrue(app.buttons["timing-step--5"].hasFocus, "focus starts on −5 s")
        // Playback goes on under the panel (it was paused to bring up the bar): the clock moves between the shots.
        remote.press(.playPause); sleep(2)
        remote.press(.select); sleep(1)
        XCTAssertEqual(offset.label, "−5.0 s")
        remote.press(.select); sleep(1)
        XCTAssertTrue(offset.exists, "still open after two steps")
        XCTAssertEqual(offset.label, "−10.0 s")
        attach("timing-3-after-two-steps")
        for _ in 0..<6 { remote.press(.right); usleep(500_000) }   // to Reset
        XCTAssertTrue(app.buttons["timing-reset"].hasFocus)
        remote.press(.select); sleep(1)
        XCTAssertEqual(offset.label, "In sync")
        attach("timing-4-reset")
        remote.press(.menu); sleep(2)
        XCTAssertFalse(offset.exists, "Menu closes the panel")
        XCTAssertEqual(app.state, .runningForeground, "and only the panel")
        attach("timing-5-closed")
    }

    private func attach(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let shot = XCTAttachment(screenshot: screenshot); shot.name = name; shot.lifetime = .keepAlways; add(shot)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}
