import XCTest

/// End to end against the local WebDAV test servers (see ~/Downloads/JellyfinTest/WEBDAV.md). Opt in with
/// `CHILL_WEBDAV_E2E=1`; the login for the Basic-auth server (port 8098) comes from `WEBDAV_USER` / `WEBDAV_PASSWORD`
/// (pass them as `TEST_RUNNER_WEBDAV_USER=...` to xcodebuild). Start from a fresh install
/// (`xcrun simctl uninstall <sim> app.amdb.player`).
///
/// Continue Watching needs at least 30 s of playback, so the plays last 35 s. The form must never bring up the system's
/// "Save Password?" sheet (`assertNoSavePassword`), also when the server is added from the signed-out Library card,
/// which goes away as the first source signs the app in (step 0).
///
/// `testOnThisIPhone` needs a video in the app's Documents first: copy one in before the run
/// (`xcrun simctl get_app_container <sim> app.amdb.player data`, then `Documents/`) and remove it afterwards.
@MainActor
final class WebDAVE2EUITests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var base: String { env["WEBDAV_BASE"] ?? "http://localhost:8098" }

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(env["CHILL_WEBDAV_E2E"] == "1", "set CHILL_WEBDAV_E2E=1 to run against the local WebDAV servers")
    }

    func testWebDAVEndToEnd() async throws {
        let app = XCUIApplication()
        app.launch()
        try await step("0 add the server from the signed-out Library card, then remove it") {
            try addFromSignedOutCard(app)
            try removeServer(app)
        }
        try await step("1 add the server with a password") { try addServer(app) }
        try await step("2 library and home show the titles") { try checkTitles(app) }
        try await step("3 play Big Buck Bunny, it is in Continue Watching") { try playBigBuckBunny(app) }
        try await step("4 a wrong password is refused") { try wrongPassword(app) }
        try await step("5 remove the server, its titles go") { try removeServer(app) }
    }

    func testOnThisIPhone() async throws {
        let app = XCUIApplication()
        app.launch()
        try await step("1 On This iPhone lists the copied video") {
            // It shows after the first activation's Documents check; foreground the app again to be sure.
            XCUIDevice.shared.press(.home)
            sleep(2)
            app.activate()
            openSources(app)
            let row = app.descendants(matching: .any).matching(identifier: "source-documents").firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 20), "On This iPhone is in Media Servers")
            let count = app.descendants(matching: .any).matching(NSPredicate(format: "identifier == 'source-documents' AND label CONTAINS '1 video'")).firstMatch
            XCTAssertTrue(count.waitForExistence(timeout: 30), "it has 1 video: \(row.label)")
            shot("1-on-this-iphone")
        }
        try await step("2 the title is in the library and plays") {
            try openTitleAndPlay(app, "Big Buck Bunny", seconds: 10)
        }
    }

    // MARK: Steps

    /// The first source, added from the Library's sign-in card: saving it signs the app in and the card goes away
    /// (the form is presented from the main view, so it closes normally). No "Save Password?" sheet.
    private func addFromSignedOutCard(_ app: XCUIApplication) throws {
        let library = app.buttons["Library"]
        XCTAssertTrue(library.waitForExistence(timeout: 30))
        library.tap()
        let more = app.buttons["more-sources"]
        XCTAssertTrue(more.waitForExistence(timeout: 10), "signed out: the Library card offers more sources")
        more.tap()
        var add = app.buttons["add-webdav-server"]
        if !add.waitForExistence(timeout: 5) { add = app.buttons["Add WebDAV Server"] }
        XCTAssertTrue(add.waitForExistence(timeout: 5), "the menu has Add WebDAV Server")
        add.tap()
        try fillForm(app)
        shot("0-card-credentials-entered", redact: true)
        app.buttons["webdav-save"].tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.textFields["webdav-address"])
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 30), .completed, "the form closes")
        assertNoSavePassword()
        XCTAssertFalse(app.buttons["more-sources"].exists, "signed in: the card is gone")
        let title = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", "Big Buck Bunny")).firstMatch
        var seen = title.waitForExistence(timeout: 60)
        for _ in 0..<4 where !seen { app.swipeUp(); seen = title.exists }
        XCTAssertTrue(seen, "the server's titles are in the Library")
        shot("0-library-after-card-add")
    }

    private func fillForm(_ app: XCUIApplication) throws {
        let address = app.textFields["webdav-address"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.tap(); address.typeText(base)
        let user = app.textFields["webdav-username"]
        user.tap(); user.typeText(env["WEBDAV_USER"] ?? "")
        let secure = app.secureTextFields["webdav-password"]
        secure.tap(); secure.typeText(env["WEBDAV_PASSWORD"] ?? "")
    }

    private func addServer(_ app: XCUIApplication) throws {
        openSources(app)
        app.buttons["add-webdav-server"].tap()
        try fillForm(app)
        shot("1-credentials-entered", redact: true)
        app.buttons["webdav-save"].tap()
        XCTAssertTrue(app.buttons["add-webdav-server"].waitForExistence(timeout: 30), "back on Sources")
        assertNoSavePassword()
        let row = serverRow(app)
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the server row shows")
        let count = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS '6 videos'")).firstMatch
        let counted = count.waitForExistence(timeout: 60)
        if !counted { shot("1-no-count"); NSLog("E2E row: %@", row.debugDescription) }
        XCTAssertTrue(counted, "the server row shows 6 videos")
        shot("1-sources-with-server")
    }

    private func checkTitles(_ app: XCUIApplication) throws {
        goBackToTabs(app)
        app.buttons["Library"].tap()
        for title in ["Big Buck Bunny", "Sintel", "Elephants Dream", "Flash Gordon"] {
            let found = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch
            var seen = found.waitForExistence(timeout: 30)
            for _ in 0..<4 where !seen { app.swipeUp(); seen = found.exists }
            XCTAssertTrue(seen, "Library shows \(title)")
        }
        shot("2-library")
        app.buttons["Home"].tap()
        sleep(2)
        shot("2-home")
    }

    private func playBigBuckBunny(_ app: XCUIApplication) throws {
        try openTitleAndPlay(app, "Big Buck Bunny", seconds: 35)
        app.buttons["Home"].tap()
        let row = app.descendants(matching: .any)["row.Continue Watching"]
        XCTAssertTrue(row.waitForExistence(timeout: 20), "Home has Continue Watching")
        XCTAssertTrue(row.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Big Buck Bunny'")).firstMatch.waitForExistence(timeout: 10))
        shot("3-continue-watching")
    }

    private func wrongPassword(_ app: XCUIApplication) throws {
        openSources(app)
        let row = serverRow(app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        let secure = app.secureTextFields["webdav-password"]
        XCTAssertTrue(secure.waitForExistence(timeout: 10), "the edit sheet opens")
        secure.tap(); secure.typeText("definitely-wrong")
        app.buttons["webdav-save"].tap()
        let error = app.staticTexts["webdav-error"]
        XCTAssertTrue(error.waitForExistence(timeout: 20), "a wrong password is refused")
        XCTAssertTrue(error.label.contains("Wrong username or password"), error.label)
        shot("4-wrong-password")
        app.buttons["Cancel"].firstMatch.tap()
        assertNoSavePassword()
        XCTAssertTrue(app.buttons["add-webdav-server"].waitForExistence(timeout: 10))
        XCTAssertTrue(serverRow(app).exists, "the saved server is unchanged")
    }

    private func removeServer(_ app: XCUIApplication) throws {
        if !app.buttons["add-webdav-server"].exists { openSources(app) }
        let row = serverRow(app)
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        let remove = app.buttons["Remove"].firstMatch
        row.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5))
            .press(forDuration: 0.1, thenDragTo: row.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)))
        if !remove.waitForExistence(timeout: 3) {
            // The swipe didn't open the row's action: the touch and hold menu has Remove too.
            row.press(forDuration: 1.2)
        }
        if !remove.waitForExistence(timeout: 5) { shot("5-no-remove") }
        XCTAssertTrue(remove.exists, "Remove is offered")
        remove.tap()
        // A long swipe runs the row's action at once, which asks "Remove?": that Remove is the one just tapped.
        let confirm = app.buttons["Remove"].firstMatch
        if confirm.waitForExistence(timeout: 3) { confirm.tap() }
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed, "the server row is gone")
        goBackToTabs(app)
        app.buttons["Library"].tap()
        sleep(2)
        // Home's "Because you watched Big Buck Bunny" row (in the tree, behind the Library) isn't the library.
        let leftover = NSPredicate(format: "label CONTAINS 'Big Buck Bunny' AND NOT (label BEGINSWITH 'Because you watched')")
        XCTAssertFalse(app.descendants(matching: .any).matching(leftover).firstMatch.exists, "its titles left the library")
        shot("5-library-after-remove")
    }

    // MARK: Helpers

    private func step(_ name: String, _ body: () async throws -> Void) async throws {
        NSLog("E2E STEP %@", name)
        try await body()
    }

    /// The form never brings up the system's "Save Password?" sheet (the WebDAV password stays on this device, not in
    /// iCloud Passwords): watched for a few seconds after the form closes.
    private func assertNoSavePassword() {
        let app = XCUIApplication()
        let candidates = [app.buttons["Not Now"], XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Not Now"],
                          XCUIApplication(bundleIdentifier: "com.apple.PasswordsViewService").buttons["Not Now"],
                          XCUIApplication(bundleIdentifier: "com.apple.springboard").staticTexts["Save Password?"],
                          XCUIApplication(bundleIdentifier: "com.apple.PasswordsViewService").staticTexts["Save Password?"]]
        let deadline = Date().addingTimeInterval(6)
        while Date() < deadline {
            if let found = candidates.first(where: { $0.exists }) {
                shot("save-password-offered")
                XCTFail("the system offered to save the WebDAV password: \(found.debugDescription)")
                return
            }
            usleep(500_000)
        }
    }

    private func serverRow(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'source-' AND identifier != 'source-documents'")).firstMatch
    }

    private func openSources(_ app: XCUIApplication) {
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        settings.tap()
        let sources = app.staticTexts["Media Servers"].firstMatch
        XCTAssertTrue(sources.waitForExistence(timeout: 10))
        sources.tap()
        var found = app.buttons["add-webdav-server"].waitForExistence(timeout: 10)
        for _ in 0..<3 where !found { app.swipeUp(); found = app.buttons["add-webdav-server"].waitForExistence(timeout: 3) }
        if !found { shot("sources-not-found") }
        XCTAssertTrue(found, "Sources opens")
    }

    private func goBackToTabs(_ app: XCUIApplication) {
        for _ in 0..<4 where !app.buttons["Library"].isHittable {
            if app.buttons["Back"].exists { app.buttons["Back"].tap() }
            else if app.navigationBars.buttons.firstMatch.exists { app.navigationBars.buttons.firstMatch.tap() }
            else { break }
            sleep(1)
        }
    }

    /// Opens the title from the Library, plays it for `seconds`, and closes the player.
    private func openTitleAndPlay(_ app: XCUIApplication, _ title: String, seconds: UInt32) throws {
        goBackToTabs(app)
        app.buttons["Library"].tap()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch
        var seen = card.waitForExistence(timeout: 30)
        for _ in 0..<4 where !seen { app.swipeUp(); seen = card.exists }
        XCTAssertTrue(seen, "\(title) in the library")
        card.tap()
        let start = app.buttons["Start over"]
        if start.waitForExistence(timeout: 4) { start.tap() }
        var opened = app.buttons["Close"].waitForExistence(timeout: 20)
        for _ in 0..<4 where !opened {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
            opened = app.buttons["Close"].waitForExistence(timeout: 4)
        }
        XCTAssertTrue(opened, "the player opens")
        sleep(seconds)
        shot("playing-\(title.replacingOccurrences(of: " ", with: "-"))")
        if !app.buttons["Close"].isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap() }
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        XCUIDevice.shared.orientation = .portrait  // the player leaves the simulator in landscape
        XCTAssertTrue(app.buttons["Home"].waitForExistence(timeout: 15))
        sleep(2)
    }

    private func shot(_ name: String, redact: Bool = false) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = env["SHOTS_DIR"], !redact {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("iphone-webdav-" + name + ".png"))
        }
    }
}
