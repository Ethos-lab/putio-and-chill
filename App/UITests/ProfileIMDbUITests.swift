import XCTest

/// The IMDb watchlist is per profile (tester report on build 53: "Sync with IMDb should be per profile; it's missing").
/// Settings shows it among the profile's own settings, so a profile without a link finds where to connect one; a link
/// connected as one profile shows on Home for that profile, and the main profile keeps its own.
@MainActor
final class ProfileIMDbUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    private func shot(_ name: String) {
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func pick(_ app: XCUIApplication, _ profile: String) {
        let button = app.buttons["profile-\(profile)"].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 20))
        button.tap()
        XCTAssertTrue(app.buttons["profile-switch"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForNonExistence(timeout: 10))
        sleep(2)
    }

    private func openSettings(_ app: XCUIApplication) {
        let gear = app.buttons["Settings"].firstMatch
        XCTAssertTrue(gear.waitForExistence(timeout: 10))
        gear.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Subtitles'")).firstMatch.waitForExistence(timeout: 10))
    }

    /// The IMDb row of Settings, scrolled to (on iPad the sheet shows fewer rows).
    private func imdbRow(_ app: XCUIApplication) -> XCUIElement {
        let row = element(app, "settings-imdb")
        for _ in 0..<4 where !row.waitForExistence(timeout: 2) { app.swipeUp() }
        // Scrolled up under the navigation bar: brought back down a little, so a tap reaches the row.
        let bar = app.navigationBars["Settings"].firstMatch
        if row.exists, bar.exists, row.frame.minY < bar.frame.maxY + 10 {
            let start = row.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).withOffset(CGVector(dx: 0, dy: 80))
            start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 200)))
            sleep(1)
        }
        return row
    }

    private func homeHasWatchlist(_ app: XCUIApplication) -> Bool {
        let row = app.staticTexts["IMDb Watchlist"].firstMatch
        for _ in 0..<4 where !row.waitForExistence(timeout: 2) { app.swipeUp() }
        return row.exists
    }

    func testIMDbPerProfile() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoIMDb", "-demoResetSettings"]
        app.launch()
        pick(app, "Alex")
        XCTAssertTrue(homeHasWatchlist(app), "Alex (main) has the synced watchlist on Home")
        shot("imdb-1-alex-home")

        app.buttons["profile-switch"].firstMatch.tap()
        pick(app, "Sam")
        XCTAssertFalse(homeHasWatchlist(app), "Sam has none yet")
        openSettings(app)
        let row = imdbRow(app)
        XCTAssertTrue(row.exists, "IMDb among the profile's settings")
        XCTAssertTrue(row.label.contains("Not connected"), row.label)
        shot("imdb-2-sam-settings")
        row.tap()
        let field = app.textFields["IMDb profile or watchlist link"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "Sam can connect his own IMDb")
        field.tap()
        field.typeText("https://www.imdb.com/user/ur87654321/watchlist")
        // (On iPad the first tap can go to the keyboard's focus instead.)
        let disconnect = app.buttons["Disconnect IMDb"].firstMatch
        for _ in 0..<3 where !disconnect.exists {
            if app.buttons["Connect IMDb"].firstMatch.exists { app.buttons["Connect IMDb"].firstMatch.tap() }
            _ = disconnect.waitForExistence(timeout: 5)
        }
        XCTAssertTrue(disconnect.exists)
        shot("imdb-3-sam-connected")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(row.label.contains("Not connected"), row.label)
        app.buttons["Done"].tap()
        XCTAssertTrue(homeHasWatchlist(app), "Sam's watchlist on Home")

        // Kids: none (Sam's is his own).
        app.buttons["profile-switch"].firstMatch.tap()
        pick(app, "Kids")
        XCTAssertFalse(homeHasWatchlist(app), "Kids have none")
        openSettings(app)
        XCTAssertTrue(imdbRow(app).exists)
        XCTAssertTrue(imdbRow(app).label.contains("Not connected"), imdbRow(app).label)
    }
}
