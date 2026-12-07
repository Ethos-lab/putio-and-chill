import XCTest

/// Skip Intro and Go to Time on Apple TV, in both players. The built-in player plays the local 2-minute test video
/// (see TVBuiltInPlayerUITests; skipped when its server isn't running, or doesn't answer Range requests, which
/// seeking needs: set MEDIA_BASE) as a demo episode, with `-demoIntro 5-40`: an intro from 0:05 to 0:40 as if the
/// server had marked it. Apple's player plays the demo episode
/// (`-demoScreen player`, Apple's sample stream, so it needs the network).
@MainActor
final class TVSkipIntroUITests: XCTestCase {
    private var base: String { ProcessInfo.processInfo.environment["MEDIA_BASE"] ?? "http://127.0.0.1:8765" }

    override func setUp() async throws { continueAfterFailure = false }

    /// The built-in player: the Skip Intro pill shows inside the intro; Select skips past 0:40 and it goes away.
    func testSkipIntroOnTheBuiltInPlayer() throws {
        try requireServer("h264_dts.mkv")
        try requireRanges("h264_dts.mkv")
        let app = launchBuiltIn(intro: true)
        let skip = skipIntro(in: app)
        XCTAssertTrue(skip.waitForExistence(timeout: 40), "Skip Intro shows once playback is inside the intro")
        sleep(1)
        attach("tv-skip-intro-builtin")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(skip.waitForNonExistence(timeout: 5), "Skip Intro goes once the intro is skipped")
        XCTAssertGreaterThanOrEqual(seconds(clock(app, atLeast: 40)), 40, "Select skipped to the intro's end")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// The built-in player: Go to Time in the swipe-down panel opens a panel; typing 1:00 goes there.
    func testGoToTimeOnTheBuiltInPlayer() throws {
        try requireServer("h264_dts.mkv")
        try requireRanges("h264_dts.mkv")
        let app = launchBuiltIn(intro: false)
        sleep(14)
        let remote = XCUIRemote.shared
        remote.press(.down)
        sleep(2)
        let goToTime = app.buttons["Go to Time"]
        XCTAssertTrue(goToTime.waitForExistence(timeout: 5), "Go to Time is in the panel")
        for _ in 0..<8 where !goToTime.hasFocus {
            let focused = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
            remote.press(goToTime.frame.minX > focused.frame.minX && abs(goToTime.frame.midY - focused.frame.midY) < 20 ? .right : .up)
            usleep(400_000)
        }
        XCTAssertTrue(goToTime.hasFocus)
        remote.press(.select)
        let field = app.textFields["go-to-time-field"]
        XCTAssertTrue(field.waitForExistence(timeout: 5), "the Go to Time panel opens")
        XCTAssertTrue(app.staticTexts["Type 1:05:30, or 45 for 45 minutes. Menu to close."].exists, "with its hint")
        sleep(1)
        attach("tv-go-to-time-panel")
        // The field has focus: a click brings up the keyboard.
        remote.press(.select)
        sleep(2)
        app.typeText("1:00")
        sleep(1)
        attach("tv-go-to-time-typed")
        // The keyboard's Done submits it.
        let done = app.buttons.matching(NSPredicate(format: "label ==[c] 'done'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 3), "the keyboard has Done")
        for _ in 0..<6 where !done.hasFocus {
            remote.press(.down)
            usleep(400_000)
        }
        XCTAssertTrue(done.hasFocus)
        remote.press(.select)
        XCTAssertTrue(field.waitForNonExistence(timeout: 8), "a valid time closes the panel")
        sleep(1)
        let now = seconds(clock(app, atLeast: 60))
        XCTAssertGreaterThanOrEqual(now, 60, "playback went to 1:00")
        XCTAssertLessThan(now, 75, "and not further than a few seconds on")
    }

    /// Apple's player: the Skip Intro contextual action shows inside the intro, and a click skips it. AVKit's own
    /// controls don't reach the accessibility tree once they've hidden, so this reads the clock from the transport
    /// bar while paused and checks the skip by where playback is (an intro from 0:05 to 3:20 here, so a slow start of
    /// the network stream still finds playback inside it).
    func testSkipIntroOnApplesPlayer() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player", "-demoIntro", "5-200", "-demoResetSettings"]
        app.launch()
        let elapsed = app.descendants(matching: .any)["AXElapsedTime"]
        XCTAssertTrue(elapsed.waitForExistence(timeout: 30), "Apple's player is up")
        let remote = XCUIRemote.shared
        // Into the intro: paused, the bar shows where playback is.
        var position = 0
        for _ in 0..<8 {
            sleep(6)
            remote.press(.playPause)
            sleep(2)
            position = appleSeconds(elapsed.label)
            remote.press(.playPause)
            if position >= 6 { break }
        }
        XCTAssertTrue((6..<190).contains(position), "playing inside the intro (at \(position) s)")
        // The bar hides after a few seconds of playing; Skip Intro stays, with focus.
        sleep(7)
        attach("tv-skip-intro-apple")
        remote.press(.select)
        sleep(3)
        remote.press(.playPause)
        sleep(2)
        let after = appleSeconds(elapsed.label)
        attach("tv-skip-intro-apple-skipped")
        XCTAssertGreaterThanOrEqual(after, 200, "a click on Skip Intro went to the intro's end (at \(after) s)")
    }

    /// "01:05" or "1:02:03" (Apple's player's elapsed time) in seconds.
    private func appleSeconds(_ label: String) -> Int {
        label.split(separator: ":").compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }.reduce(0) { $0 * 60 + $1 }
    }

    // MARK: Helpers

    private func launchBuiltIn(intro: Bool) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player-url", "-demoPlayURL", "\(base)/h264_dts.mkv", "-demoCodecs", "h264,dts",
                               "-demoResetSettings"] + (intro ? ["-demoIntro", "5-40"] : [])
        app.launch()
        return app
    }

    /// Skip Intro: the built-in player's pill, or Apple's player's contextual action.
    private func skipIntro(in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Skip Intro'")).firstMatch
    }

    /// The elapsed time on the built-in player's bar ("0:41"), bringing the bar up first. With `atLeast`, waits up to
    /// 10 s for a seek to land there (the clock shows where playback is, once the seek is done).
    private func clock(_ app: XCUIApplication, atLeast: Int = 0) -> String {
        let label = app.staticTexts.matching(NSPredicate(format: "label MATCHES '^[0-9]+:[0-9]{2}(:[0-9]{2})?$'")).firstMatch
        for _ in 0..<20 {
            if !label.exists {
                XCUIRemote.shared.press(.up)
                _ = label.waitForExistence(timeout: 3)
            }
            if label.exists, seconds(label.label) >= atLeast { break }
            usleep(500_000)
        }
        return label.exists ? label.label : ""
    }

    private func seconds(_ clock: String) -> Int {
        clock.split(separator: ":").compactMap { Int($0) }.reduce(0) { $0 * 60 + $1 }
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

    /// Seeking in the built-in player reads the file from where it jumps to: the server must answer Range requests
    /// (Python's plain `http.server` doesn't; any real media server does).
    private func requireRanges(_ file: String) throws {
        guard let url = URL(string: "\(base)/\(file)") else { throw XCTSkip("bad MEDIA_BASE") }
        var request = URLRequest(url: url)
        request.setValue("bytes=0-99", forHTTPHeaderField: "Range")
        request.timeoutInterval = 3
        let semaphore = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var ok = false
        URLSession.shared.dataTask(with: request) { _, response, _ in
            ok = (response as? HTTPURLResponse)?.statusCode == 206
            semaphore.signal()
        }.resume()
        semaphore.wait()
        if !ok { throw XCTSkip("the test video server at \(base) doesn't answer Range requests, so seeking can't be tested") }
    }

    private func attach(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let shot = XCTAttachment(screenshot: screenshot); shot.name = name; shot.lifetime = .keepAlways; add(shot)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}
