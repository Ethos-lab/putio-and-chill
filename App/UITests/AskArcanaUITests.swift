import XCTest

/// Ask Arcana reading sentences without Apple Intelligence.
@MainActor
final class AskArcanaUITests: XCTestCase {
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

    private func type(_ text: String, in app: XCUIApplication) {
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        let clear = app.buttons["Clear"].firstMatch
        if clear.exists { clear.tap() }
        field.tap()
        field.typeText(text)
        XCTAssertEqual(field.value as? String, text)
    }

    /// Typing a sentence is enough: no button, no Apple Intelligence.
    func testASentenceIsAnsweredWhileTyping() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "search"]
        app.launch()
        type("a movie like Heat", in: app)
        XCTAssertTrue(app.staticTexts["Like Heat (1995)"].waitForExistence(timeout: 10))
        shot("ask-like-demo")
        type("Heat", in: app)
        XCTAssertTrue(app.buttons["Ask Arcana"].waitForExistence(timeout: 10), "a title stays a title search")
        XCTAssertFalse(app.staticTexts["Like Heat (1995)"].exists)
    }

    /// Real TMDB titles, to look at: LIVE_TMDB=1 (TEST_RUNNER_LIVE_TMDB=1 for xcodebuild).
    func testRealTitles() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LIVE_TMDB"] == "1", "set LIVE_TMDB=1 to ask TMDB")
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-liveCatalog", "-demoScreen", "search"]
        app.launch()
        let queries = ["I need a movie like 11", "I need a movie like Batman", "I need a scary and gory movie", "scary and comedy",
                       "movies like Parasite but not Korean", "something light and funny after a long day",
                       "the one where they steal dreams", "hidden gem sci-fi from the 80s"]
        for (index, query) in queries.enumerated() {
            type(query, in: app)
            let header = app.staticTexts["Ask Arcana"].firstMatch
            XCTAssertTrue(header.waitForExistence(timeout: 12), query)
            sleep(4)
            shot(String(format: "live-%02d", index + 1))
            XCTAssertFalse(app.staticTexts["Nothing matched that. Try saying it a little differently."].exists, query)
        }
    }
}
