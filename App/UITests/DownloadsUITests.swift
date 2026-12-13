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

        // The Library's "On this device" card is a show (one episode): the hold menu offers the title and removal.
        XCTAssertTrue(app.buttons["Home"].waitForExistence(timeout: 10))
        app.buttons["Library"].tap()
        let card = app.buttons["on-this-device-tv-200"]
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        card.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Go to Show"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Remove All Downloads"].exists)
        let menu = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); menu.name = "menu"; menu.lifetime = .keepAlways; add(menu)
    }

    // MARK: Build 61: fallback, deleted outside the app

    private var media: String { ProcessInfo.processInfo.environment["MEDIA_BASE"] ?? "http://127.0.0.1:8765" }

    /// Apple's stream download fails part-way (`-demoStreamFails`): the download carries on as the original file from
    /// the test server (the built-in player's). The test video's card only ever says what a download should: its name,
    /// waiting, downloading, its size; never a failure or a system error.
    func testFailingStreamDownloadFallsBackToTheOriginalFile() throws {
        try requireServer("h264_dts_nosubs.mkv")
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "download-file", "-demoPlayURL", "\(media)/h264_dts_nosubs.mkv",
                               "-demoStreamFails"]
        app.launch()
        // The demo's test video is file 7777.
        let card = app.otherElements["download-group-file-7777"]
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        let play = card.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play ' AND label ENDSWITH ' from this device'")).firstMatch
        let deadline = Date().addingTimeInterval(90)
        while !play.exists, Date() < deadline {
            for text in texts(in: card) { XCTAssertTrue(isDownloadText(text), "unexpected text on the card: \(text)") }
            sleep(1)
        }
        XCTAssertTrue(play.exists, "the test video finished downloading")
        // The original file (≈ 89 MB) is on the device: the pretend stream download never writes anything.
        XCTAssertTrue(texts(in: card).contains { $0.hasSuffix(" MB") }, "\(texts(in: card))")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "fallback-original"; shot.lifetime = .keepAlways; add(shot)
    }

    /// The static texts inside an element now (a snapshot: nothing goes stale while it's read).
    private func texts(in element: XCUIElement) -> [String] {
        guard let snapshot = try? element.snapshot() else { return [] }
        var labels: [String] = []
        func walk(_ node: XCUIElementSnapshot) {
            if node.elementType == .staticText { labels.append(node.label) }
            node.children.forEach(walk)
        }
        walk(snapshot)
        return labels
    }

    private func isDownloadText(_ text: String) -> Bool {
        text == "h264_dts_nosubs" || text == "Waiting" || text.hasPrefix("Downloading")
            || text.range(of: #"^[0-9.,]+ (bytes|KB|MB|GB)$"#, options: .regularExpression) != nil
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

    // MARK: Build 61: the queue, Pause and Resume

    /// Five files asked for at once (`-demoScreen download-queue`), each pretend download taking about a minute.
    private func launchQueue() -> XCUIApplication {
        let app = XCUIApplication()
        // A play URL makes the Simulator offer downloads (the pretend stream downloads don't fetch it).
        app.launchArguments = ["-demo", "-demoScreen", "download-queue", "-demoSlowDownloads",
                               "-demoPlayURL", "\(media)/h264_dts_nosubs.mkv"]
        app.launch()
        XCTAssertTrue(app.buttons["Pause All"].waitForExistence(timeout: 20))
        return app
    }

    /// The demo's five files, in the order they were asked for.
    private let queued: [Int64] = [1, 3, 4, 5, 6]

    /// A movie's (or unmatched file's) card, or an episode's row in its show's card (file 6 is Severance S2 E5 once
    /// the library has matched it).
    private func card(_ app: XCUIApplication, _ id: Int64) -> XCUIElement {
        let row = app.otherElements["download-row-\(id)"]
        return row.exists ? row : app.otherElements["download-group-file-\(id)"]
    }

    /// What a download's card says: downloading (or preparing: its turn came), waiting, paused.
    private func state(_ app: XCUIApplication, _ id: Int64) -> String {
        let texts = texts(in: card(app, id))
        if texts.contains(where: { $0.hasPrefix("Downloading") }) { return "downloading" }
        if texts.contains("Preparing…") { return "preparing" }
        if texts.contains("Waiting") { return "waiting" }
        if texts.contains("Paused") { return "paused" }
        return texts.joined(separator: " | ")
    }

    private func states(_ app: XCUIApplication) -> [String] { queued.map { state(app, $0) } }

    private func eventually(_ timeout: TimeInterval = 20, _ condition: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            sleep(1)
        }
        return condition()
    }

    private func percent(_ element: XCUIElement) -> Int? {
        (element.value as? String).flatMap { Int($0.replacingOccurrences(of: "%", with: "")) }
    }

    private func button(_ app: XCUIApplication, _ id: Int64, _ prefix: String) -> XCUIElement {
        card(app, id).buttons.matching(NSPredicate(format: "label BEGINSWITH %@", prefix + " ")).firstMatch
    }

    /// Three download at a time, the other two say "Waiting". Pausing one shows "Paused" and lets the next one
    /// start; resumed, it waits for a place (first in line), and carries on from where it stopped.
    func testFiveDownloadsRunThreeAtATimeAndPauseAndResume() throws {
        let app = launchQueue()
        let threeAndTwo = ["downloading", "downloading", "downloading", "waiting", "waiting"]
        XCTAssertTrue(eventually { states(app) == threeAndTwo }, "\(states(app))")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "queue-3-and-2"; shot.lifetime = .keepAlways; add(shot)

        // Pause the first: it says Paused, and the first waiting one starts.
        button(app, 1, "Pause").tap()
        XCTAssertTrue(eventually { states(app) == ["paused", "downloading", "downloading", "downloading", "waiting"] },
                      "\(states(app))")
        let resume = button(app, 1, "Resume")
        XCTAssertTrue(resume.exists)
        let pausedAt = try XCTUnwrap(percent(resume))
        XCTAssertGreaterThan(pausedAt, 0)
        let paused = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); paused.name = "paused"; paused.lifetime = .keepAlways; add(paused)

        // Resumed: back in line, first; three are running, so it waits.
        resume.tap()
        XCTAssertTrue(eventually { state(app, 1) == "waiting" }, "\(states(app))")
        XCTAssertEqual(state(app, 6), "waiting")
        // A place frees up: it carries on from where it stopped (not from the start).
        button(app, 3, "Pause").tap()
        XCTAssertTrue(eventually { state(app, 1) == "downloading" }, "\(states(app))")
        XCTAssertEqual(state(app, 3), "paused")
        XCTAssertEqual(state(app, 6), "waiting")
        let carriedOn = try XCTUnwrap(percent(button(app, 1, "Pause")))
        XCTAssertGreaterThanOrEqual(carriedOn, pausedAt)
        let resumed = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); resumed.name = "resumed"; resumed.lifetime = .keepAlways; add(resumed)
    }

    /// Pause All stops every download (all say Paused); Resume All puts them back in line in their places.
    func testPauseAllAndResumeAll() throws {
        let app = launchQueue()
        let threeAndTwo = ["downloading", "downloading", "downloading", "waiting", "waiting"]
        XCTAssertTrue(eventually { states(app) == threeAndTwo }, "\(states(app))")
        let pauseAll = app.buttons["Pause All"]
        XCTAssertTrue(pauseAll.exists)
        pauseAll.tap()
        XCTAssertTrue(eventually { states(app) == Array(repeating: "paused", count: 5) }, "\(states(app))")
        XCTAssertFalse(app.buttons["Pause All"].exists)
        let resumeAll = app.buttons["Resume All"]
        XCTAssertTrue(resumeAll.exists)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "paused-all"; shot.lifetime = .keepAlways; add(shot)
        resumeAll.tap()
        XCTAssertTrue(eventually { states(app) == threeAndTwo }, "\(states(app))")
        XCTAssertFalse(app.buttons["Resume All"].exists)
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
