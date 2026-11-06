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
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "tv-get-season"
        shot.lifetime = .keepAlways
        add(shot)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("tv-get-season.png"))
        }
        // Select opens Versions for the season.
        XCUIRemote.shared.press(.right)
        sleep(1)
        if !season.hasFocus { XCUIRemote.shared.press(.right); sleep(1) }
        XCTAssertTrue(season.hasFocus, "focus moves from Get S2 E5 to Get Season 2")
        XCUIRemote.shared.press(.select)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'Season 2'")).firstMatch.waitForExistence(timeout: 10))
    }
}
