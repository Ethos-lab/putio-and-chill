import XCTest

/// Get & Watch and Versions show only with put.io and its search-sources.json.
@MainActor
final class GetGateUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    func testNoGetWithoutTheSourcesFile() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "title", "-demoNoSourcesFile"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["not-in-library"].waitForExistence(timeout: 20),
                      "the movie says it isn't in the library instead")
        XCTAssertFalse(app.buttons["Get & Watch"].exists)
        XCTAssertFalse(app.buttons["Versions"].exists)
    }

    func testGetWithTheSourcesFile() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "title"]
        app.launch()
        XCTAssertTrue(app.buttons["Get & Watch"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["Versions"].exists)
    }

    /// Settings: Media Servers always; Sources with put.io; Smart Get only with the file.
    func testSettingsRowsFollowTheFile() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "settings", "-demoNoSourcesFile"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Media Servers"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Sources"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Smart Get"].firstMatch.exists)
    }
}
