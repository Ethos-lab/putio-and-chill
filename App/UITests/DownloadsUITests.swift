import XCTest

@MainActor
final class DownloadsUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    /// Library → Manage opens Downloads; a finished download plays, and long-press offers device vs stream.
    func testDownloadsPagePlaysAndOffersChoice() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "library"]
        app.launch()
        let manage = app.buttons["Manage downloads"]
        XCTAssertTrue(manage.waitForExistence(timeout: 20))
        manage.tap()
        XCTAssertTrue(app.staticTexts["Downloads"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.switches["Play downloads when available"].exists)
        let play = app.buttons["Play Severance from this device"]
        XCTAssertTrue(play.exists)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "downloads"; shot.lifetime = .keepAlways; add(shot)

        play.tap()
        // This episode has a saved position, so the app asks first.
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume from'")).firstMatch
        if resume.waitForExistence(timeout: 5) { resume.tap() }
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 15), "player opens")
        app.buttons["Close"].tap()

        // The Library card's ⋯ menu offers device or stream.
        XCTAssertTrue(app.buttons["Home"].waitForExistence(timeout: 10))
        app.buttons["Library"].tap()
        let more = app.buttons["More for Severance"]
        XCTAssertTrue(more.waitForExistence(timeout: 10))
        more.tap()
        XCTAssertTrue(app.buttons["Stream from put.io"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Play from This Device"].exists)
        let menu = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); menu.name = "menu"; menu.lifetime = .keepAlways; add(menu)
    }

    // MARK: Build 61: fallback, deleted outside the app

    private var media: String { ProcessInfo.processInfo.environment["MEDIA_BASE"] ?? "http://127.0.0.1:8765" }

    /// Apple's stream download fails part-way (`-demoStreamFails`): the download carries on as the original file from
    /// the test server (the built-in player's), without ever showing a system error.
    func testFailingStreamDownloadFallsBackToTheOriginalFile() throws {
        try requireServer("h264_dts_nosubs.mkv")
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "download-file", "-demoPlayURL", "\(media)/h264_dts_nosubs.mkv",
                               "-demoStreamFails"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Downloads"].waitForExistence(timeout: 20))
        let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play ' AND label ENDSWITH ' from this device'"))
        // Severance (seeded) plus the test video once its original file is in.
        let deadline = Date().addingTimeInterval(90)
        while play.count < 2, Date() < deadline {
            XCTAssertFalse(rawErrorShown(app), "never a raw system error")
            XCTAssertFalse(app.staticTexts["Couldn't download. Tap to try again."].exists, "the original file is tried first")
            sleep(1)
        }
        XCTAssertEqual(play.count, 2, "the test video finished downloading")
        // The original file (≈ 89 MB) is on the device: the pretend stream download never writes anything.
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'MB'")).firstMatch.exists)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "fallback-original"; shot.lifetime = .keepAlways; add(shot)
    }

    /// A finished download whose files were deleted outside the app shows "Removed from this device", and Download
    /// Again brings it back with one tap.
    func testRemovedDownloadShowsAndDownloadsAgain() throws {
        let app = XCUIApplication()
        // A play URL makes the Simulator offer downloads (the pretend stream download doesn't fetch it).
        app.launchArguments = ["-demo", "-demoScreen", "downloads", "-demoPlayURL", "\(media)/h264_dts_nosubs.mkv",
                               "-demoRemovedDownload"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Removed from this device"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.buttons["Play Severance from this device"].exists)
        let again = app.buttons["Download Again"]
        XCTAssertTrue(again.exists)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "removed"; shot.lifetime = .keepAlways; add(shot)
        again.tap()
        XCTAssertTrue(app.buttons["Play Severance from this device"].waitForExistence(timeout: 20), "downloaded again")
        XCTAssertFalse(app.staticTexts["Removed from this device"].exists)
    }

    private func rawErrorShown(_ app: XCUIApplication) -> Bool {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'operation' OR label CONTAINS 'NSURLError' OR label CONTAINS 'Failed:'"))
            .firstMatch.exists
    }

    private func requireServer(_ file: String) throws {
        guard let url = URL(string: "\(media)/\(file)") else { throw XCTSkip("bad MEDIA_BASE") }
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
        if !ok { throw XCTSkip("test video server not running at \(media)") }
    }
}
