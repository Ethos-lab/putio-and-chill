import XCTest

/// The built-in player on Apple TV (videos Apple's player can't play), driven with the Siri Remote. Needs the test
/// videos served locally (see BuiltInPlayerUITests in the iPhone tests); skipped when the server isn't running.
@MainActor
final class TVBuiltInPlayerUITests: XCTestCase {
    private var base: String { ProcessInfo.processInfo.environment["MEDIA_BASE"] ?? "http://127.0.0.1:8765" }

    /// Click pauses (the bar shows), right skips, swipe down opens Subtitles / Audio / Speed with the file's own
    /// subtitle track, Menu backs out of the panel and then closes the player.
    func testRemoteDrivesTheBuiltInPlayer() throws {
        try requireServer("h264_dts.mkv")
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player-url", "-demoPlayURL", "\(base)/h264_dts.mkv", "-demoCodecs", "h264,dts"]
        app.launch()
        sleep(14)
        attach("tv-builtin-1-playing")
        let remote = XCUIRemote.shared
        remote.press(.playPause)
        sleep(2)
        attach("tv-builtin-2-paused-bar")
        remote.press(.right)
        remote.press(.right)
        sleep(2)
        attach("tv-builtin-3-skipped")
        remote.press(.down)
        sleep(2)
        attach("tv-builtin-4-menus")
        XCTAssertTrue(app.buttons["Subtitles"].exists || app.staticTexts["Subtitles"].exists, "the menus panel opens")
        // Down into the Subtitles list (grouped by language), to the file's own track: "English" over "In the File".
        // "English (from the file)", also "In the File", is put.io's copy of it.
        let english = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH 'English' AND label CONTAINS 'In the File' AND NOT (label CONTAINS 'from the file')")).firstMatch
        XCTAssertTrue(english.waitForExistence(timeout: 5), "the file's own subtitle track is offered")
        for _ in 0..<10 where !english.hasFocus {
            remote.press(.down)
            usleep(400_000)
        }
        XCTAssertTrue(english.hasFocus)
        remote.press(.select)
        sleep(1)
        remote.press(.menu)
        sleep(1)
        remote.press(.playPause)
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Embedded subtitle line'")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 15), "the embedded subtitle shows")
        attach("tv-builtin-5-embedded-subtitle")
        remote.press(.menu)
        sleep(3)
        XCTAssertFalse(line.exists, "Menu closes the player")
        attach("tv-builtin-6-closed")
    }

    /// The same Timing panel as Apple's player: with put.io's French track on, Timing in the swipe-down panel opens it;
    /// −5 twice leaves it open reading "−10.0 s", and Menu closes it, back to the playing video.
    func testTimingPanelOnTheBuiltInPlayer() throws {
        try requireServer("h264_dts.mkv")
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player-url", "-demoPlayURL", "\(base)/h264_dts.mkv", "-demoCodecs", "h264,dts",
                               "-demoSubtitleLanguages", "fr,en", "-demoResetSettings"]
        app.launch()
        sleep(14)
        let remote = XCUIRemote.shared
        remote.press(.down)
        sleep(2)
        let timing = app.buttons["Timing"]
        XCTAssertTrue(timing.waitForExistence(timeout: 5), "Timing is in the panel while put.io's French track shows")
        for _ in 0..<6 where !timing.hasFocus {
            remote.press(timing.frame.minX > (app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch.frame.minX) ? .right : .up)
            usleep(400_000)
        }
        XCTAssertTrue(timing.hasFocus)
        remote.press(.select)
        let offset = app.staticTexts["timing-offset"]
        XCTAssertTrue(offset.waitForExistence(timeout: 5), "the Timing panel opens")
        XCTAssertTrue(app.buttons["timing-step--5"].hasFocus, "focus starts on −5 s")
        remote.press(.select); sleep(1)
        remote.press(.select); sleep(1)
        XCTAssertTrue(offset.exists, "still open after two steps")
        XCTAssertEqual(offset.label, "−10.0 s")
        attach("tv-builtin-timing-after-two-steps")
        remote.press(.menu); sleep(2)
        XCTAssertFalse(offset.exists, "Menu closes the panel")
        XCTAssertEqual(app.state, .runningForeground, "and only the panel")
        attach("tv-builtin-timing-closed")
    }

    /// Play/Pause pauses (the clock stops) and plays again (it moves): one toggle per press, never two.
    func testPlayPauseButtonPausesAndPlays() throws {
        try requireServer("h264_dts.mkv")
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player-url", "-demoPlayURL", "\(base)/h264_dts.mkv", "-demoCodecs", "h264,dts"]
        app.launch()
        sleep(14)
        let remote = XCUIRemote.shared
        remote.press(.playPause)
        sleep(2)
        let paused = clock(app)
        sleep(3)
        remote.press(.up) // the bar (it fades while paused too), to read the clock
        sleep(1)
        XCTAssertEqual(clock(app), paused, "Play/Pause paused the video")
        attach("tv-builtin-playpause-paused")
        remote.press(.playPause)
        sleep(3)
        remote.press(.up)
        sleep(1)
        XCTAssertNotEqual(clock(app), paused, "Play/Pause played it again")
        remote.press(.playPause)
        sleep(2)
        let pausedAgain = clock(app)
        sleep(3)
        remote.press(.up)
        sleep(1)
        XCTAssertEqual(clock(app), pausedAgain, "and paused it a second time")
    }

    /// Paused, the bar fades after a few seconds (as YouTube's does), leaving the still picture; up brings it back,
    /// still paused.
    func testPausedBarFades() throws {
        try requireServer("h264_dts.mkv")
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player-url", "-demoPlayURL", "\(base)/h264_dts.mkv", "-demoCodecs", "h264,dts"]
        app.launch()
        sleep(14)
        let remote = XCUIRemote.shared
        remote.press(.playPause)
        sleep(1)
        let paused = clock(app)
        XCTAssertNotNil(paused, "pausing shows the bar")
        sleep(7)
        XCTAssertNil(clock(app), "the bar fades while paused")
        attach("tv-builtin-paused-bar-faded")
        remote.press(.up)
        sleep(1)
        XCTAssertEqual(clock(app), paused, "up brings the bar back, still paused")
    }

    /// A file with no subtitles of its own: the Subtitles list holds still while you're in it. Focus on a row stays
    /// there (it used to be rebuilt every 3 s with new rows, so focus jumped while scrolling).
    func testSubtitlesPanelHoldsStill() throws {
        try requireServer("h264_dts_nosubs.mkv")
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player-url", "-demoPlayURL", "\(base)/h264_dts_nosubs.mkv", "-demoCodecs", "h264,dts"]
        app.launch()
        sleep(12)
        let remote = XCUIRemote.shared
        remote.press(.down)
        sleep(2)
        let size = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Size'")).firstMatch
        XCTAssertTrue(size.waitForExistence(timeout: 5), "the Subtitles list shows its Style rows")
        for _ in 0..<12 where !size.hasFocus {
            remote.press(.down)
            usleep(400_000)
        }
        XCTAssertTrue(size.hasFocus, "focus reaches Size")
        attach("tv-builtin-panel-size-focused")
        sleep(8)
        XCTAssertTrue(size.hasFocus, "focus is still on Size 8 s later")
        attach("tv-builtin-panel-after-wait")
        // Select steps the size ("Size: Large" → the next one): the row changes its title but keeps focus.
        let before = size.label
        remote.press(.select)
        sleep(2)
        XCTAssertNotEqual(size.label, before, "the size stepped")
        XCTAssertTrue(size.hasFocus, "focus stays on the Size row")
    }

    /// The elapsed time on the player's bar ("0:14").
    private func clock(_ app: XCUIApplication) -> String? {
        let clock = app.staticTexts.matching(NSPredicate(format: "label MATCHES '^[0-9]+:[0-9]{2}(:[0-9]{2})?$'")).firstMatch
        return clock.exists ? clock.label : nil
    }

    private func requireServer(_ file: String) throws {
        guard let url = URL(string: "\(base)/\(file)") else { throw XCTSkip("bad MEDIA_BASE") }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 3
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var ok = false
        URLSession.shared.dataTask(with: request) { _, response, _ in
            ok = (response as? HTTPURLResponse)?.statusCode == 200
            semaphore.signal()
        }.resume()
        semaphore.wait()
        if !ok { throw XCTSkip("test video server not running at \(base)") }
    }

    private func attach(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let shot = XCTAttachment(screenshot: screenshot); shot.name = name; shot.lifetime = .keepAlways; add(shot)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}
