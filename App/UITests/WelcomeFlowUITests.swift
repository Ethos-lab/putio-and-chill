import XCTest

/// First launch: welcome, then "Where are your movies?" with a card per kind of library, then the app.
@MainActor
final class WelcomeFlowUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    func testWelcomeThenLibrariesThenTheApp() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoOnboarding"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Your movies and shows, from everywhere."].waitForExistence(timeout: 20))
        sleep(2)
        shot("1-welcome")
        app.buttons["Get started"].tap()
        XCTAssertTrue(app.staticTexts["Where are your movies?"].waitForExistence(timeout: 10))
        for kind in ["putio", "plex", "jellyfin", "webdav", "folder"] {
            XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "library-\(kind)").firstMatch.waitForExistence(timeout: 5), kind)
        }
        sleep(1)
        shot("2-libraries")
        // The demo put.io is connected: its card has a check and the button says Start watching.
        let finish = app.buttons["welcome-finish"]
        XCTAssertTrue(finish.waitForExistence(timeout: 10))
        XCTAssertEqual(finish.label, "Start watching")
        finish.tap()
        XCTAssertTrue(app.buttons["Home"].waitForExistence(timeout: 20))
    }

    /// Plex's card opens its sign-in sheet.
    func testACardOpensItsSignIn() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoOnboarding"]
        app.launch()
        XCTAssertTrue(app.buttons["Get started"].waitForExistence(timeout: 20))
        app.buttons["Get started"].tap()
        let plex = app.descendants(matching: .any).matching(identifier: "library-plex").firstMatch
        XCTAssertTrue(plex.waitForExistence(timeout: 10))
        plex.tap()
        sleep(2)
        shot("3-plex-sheet")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'plex.tv/link'")).firstMatch.waitForExistence(timeout: 10))
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
