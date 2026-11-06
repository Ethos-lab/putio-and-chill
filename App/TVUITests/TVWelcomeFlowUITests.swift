import XCTest

/// First launch on Apple TV: welcome, then "Where are your movies?" with four library cards (no folders), then the app.
@MainActor
final class TVWelcomeFlowUITests: XCTestCase {
    private let remote = XCUIRemote.shared

    override func setUp() async throws { continueAfterFailure = false }

    private func focused(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true AND label != ''")).firstMatch
    }

    private func card(_ app: XCUIApplication, _ kind: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "library-\(kind)").firstMatch
    }

    func testWelcomeThenLibrariesThenTheApp() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoOnboarding"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Your movies and shows, from everywhere."].waitForExistence(timeout: 30))
        sleep(2)
        shot("1-welcome")
        remote.press(.select); sleep(2)
        XCTAssertTrue(app.staticTexts["Where are your movies?"].waitForExistence(timeout: 10))
        for kind in ["putio", "plex", "jellyfin", "webdav"] { XCTAssertTrue(card(app, kind).exists, kind) }
        XCTAssertFalse(card(app, "folder").exists, "no folders on Apple TV")
        shot("2-libraries")
        // The demo put.io is connected: Start watching (below the cards) goes into the app.
        for _ in 0..<4 where !(focused(app).label == "Start watching") { remote.press(.down); sleep(1) }
        XCTAssertEqual(focused(app).label, "Start watching")
        remote.press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["Home"].waitForExistence(timeout: 20))
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
