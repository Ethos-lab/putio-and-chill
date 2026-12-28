import XCTest

/// Retry and Retry All on downloads put.io couldn't get.
@MainActor
final class RetryDownloadsUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    private func openLibrary(_ arguments: [String]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoResetSettings", "-demoFailed", "-demoScreen", "library"] + arguments
        app.launch()
        return app
    }

    func testRetryOneThenAll() throws {
        let app = openLibrary([])
        let all = app.buttons["downloads.retryAll"]
        XCTAssertTrue(all.waitForExistence(timeout: 40), "three failed, so Retry All is offered")
        // All three have failed before one is tried again.
        let each = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "download.retry."))
        let three = expectation(for: NSPredicate(format: "count >= 3"), evaluatedWith: each)
        wait(for: [three], timeout: 30)
        attach(app, "failed-downloads")
        all.tap()
        let toast = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Trying 3 downloads again")).firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 10))
        XCTAssertFalse(all.exists)
        attach(app, "retried-downloads")
    }

    /// Two had no space: one question for both, and nothing deleted before it's answered.
    func testRetryAllAsksAboutSpaceOnce() throws {
        let app = openLibrary(["-demoFull"])
        let each = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "download.retry."))
        let three = expectation(for: NSPredicate(format: "count >= 3"), evaluatedWith: each)
        wait(for: [three], timeout: 40)
        app.buttons["downloads.retryAll"].tap()
        let message = app.staticTexts["makeRoom.message"]
        XCTAssertTrue(message.waitForExistence(timeout: 20))
        XCTAssertTrue(message.label.hasPrefix("2 downloads need 4 GB"), message.label)
        attach(app, "retry-all-make-room")
        app.buttons["makeRoom.delete"].tap()
        let toast = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Freed 4 GB")).firstMatch
        XCTAssertTrue(toast.waitForExistence(timeout: 20))
        XCTAssertFalse(app.staticTexts["makeRoom.message"].exists)
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
