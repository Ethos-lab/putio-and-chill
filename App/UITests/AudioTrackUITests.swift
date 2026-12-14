import XCTest

/// The player's Audio button: only with more than one audio track, a menu of the tracks (language, name, channels),
/// the one playing checked. Needs the test videos served locally (see BuiltInPlayerUITests): multi_audio.mkv and
/// multi_audio.mp4 (English stereo + Spanish 5.1, called "Commentary" in the MKV), and h264_dts_nosubs.mkv (one
/// track). Skipped when the server isn't running.
@MainActor
final class AudioTrackUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    private var base: String { ProcessInfo.processInfo.environment["MEDIA_BASE"] ?? "http://127.0.0.1:8765" }
    private var device: String { UIDevice.current.userInterfaceIdiom == .pad ? "ipad" : "iphone" }

    /// MKV with DTS: the built-in player plays it and offers both tracks.
    func testBuiltInPlayerAudioMenu() throws {
        try requireServer("multi_audio.mkv")
        let app = launch("multi_audio.mkv", codecs: "h264,dts")
        try chooseSecondTrack(app, first: "English · Stereo", second: "Spanish · Commentary · 5.1", shots: "\(device)-builtin")
    }

    /// MP4 (AAC stereo + AAC 5.1, 6 channels): Apple's player plays it, and its tracks come from the media selection.
    func testApplePlayerAudioMenu() throws {
        try requireServer("multi_audio.mp4")
        let app = launch("multi_audio.mp4")
        try chooseSecondTrack(app, first: "English · Stereo", second: "Spanish · 5.1", shots: "\(device)-apple")
    }

    /// The controls hide again a few seconds after the menu closes: after a choice, and after closing it untouched.
    func testControlsHideAfterTheAudioMenu() throws {
        try requireServer("multi_audio.mp4")
        let app = launch("multi_audio.mp4")
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 20))
        let audio = app.buttons["Audio"]
        for _ in 0..<20 where !audio.exists {
            sleep(1)
            showControls(app)
        }
        XCTAssertTrue(audio.exists, "the Audio button shows with two tracks")

        // Choose a track: the controls hide.
        openAudio(app)
        let spanish = app.buttons["Spanish · 5.1"]
        XCTAssertTrue(spanish.waitForExistence(timeout: 5))
        sleep(5)
        // (The open menu covers the rest, so nothing else is hittable: the controls are there, and the menu with them.)
        XCTAssertTrue(app.buttons["Close"].exists, "the controls stay up while the menu is open")
        XCTAssertTrue(spanish.exists, "the menu stays open")
        spanish.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(6)
        XCTAssertFalse(app.buttons["Close"].exists, "the controls hide after a choice")

        // Close the menu without choosing: they hide too.
        openAudio(app)
        XCTAssertTrue(app.buttons["English · Stereo"].waitForExistence(timeout: 5))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.2)).tap()
        sleep(6)
        XCTAssertFalse(app.buttons["Close"].exists, "the controls hide after the menu closes")
    }

    /// One audio track: no Audio button (Subtitles still there).
    func testNoAudioButtonWithOneTrack() throws {
        try requireServer("h264_dts_nosubs.mkv")
        let app = launch("h264_dts_nosubs.mkv", codecs: "h264,dts")
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 20))
        sleep(10)
        showControls(app)
        XCTAssertTrue(app.buttons["Subtitles"].exists)
        XCTAssertFalse(app.buttons["Audio"].exists, "no Audio button with one track")
        shot("\(device)-one-track-no-audio")
    }

    // MARK: Helpers

    /// The Audio button shows; its menu lists both tracks with the first checked; choosing the second checks it.
    private func chooseSecondTrack(_ app: XCUIApplication, first: String, second: String, shots: String) throws {
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 20))
        let audio = app.buttons["Audio"]
        // The tracks are known once the video loads.
        for _ in 0..<20 where !audio.exists {
            sleep(1)
            showControls(app)
        }
        XCTAssertTrue(audio.exists, "the Audio button shows with two tracks")
        XCTAssertEqual(audio.value as? String, first, "the first track plays")
        // Right after Subtitles, on the same row.
        let subtitles = app.buttons["Subtitles"]
        XCTAssertTrue(subtitles.exists)
        XCTAssertEqual(subtitles.frame.midY, audio.frame.midY, accuracy: 30)
        XCTAssertGreaterThanOrEqual(audio.frame.minX, subtitles.frame.maxX, "Audio comes after Subtitles")
        XCTAssertLessThan(audio.frame.minX - subtitles.frame.maxX, 30, "with nothing between them")
        shot("\(shots)-audio-button")

        openAudio(app)
        let firstRow = app.buttons[first], secondRow = app.buttons[second]
        XCTAssertTrue(firstRow.waitForExistence(timeout: 5), "lists \(first)")
        XCTAssertTrue(secondRow.exists, "lists \(second)")
        XCTAssertTrue(firstRow.isSelected, "the track playing is checked")
        XCTAssertFalse(secondRow.isSelected)
        shot("\(shots)-audio-menu")
        // A plain tap on the row (XCUITest's scroll-to-visible retries for minutes on a menu row in landscape).
        secondRow.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        sleep(2)

        showControls(app)
        XCTAssertEqual(app.buttons["Audio"].value as? String, second, "the chosen track plays")
        openAudio(app)
        XCTAssertTrue(app.buttons[second].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons[second].isSelected, "the chosen track is checked")
        XCTAssertFalse(app.buttons[first].isSelected)
        shot("\(shots)-audio-menu-after")
        XCTAssertFalse(failureShown(app))
    }

    private func openAudio(_ app: XCUIApplication) {
        showControls(app)
        let audio = app.buttons["Audio"]
        if !audio.isHittable {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
            _ = audio.waitForExistence(timeout: 3)
        }
        audio.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    private func launch(_ file: String, codecs: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player-url", "-demoPlayURL", "\(base)/\(file)", "-demoResetSettings"]
            + (codecs.map { ["-demoCodecs", $0] } ?? [])
        app.launch()
        return app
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

    private func showControls(_ app: XCUIApplication) {
        if !app.buttons["Close"].isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap() }
        _ = app.buttons["Close"].waitForExistence(timeout: 3)
    }

    private func failureShown(_ app: XCUIApplication) -> Bool {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS \"couldn't\" OR label CONTAINS \"isn't ready\"")).firstMatch.exists
    }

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
}
