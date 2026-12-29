import XCTest

/// "Mark as Watched" / "Mark as Unwatched": the episode's ⋯ menu, the season menu (both items while the season is
/// partly watched), the title page's ⋯ menu and the Library card's long-press menu.
@MainActor
final class WatchedMarksUITests: XCTestCase {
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

    private func item(_ app: XCUIApplication, _ label: String) -> XCUIElement { app.buttons[label] }

    /// Small drags until the element sits in the screen's middle band (clear of the bars and the Back button).
    private func bringToMiddle(_ app: XCUIApplication, _ element: XCUIElement) {
        let height = app.frame.height
        for _ in 0..<12 {
            let y = element.frame.midY
            if y > height * 0.25, y < height * 0.75 { return }
            let (from, to) = y < height * 0.25 ? (0.4, 0.6) : (0.6, 0.4)
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: from))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: to)))
            usleep(500_000)
        }
    }

    /// Severance S2 E4 (started, not watched) in the demo: its ⋯ menu, then Season 2's menu.
    func testEpisodeAndSeasonMenus() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "show"]
        app.launch()
        let more = app.buttons["More for episode 4"]
        XCTAssertTrue(more.waitForExistence(timeout: 25))
        bringToMiddle(app, more)

        more.tap()
        XCTAssertTrue(item(app, "Mark as Watched").waitForExistence(timeout: 5))
        XCTAssertFalse(item(app, "Mark as Unwatched").exists)
        shot("ios-episode-menu")
        item(app, "Mark as Watched").tap()
        sleep(1)
        more.tap()
        XCTAssertTrue(item(app, "Mark as Unwatched").waitForExistence(timeout: 5), "watched now")
        XCTAssertFalse(item(app, "Mark as Watched").exists)
        item(app, "Mark as Unwatched").tap()
        sleep(1)
        more.tap()
        XCTAssertTrue(item(app, "Mark as Watched").waitForExistence(timeout: 5), "unwatched again")
        XCTAssertFalse(item(app, "Mark as Unwatched").exists)
        item(app, "Mark as Watched").tap()
        sleep(1)

        // Season 2: one episode watched of eight, so both.
        let season = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Season 2'")).firstMatch
        XCTAssertTrue(season.waitForExistence(timeout: 5))
        bringToMiddle(app, season)
        season.tap()
        XCTAssertTrue(item(app, "Mark Season as Watched").waitForExistence(timeout: 5))
        XCTAssertTrue(item(app, "Mark Season as Unwatched").exists, "partly watched: both")
        shot("ios-season-menu")
        item(app, "Mark Season as Watched").tap()
        sleep(1)
        season.tap()
        XCTAssertTrue(item(app, "Mark Season as Unwatched").waitForExistence(timeout: 5))
        XCTAssertFalse(item(app, "Mark Season as Watched").exists, "every episode watched")
        item(app, "Mark Season as Unwatched").tap()
        sleep(1)

        // None watched now: the episode offers Watched again.
        bringToMiddle(app, more)
        more.tap()
        XCTAssertTrue(item(app, "Mark as Watched").waitForExistence(timeout: 5), "the season's unwatch reached E4")
        XCTAssertFalse(item(app, "Mark as Unwatched").exists)
        item(app, "Mark as Watched").tap()
    }

    /// A movie's title page: ⋯ → Mark as Watched, then Mark as Unwatched.
    func testTitlePageMenu() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "title"]
        app.launch()
        let more = app.buttons["title-more"]
        XCTAssertTrue(more.waitForExistence(timeout: 25))
        for _ in 0..<3 where !more.isHittable { app.swipeUp() }
        more.tap()
        XCTAssertTrue(item(app, "Mark as Watched").waitForExistence(timeout: 5))
        XCTAssertFalse(item(app, "Mark as Unwatched").exists)
        shot("ios-title-menu")
        item(app, "Mark as Watched").tap()
        sleep(1)
        more.tap()
        XCTAssertTrue(item(app, "Mark as Unwatched").waitForExistence(timeout: 5))
        XCTAssertFalse(item(app, "Mark as Watched").exists)
        item(app, "Mark as Unwatched").tap()
        sleep(1)
        more.tap()
        XCTAssertTrue(item(app, "Mark as Watched").waitForExistence(timeout: 5), "unwatched again")
        XCTAssertFalse(item(app, "Mark as Unwatched").exists)
        item(app, "Mark as Watched").tap()
    }

    /// Any poster's long-press menu (here a Movies row), also for a movie that isn't in put.io; and back again.
    func testPosterMenu() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "movies"]
        app.launch()
        let posters = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Past Lives"))
        XCTAssertTrue(app.staticTexts["New to Stream"].waitForExistence(timeout: 25))
        for _ in 0..<5 where !posters.allElementsBoundByIndex.contains(where: \.isHittable) { app.swipeUp(velocity: .slow) }
        try XCTUnwrap(posters.allElementsBoundByIndex.first { $0.isHittable }).press(forDuration: 1.2)
        XCTAssertTrue(item(app, "Go to Movie").waitForExistence(timeout: 5))
        XCTAssertTrue(item(app, "Mark as Watched").exists)
        shot("ios-poster-menu")
        item(app, "Mark as Watched").tap()
        sleep(1)
        try XCTUnwrap(posters.allElementsBoundByIndex.first { $0.isHittable }).press(forDuration: 1.2)
        XCTAssertTrue(item(app, "Mark as Unwatched").waitForExistence(timeout: 5))
        XCTAssertFalse(item(app, "Mark as Watched").exists)
        item(app, "Mark as Unwatched").tap()
    }

    /// A Library movie card's long-press menu, after Go to Movie.
    func testLibraryCardMenu() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "library"]
        app.launch()
        let query = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Past Lives"))
        XCTAssertTrue(query.firstMatch.waitForExistence(timeout: 25))
        let card = try XCTUnwrap(query.allElementsBoundByIndex.first { $0.isHittable })
        card.press(forDuration: 1.2)
        XCTAssertTrue(item(app, "Go to Movie").waitForExistence(timeout: 5))
        XCTAssertTrue(item(app, "Mark as Watched").exists)
        XCTAssertFalse(item(app, "Mark as Unwatched").exists)
        shot("ios-library-menu")
        item(app, "Mark as Watched").tap()
        sleep(1)
        let again = try XCTUnwrap(query.allElementsBoundByIndex.first { $0.isHittable })
        again.press(forDuration: 1.2)
        XCTAssertTrue(item(app, "Mark as Unwatched").waitForExistence(timeout: 5))
        XCTAssertFalse(item(app, "Mark as Watched").exists)
        item(app, "Mark as Unwatched").tap()
    }
}
