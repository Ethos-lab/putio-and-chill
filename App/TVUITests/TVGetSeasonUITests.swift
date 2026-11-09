import XCTest

/// A show whose next episode isn't in the library: "Get S2 E5" and, beside it, Get Season 2.
@MainActor
final class TVGetSeasonUITests: XCTestCase {
    func testUpNextGetOffersTheWholeSeason() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoUpNextGet", "-demoScreen", "show"]
        app.launch()
        let episode = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Get S2 E5'")).firstMatch
        XCTAssertTrue(episode.waitForExistence(timeout: 15), "the next episode can be got")
        let season = app.buttons.matching(identifier: "get-season").firstMatch
        XCTAssertTrue(season.waitForExistence(timeout: 5), "so can its whole season")
        XCTAssertTrue(season.label.contains("Get Season 2"), season.label)
        // The sidebar opens at launch: Right closes it and lands on Get S2 E5.
        XCUIRemote.shared.press(.right)
        sleep(2)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "tv-get-season"
        shot.lifetime = .keepAlways
        add(shot)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("tv-get-season.png"))
        }
        // Select opens Versions for the season.
        if !season.hasFocus { XCUIRemote.shared.press(.right); sleep(1) }
        if !season.hasFocus { XCUIRemote.shared.press(.right); sleep(1) }
        XCTAssertTrue(season.hasFocus, "focus moves from Get S2 E5 to Get Season 2")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'Season 2'")).firstMatch.waitForExistence(timeout: 10))
    }

    /// S2 E4 watched: its card has the white tick (labelled Watched) and the season's other episodes don't.
    func testWatchedEpisodeHasTheTick() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoUpNextGet", "-demoScreen", "show"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Get S2 E5'")).firstMatch.waitForExistence(timeout: 15))
        let remote = XCUIRemote.shared
        remote.press(.right)
        sleep(1)
        // Down to the season chips, Season 2 (opened right at launch the page can start on Season 1), then down to
        // its episodes and Right to E4 (the shelf starts at E1).
        remote.press(.down); sleep(1)
        let season2 = app.buttons.matching(NSPredicate(format: "label == 'Season 2'")).firstMatch
        if !season2.hasFocus { remote.press(.right); sleep(1) }
        remote.press(.select); sleep(3)
        remote.press(.down); sleep(1)
        for _ in 0..<3 { remote.press(.right); usleep(600_000) }
        sleep(2)
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH '4. '")).firstMatch
        let shot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: shot)
        attachment.name = "tv-watched-tick"
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? shot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("tv-watched-tick.png"))
        }
        print("E4 card: \(card.label)")
        // "Watched · …" under E4 only (its tick is labelled Watched too).
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Watched ·'")).count, 1)
    }
}
