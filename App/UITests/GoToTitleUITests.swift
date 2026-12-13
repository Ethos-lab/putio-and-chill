import XCTest

/// "Go to Movie" / "Go to Show" is the first item of the long-press menu on every matched title, and it opens the
/// title's page.
@MainActor
final class GoToTitleUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    private func hittable(_ app: XCUIApplication, _ text: String, exact: Bool = false) throws -> XCUIElement {
        let query = app.buttons.matching(NSPredicate(format: exact ? "label == %@" : "label CONTAINS %@", text))
        XCTAssertTrue(query.firstMatch.waitForExistence(timeout: 20), "\(text) is on screen")
        return try XCTUnwrap(query.allElementsBoundByIndex.first { $0.isHittable })
    }

    /// The menu's first item, then the title's own page ("Back" button) opens.
    private func goTo(_ app: XCUIApplication, _ label: String) {
        let item = app.buttons[label]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "the menu offers \(label)")
        item.tap()
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 10), "the title page opens")
    }

    func testLibraryMovieCard() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "library"]
        app.launch()
        try hittable(app, "Past Lives").press(forDuration: 1.2)
        goTo(app, "Go to Movie")
    }

    func testLibraryShowCard() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "library"]
        app.launch()
        try hittable(app, "Severance").press(forDuration: 1.2)
        goTo(app, "Go to Show")
    }

    func testFilesRow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "files"]
        app.launch()
        try hittable(app, "Past.Lives").press(forDuration: 1.2)
        goTo(app, "Go to Movie")
    }

    /// An unmatched file keeps Fix Match… and gets no Go to item.
    func testUnmatchedFileHasNoGoTo() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "files"]
        app.launch()
        try hittable(app, "Home.Video").press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Fix Match…"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Go to Movie"].exists)
        XCTAssertFalse(app.buttons["Go to Show"].exists)
    }

    func testSearchResult() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "search"]
        app.launch()
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        field.tap()
        field.typeText("Heat")
        try hittable(app, "Heat", exact: true).press(forDuration: 1.2)
        goTo(app, "Go to Movie")
    }

    func testHomeRow() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "movies"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Latest Movies"].waitForExistence(timeout: 20))
        try hittable(app, "Dune").press(forDuration: 1.2)
        goTo(app, "Go to Movie")
    }

    /// My List's "Open" is now "Go to Movie".
    func testMyListMenu() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "title"]
        app.launch()
        let add = app.buttons["Add to My List"]
        XCTAssertTrue(add.waitForExistence(timeout: 20))
        add.tap()
        XCTAssertTrue(app.buttons["Remove from My List"].waitForExistence(timeout: 5))
        app.buttons["Home"].tap()
        app.buttons["Home"].tap()
        let seeAll = app.buttons["See all My List"]
        for _ in 0..<4 where !(seeAll.exists && seeAll.isHittable) { app.swipeUp() }
        seeAll.tap()
        XCTAssertTrue(app.staticTexts["SAVED FOR LATER"].waitForExistence(timeout: 5))
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Furiosa'")).allElementsBoundByIndex.first { $0.isHittable }
        try XCTUnwrap(card).press(forDuration: 1.2)
        XCTAssertFalse(app.buttons["Open"].exists)
        goTo(app, "Go to Movie")
    }
}
