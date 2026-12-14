import XCTest

/// Settings → Subtitles → OpenSubtitles: saved once in put.io's settings.json for every device (demo put.io only;
/// the demo's OpenSubtitles takes any account but the password "wrong"). Kids and Guest don't see the section.
@MainActor
final class OpenSubtitlesSettingsUITests: XCTestCase {
    static let footer = "Saved in your put.io, so all your devices use it."

    override func setUp() async throws { continueAfterFailure = false }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func shot(_ name: String) {
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? image.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    private func launch(_ extra: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoResetSettings", "-demoScreen", "settings"] + extra
        app.launch()
        return app
    }

    /// Settings (already open, or opened with the gear) → Subtitles.
    private func openSubtitlesPage(_ app: XCUIApplication, openSettings: Bool = false) {
        if openSettings {
            let gear = app.buttons["Settings"].firstMatch
            XCTAssertTrue(gear.waitForExistence(timeout: 15))
            gear.tap()
        }
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Subtitles'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20), "Settings")
        row.tap()
        XCTAssertTrue(app.descendants(matching: .any)["subtitle-languages-add"].firstMatch.waitForExistence(timeout: 10),
                      "the Subtitles page")
    }

    /// The Subtitles page scrolled to its end: the Style footer, the last row without the OpenSubtitles section, is on
    /// screen (so a section missing below it is really missing, not just off screen).
    private func assertAtTheEnd(_ app: XCUIApplication) {
        app.swipeUp()
        app.swipeUp()
        sleep(1)
        let last = app.staticTexts["In the player, the subtitles button lists put.io's subtitles and searches OpenSubtitles."]
        XCTAssertTrue(last.waitForExistence(timeout: 5), "the page's last row")
        XCTAssertTrue(last.isHittable, "the page's last row is on screen")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(last.frame), "the page's last row is on screen")
    }

    /// Scrolls the page down until `element` shows (the section is at the bottom).
    private func scroll(to element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<5 where !(element.exists && element.isHittable) { app.swipeUp() }
    }

    /// Nobody signed in: the username and password fields, and the footer saying where they're saved.
    func testFieldsAndFooter() {
        let app = launch([])
        openSubtitlesPage(app)
        let footer = app.staticTexts[Self.footer]
        scroll(to: footer, in: app)
        XCTAssertTrue(footer.waitForExistence(timeout: 10), "the footer")
        XCTAssertTrue(app.textFields["OpenSubtitles username"].exists, "the username field")
        XCTAssertTrue(app.secureTextFields["Password"].exists, "the password field")
        XCTAssertTrue(app.buttons["Sign in"].exists)
        shot("ios-task11-1-fields-footer")
    }

    /// Another device saved an account in put.io (`-demoSubtitlesFile`): this one is signed in to it by itself.
    func testSignedInFromTheFile() {
        let app = launch(["-demoSubtitlesFile"])
        openSubtitlesPage(app)
        let signOut = app.buttons["Sign out of OpenSubtitles"]
        scroll(to: signOut, in: app)
        XCTAssertTrue(signOut.waitForExistence(timeout: 15), "signed in from put.io's settings.json")
        let account = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'tester' OR value CONTAINS 'tester'")).firstMatch
        XCTAssertTrue(account.exists, "the account from the file")
        XCTAssertFalse(app.textFields["OpenSubtitles username"].exists)
        XCTAssertTrue(app.staticTexts[Self.footer].exists)
        shot("ios-task11-2-signed-in-from-file")
    }

    /// The file's password is refused: Settings says so, and the fields are there to fix it.
    func testWrongPasswordInTheFile() {
        let app = launch(["-demoSubtitlesFileWrong"])
        openSubtitlesPage(app)
        let wrong = app.staticTexts["Wrong username or password."]
        scroll(to: wrong, in: app)
        XCTAssertTrue(wrong.waitForExistence(timeout: 15), "the sign-in error")
        XCTAssertTrue(app.textFields["OpenSubtitles username"].exists)
        shot("ios-task11-3-wrong-password")
    }

    /// A Kids profile (Settings behind the PIN): the Subtitles page has no OpenSubtitles section.
    func testHiddenForKids() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoKids", "-demoResetSettings"]
        app.launch()
        let kids = element(app, "profile-Kids")
        XCTAssertTrue(kids.waitForExistence(timeout: 20), "Who's watching?")
        kids.tap()
        XCTAssertTrue(element(app, "profile-switch").waitForExistence(timeout: 20), "in as Kids")
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 10))
        for digit in "1234" { app.buttons["pin-key-\(digit)"].tap() }
        openSubtitlesPage(app)
        assertAtTheEnd(app)
        XCTAssertFalse(app.staticTexts[Self.footer].exists, "no OpenSubtitles for Kids")
        XCTAssertFalse(app.textFields["OpenSubtitles username"].exists)
        XCTAssertFalse(app.staticTexts["OPENSUBTITLES"].exists || app.staticTexts["OpenSubtitles"].exists)
        shot("ios-task11-4-kids-hidden")
    }

    /// Guest: the Subtitles page has no OpenSubtitles section either.
    func testHiddenForGuest() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoResetSettings"]
        app.launch()
        let guest = element(app, "profile-Guest")
        XCTAssertTrue(guest.waitForExistence(timeout: 20), "Who's watching?")
        for _ in 0..<4 where !guest.isHittable { app.swipeUp() }
        guest.tap()
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForNonExistence(timeout: 15), "in as Guest")
        openSubtitlesPage(app, openSettings: true)
        assertAtTheEnd(app)
        XCTAssertFalse(app.staticTexts[Self.footer].exists, "no OpenSubtitles for Guest")
        XCTAssertFalse(app.textFields["OpenSubtitles username"].exists)
        shot("ios-task11-5-guest-hidden")
    }
}
