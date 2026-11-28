import XCTest

@MainActor
final class LibraryUpdateUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    /// Library shows when it was last updated; Settings has automatic updates and "Update now".
    func testFreshnessAndUpdateSettings() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "library"]
        app.launch()
        let freshness = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Updated'")).firstMatch
        XCTAssertTrue(freshness.waitForExistence(timeout: 20), "Library says when it was last updated")
        attach("library")

        app.buttons["Settings"].tap()
        // The Library page of Settings ("Library, Updates automatically"), not the Library tab.
        // On an iPhone it's below the fold, and the list only builds rows on screen: scroll down to it.
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Library,'")).firstMatch
        let playback = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Playback,'")).firstMatch
        XCTAssertTrue(playback.waitForExistence(timeout: 10), "Settings is open")
        let bottom = app.windows.firstMatch.frame.maxY - 60
        for _ in 0..<6 where !(row.exists && row.frame.maxY < bottom) { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 10), "Settings has a Library page")
        row.tap()
        let auto = app.switches["Update automatically"]
        XCTAssertTrue(auto.waitForExistence(timeout: 5))
        XCTAssertTrue(auto.exists)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Check for new videos every'")).firstMatch.exists)
        app.buttons["Update now"].tap()
        let status = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Up to date' OR value CONTAINS 'Up to date'")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 15))
        attach("settings")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
