import XCTest

/// Apple TV Settings → Subtitles → OpenSubtitles: saved once in put.io's settings.json for every device (demo put.io
/// only). Kids and Guest don't see the section.
@MainActor
final class TVOpenSubtitlesSettingsUITests: XCTestCase {
    static let footer = "Saved in your put.io, so all your devices use it."
    private let remote = XCUIRemote.shared

    override func setUp() async throws { continueAfterFailure = false }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    private func press(_ button: XCUIRemote.Button, times: Int = 1) {
        for _ in 0..<times { remote.press(button); sleep(1) }
    }

    private func focused(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true AND label != ''")).firstMatch
    }

    private func move(_ app: XCUIApplication, _ direction: XCUIRemote.Button, to prefix: String, max: Int = 10) {
        for _ in 0..<max where !(focused(app).exists && focused(app).label.hasPrefix(prefix)) { press(direction) }
        XCTAssertTrue(focused(app).label.hasPrefix(prefix), "focus on \(prefix): \(focused(app).label)")
    }

    private func element(_ app: XCUIApplication, label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@ OR placeholderValue == %@", label, label)).firstMatch
    }

    /// Opens the sidebar's Settings (Switch Profile is its top row, Settings the next).
    private func openSettings(_ app: XCUIApplication) {
        press(.left, times: 4)
        press(.up, times: 12)
        press(.down)
        press(.select)
        sleep(2)
    }

    /// From Settings (focus in the sidebar or the account panel): the Subtitles page.
    private func openSubtitlesPage(_ app: XCUIApplication) {
        press(.right, times: 2)
        // Focus may start below the row (Guest's Settings are shorter): up then.
        for _ in 0..<10 where !focused(app).label.hasPrefix("Subtitles") { press(.down) }
        move(app, .up, to: "Subtitles", max: 14)
        press(.select)
        move(app, .down, to: "Subtitle Languages")
    }

    /// Down to the end of the page (the OpenSubtitles section is last).
    private func toTheEnd(_ app: XCUIApplication) {
        press(.down, times: 8)
        sleep(1)
    }

    /// At the end of a page without the OpenSubtitles section: its last row (the Style footer) is on screen, so a
    /// section missing below it is really missing, not just off screen.
    private func assertAtTheEnd(_ app: XCUIApplication) {
        toTheEnd(app)
        let last = app.staticTexts["While watching, swipe down on the remote for Subtitles (by language) and Timing."]
        XCTAssertTrue(last.waitForExistence(timeout: 5), "the page's last row")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(last.frame), "the page's last row is on screen")
        XCTAssertTrue(focused(app).label.hasPrefix("Style"), "focus can't go further down than Style: \(focused(app).label)")
    }

    private func launch(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoResetSettings", "-demoScreen", "settings"] + extra
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Subtitles'")).firstMatch
            .waitForExistence(timeout: 20), "Settings")
        sleep(2)
        return app
    }

    /// Nobody signed in: the username and password fields, and the footer saying where they're saved.
    func testFieldsAndFooter() {
        let app = launch([])
        openSubtitlesPage(app)
        toTheEnd(app)
        XCTAssertTrue(app.staticTexts[Self.footer].waitForExistence(timeout: 10), "the footer")
        XCTAssertTrue(element(app, label: "OpenSubtitles username").exists, "the username field")
        XCTAssertTrue(element(app, label: "Password").exists, "the password field")
        shot("tv-task11-1-fields-footer")
    }

    /// Another device saved an account in put.io (`-demoSubtitlesFile`): this one is signed in to it by itself.
    func testSignedInFromTheFile() {
        let app = launch(["-demoSubtitlesFile"])
        openSubtitlesPage(app)
        move(app, .down, to: "Sign Out of OpenSubtitles")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'tester' OR value CONTAINS 'tester'"))
            .firstMatch.exists, "the account from the file")
        XCTAssertFalse(element(app, label: "OpenSubtitles username").exists)
        XCTAssertTrue(app.staticTexts[Self.footer].exists)
        shot("tv-task11-2-signed-in-from-file")
    }

    /// The file's password is refused: Settings says so, and the fields are there to fix it.
    func testWrongPasswordInTheFile() {
        let app = launch(["-demoSubtitlesFileWrong"])
        openSubtitlesPage(app)
        toTheEnd(app)
        XCTAssertTrue(app.staticTexts["Wrong username or password."].waitForExistence(timeout: 15), "the sign-in error")
        XCTAssertTrue(element(app, label: "OpenSubtitles username").exists)
        shot("tv-task11-5-wrong-password")
    }

    /// A Kids profile (Settings behind the PIN 1234): no OpenSubtitles section.
    func testHiddenForKids() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoKids", "-demoResetSettings", "-demoScreen", "library"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForExistence(timeout: 20))
        sleep(2)
        press(.right)
        press(.select)
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForNonExistence(timeout: 15))
        sleep(2)
        openSettings(app)
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 10))
        // 1, 2, 3, 4 on the keypad (as TVKidsUITests enters it).
        press(.select)
        press(.right); press(.select)
        press(.right); press(.select)
        press(.down); press(.left, times: 2); press(.select)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Playback'")).firstMatch
            .waitForExistence(timeout: 10), "Settings opens")
        sleep(1)
        openSubtitlesPage(app)
        assertAtTheEnd(app)
        XCTAssertFalse(app.staticTexts[Self.footer].exists, "no OpenSubtitles for Kids")
        XCTAssertFalse(element(app, label: "OpenSubtitles username").exists)
        XCTAssertFalse(app.staticTexts["OpenSubtitles"].exists)
        shot("tv-task11-3-kids-hidden")
    }

    /// Guest: no OpenSubtitles section either.
    func testHiddenForGuest() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoResetSettings", "-demoScreen", "library"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForExistence(timeout: 20))
        sleep(2)
        move(app, .right, to: "Guest")
        press(.select)
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForNonExistence(timeout: 15), "in as Guest")
        sleep(2)
        openSettings(app)
        // A visitor: none of the account's things (Media Servers, Sources, put.io Folders, signing out of put.io).
        func row(_ title: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        }
        XCTAssertTrue(row("Playback").waitForExistence(timeout: 10), "Settings")
        XCTAssertTrue(row("Subtitles").exists, "viewing settings stay")
        XCTAssertTrue(row("About").exists, "the last section is there, so a row missing from it is really missing")
        for title in ["Media Servers", "Sources", "put.io Folders", "Connected Services", "Sign Out"] {
            XCTAssertFalse(row(title).exists, "no \(title) for Guest")
        }
        shot("tv-final-1-guest-settings")
        openSubtitlesPage(app)
        assertAtTheEnd(app)
        XCTAssertFalse(app.staticTexts[Self.footer].exists, "no OpenSubtitles for Guest")
        XCTAssertFalse(element(app, label: "OpenSubtitles username").exists)
        shot("tv-task11-4-guest-hidden")
    }
}
