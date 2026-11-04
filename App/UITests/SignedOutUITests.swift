import XCTest

/// Without a put.io account (no -demo): everything that needs put.io says so and offers sign-in, the rest works.
/// Uses TMDB's live data, like a real first launch.
@MainActor
final class SignedOutUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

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

    private func launch(_ screen: String? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = screen.map { ["-demoScreen", $0] } ?? []
        app.launch()
        return app
    }

    /// The Library tab shows a sign-in card instead of files.
    func testLibraryAsksToSignIn() {
        let app = launch("library")
        XCTAssertTrue(app.staticTexts["Your library"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Sign in with put.io"].exists)
        XCTAssertTrue(app.buttons["add-jellyfin-server"].exists, "a Jellyfin server is offered next to put.io")
        XCTAssertTrue(app.buttons["add-plex-account"].exists, "a Plex account is offered too")
        XCTAssertFalse(app.buttons["Files: browse and manage all of put.io"].exists, "no put.io file manager while signed out")
        shot("signed-out-library")
    }

    /// A title page works signed out (details, My List, trailer) and says how to play.
    func testTitlePageOffersSignInToPlay() {
        let app = launch("title")
        let signIn = app.buttons["sign-in-to-play"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 30), "where Play would be, the page offers sign-in")
        XCTAssertFalse(app.descendants(matching: .any)["not-in-library"].exists)
        // My List works without an account (and is kept between runs, so the title may already be on it).
        let add = app.buttons["Add to My List"], remove = app.buttons["Remove from My List"]
        XCTAssertTrue(add.exists || remove.exists, "My List works without an account")
        if remove.exists {
            remove.tap()
            XCTAssertTrue(add.waitForExistence(timeout: 5))
        }
        add.tap()
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        shot("signed-out-title")
    }

    /// put.io screens reached anyway (e.g. Files) show a sign-in page instead of an empty list.
    func testFilesAskToSignIn() {
        let app = launch("files")
        XCTAssertTrue(app.buttons["Sign in with put.io"].waitForExistence(timeout: 20))
        XCTAssertFalse(app.textFields["Search all of put.io"].exists)
    }
}
