import XCTest

/// Settings → Smart Get: the size bar, the lowest resolution and what happens when put.io is full.
@MainActor
final class SmartGetSettingsUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    func testSizeBarAndChoices() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoResetSettings", "-demoScreen", "settings"]
        app.launch()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Smart Get'")).firstMatch
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 20))
        // Below the fold: the list makes its rows as they come on screen.
        for _ in 0..<6 where !(row.exists && row.isHittable) { app.swipeUp() }
        row.tap()

        let bar = app.sliders["settings.maxSizeBar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 10))
        attach(app, "smart-get")
        bar.adjust(toNormalizedSliderPosition: 1)
        XCTAssertEqual(bar.value as? String, "No limit")
        bar.adjust(toNormalizedSliderPosition: 0)
        // The simulated drag can stop just short of the end (it does on iPad): the last step is the minus button's.
        if bar.value as? String == "2 GB" {
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'ecrement' OR identifier CONTAINS 'ecrement'")).firstMatch.tap()
        }
        XCTAssertEqual(bar.value as? String, "1 GB")
        // One at a time.
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'ncrement' OR identifier CONTAINS 'ncrement'")).firstMatch.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'ncrement' OR identifier CONTAINS 'ncrement'")).firstMatch.tap()
        XCTAssertEqual(bar.value as? String, "3 GB")
        // Near a mark it locks on (10 GB is a third of the way).
        bar.adjust(toNormalizedSliderPosition: 0.34)
        attach(app, "smart-get-after-drag")

        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Versions list shows")).firstMatch.tap()
        let higher = app.buttons["1080p and higher"]
        XCTAssertTrue(higher.waitForExistence(timeout: 5))
        attach(app, "versions-choices")
        higher.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "When put.io is full")).firstMatch.tap()
        let automatic = app.buttons["Delete automatically"]
        XCTAssertTrue(automatic.waitForExistence(timeout: 5))
        attach(app, "make-room-choices")
        automatic.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "without asking")).firstMatch.waitForExistence(timeout: 5))
        attach(app, "smart-get-changed")
    }

    /// The Versions list's resolutions: from All, one tap is just that one, another adds to it.
    func testVersionsTakesSeveralResolutions() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoResetSettings", "-demoScreen", "versions"]
        app.launch()
        let all = app.buttons["All"].firstMatch, uhd = app.buttons["4K"].firstMatch, hd = app.buttons["1080p"].firstMatch
        XCTAssertTrue(uhd.waitForExistence(timeout: 30) && hd.waitForExistence(timeout: 10))
        XCTAssertTrue(all.isSelected)
        uhd.tap()
        XCTAssertTrue(uhd.isSelected && !hd.isSelected && !all.isSelected)
        hd.tap()
        XCTAssertTrue(uhd.isSelected && hd.isSelected)
        attach(app, "versions-two")
        uhd.tap(); hd.tap()
        XCTAssertTrue(all.isSelected)
    }

    private func attach(_ app: XCUIApplication, _ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
