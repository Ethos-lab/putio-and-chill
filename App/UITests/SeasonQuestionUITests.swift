import XCTest

@MainActor
final class SeasonQuestionUITests: XCTestCase {
    /// No source has the episode on its own: Get asks before taking the whole season, and taking it downloads the
    /// season for that episode.
    func testMissingEpisodeOffersTheSeason() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "show", "-demoNoEpisodes"]
        app.launch()
        let get = app.buttons["Get episode"].firstMatch
        XCTAssertTrue(get.waitForExistence(timeout: 20))
        get.tap()
        let question = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Episode ' AND label CONTAINS \"isn't available\"")).firstMatch
        XCTAssertTrue(question.waitForExistence(timeout: 20), "Get should ask about the season")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = "season question"
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertFalse(app.buttons["Download Episode Anyway"].exists, "there's no episode to download")
        let season = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Download Season '")).firstMatch
        XCTAssertTrue(season.exists)
        season.tap()
        let ring = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Downloading, '")).firstMatch
        XCTAssertTrue(ring.waitForExistence(timeout: 15), "the episode shows the season downloading for it")
    }
}
