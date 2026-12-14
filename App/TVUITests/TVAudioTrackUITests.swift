import XCTest

/// Audio tracks on Apple TV. Apple's player (an MP4 with English stereo + Spanish 5.1) offers its own audio picker in
/// the transport bar; the built-in player (the same tracks in MKV with DTS) has the app's Audio menu. Needs the test
/// videos served locally (see BuiltInPlayerUITests in the iPhone tests); skipped when the server isn't running.
@MainActor
final class TVAudioTrackUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    private var base: String { ProcessInfo.processInfo.environment["MEDIA_BASE"] ?? "http://127.0.0.1:8765" }

    /// Apple's player keeps its own Audio picker in the transport bar (the app adds none): it lists both tracks, and
    /// choosing Spanish checks it.
    func testApplePlayerOffersItsAudioPicker() throws {
        try requireServer("multi_audio.mp4")
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player-url", "-demoPlayURL", "\(base)/multi_audio.mp4", "-demoResetSettings"]
        app.launch()
        sleep(14)
        let remote = XCUIRemote.shared
        // Pause (the bar shows), then up to its buttons: Subtitles, Go to Time, Sleep Timer, then Apple's Audio.
        remote.press(.playPause)
        sleep(2)
        remote.press(.up)
        sleep(1)
        let audio = app.cells["AVAudibleSettings"]
        XCTAssertTrue(audio.waitForExistence(timeout: 5), "Apple's player shows its Audio button")
        XCTAssertEqual(audio.label, "Audio")
        XCTAssertEqual(app.cells.matching(NSPredicate(format: "label == 'Audio'")).count, 1, "one Audio button, Apple's")
        // Focus starts on the first of the app's three items (Subtitles, Go to Time, Sleep Timer); Apple's Audio
        // comes after them. AVKit doesn't report focus on its own items, so a change to the app's items changes this
        // count (the test then fails at the menu below, not falsely passes).
        for _ in 0..<3 { remote.press(.right); usleep(500_000) }
        attach("tv-apple-audio-button")
        remote.press(.select)
        sleep(2)
        // Audio Adjustments (Reduce Loud Sounds, focused), then Audio Track: English (checked), Spanish.
        let english = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'English'")).firstMatch
        let spanish = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Spanish'")).firstMatch
        XCTAssertTrue(spanish.waitForExistence(timeout: 5), "lists Spanish")
        XCTAssertTrue(english.exists, "lists English")
        XCTAssertTrue(appleChecked(app, "English"), "the track playing is checked")
        XCTAssertFalse(appleChecked(app, "Spanish"))
        attach("tv-apple-audio-menu")
        remote.press(.down); usleep(500_000)
        remote.press(.down); usleep(500_000)
        remote.press(.select)
        sleep(2)
        // The menu closes on a choice: open it again.
        if !spanish.exists {
            remote.press(.select)
            sleep(2)
        }
        XCTAssertTrue(spanish.waitForExistence(timeout: 5))
        XCTAssertTrue(appleChecked(app, "Spanish"), "Spanish is checked")
        XCTAssertFalse(appleChecked(app, "English"))
        attach("tv-apple-audio-menu-after")
    }

    /// The built-in player's own Audio menu (swipe down): both tracks with language, name and channels; choosing
    /// Spanish checks it.
    func testBuiltInPlayerAudioMenu() throws {
        try requireServer("multi_audio.mkv")
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player-url", "-demoPlayURL", "\(base)/multi_audio.mkv", "-demoCodecs", "h264,dts",
                               "-demoResetSettings"]
        app.launch()
        sleep(14)
        let remote = XCUIRemote.shared
        remote.press(.down)
        sleep(2)
        let audio = app.buttons["Audio"]
        XCTAssertTrue(audio.waitForExistence(timeout: 5), "the panel has an Audio tab")
        focus(audio, with: .right)
        remote.press(.select)
        sleep(1)
        let english = app.buttons["English · Stereo"], spanish = app.buttons["Spanish · Commentary · 5.1"]
        XCTAssertTrue(english.waitForExistence(timeout: 5), "lists English · Stereo")
        XCTAssertTrue(spanish.exists, "lists Spanish · Commentary · 5.1")
        XCTAssertTrue(english.isSelected, "the track playing is checked")
        attach("tv-builtin-audio-menu")
        focus(spanish, with: .down)
        remote.press(.select)
        sleep(2)
        XCTAssertTrue(spanish.isSelected, "Spanish is checked")
        XCTAssertFalse(english.isSelected)
        attach("tv-builtin-audio-menu-after")
    }

    /// Apple's menu reads a checked row as "selected, Spanish" (with a checkmark image).
    private func appleChecked(_ app: XCUIApplication, _ name: String) -> Bool {
        app.cells.matching(NSPredicate(format: "label == %@", "selected, \(name)")).firstMatch.exists
    }

    /// Moves the focus with `direction` until `element` has it.
    private func focus(_ element: XCUIElement, with direction: XCUIRemote.Button) {
        for _ in 0..<10 where !element.hasFocus {
            XCUIRemote.shared.press(direction)
            usleep(500_000)
        }
        XCTAssertTrue(element.hasFocus, "focus reaches \(element.label)")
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
