import XCTest

@MainActor
final class OnThisDeviceUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    private func launch() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "library", "-demoDownloadGroups"]
        app.launch()
        return app
    }

    private func save(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
    }

    /// 1 movie + 3 episodes of a show (and a waiting one) make two cards, not four or five.
    func testRowHasOneCardPerMovieAndShow() throws {
        let app = launch()
        let row = app.otherElements["on-this-device-row"]
        XCTAssertTrue(app.buttons["on-this-device-tv-200"].waitForExistence(timeout: 20))
        XCTAssertTrue(row.exists || app.scrollViews.firstMatch.exists)
        let cards = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'on-this-device-'"))
        XCTAssertEqual(cards.count, 2)
        XCTAssertTrue(app.buttons["on-this-device-tv-200"].label.contains("3 episodes"))
        XCTAssertTrue(app.buttons["on-this-device-file-4"].label.contains("Movie"))
        save("on-this-device")
    }

    func testShowMenuAndMovieMenu() throws {
        let app = launch()
        let show = app.buttons["on-this-device-tv-200"]
        XCTAssertTrue(show.waitForExistence(timeout: 20))
        show.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Go to Show"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Remove All Downloads"].exists)
        save("on-this-device-show-menu")
        app.buttons["Go to Show"].tap()
        XCTAssertTrue(app.buttons["Library"].waitForExistence(timeout: 10))
    }

    func testMovieMenu() throws {
        let app = launch()
        let movie = app.buttons["on-this-device-file-4"]
        XCTAssertTrue(movie.waitForExistence(timeout: 20))
        movie.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Go to Movie"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Remove Download"].exists)
    }

    /// A tap on a show opens the Downloads page at that show.
    func testShowOpensDownloadsAtTheShow() throws {
        let app = launch()
        let show = app.buttons["on-this-device-tv-200"]
        XCTAssertTrue(show.waitForExistence(timeout: 20))
        show.tap()
        XCTAssertTrue(app.staticTexts["Downloads"].waitForExistence(timeout: 10))
        let group = app.otherElements["download-group-tv-200"]
        XCTAssertTrue(group.waitForExistence(timeout: 10))
        XCTAssertTrue(group.isHittable, "scrolled to the show")
    }
}
