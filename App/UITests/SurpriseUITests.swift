import XCTest

@MainActor
final class SurpriseUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    /// Full-screen Surprise me: shuffle, swap in an alternative, open it.
    func testShuffleChooseAlternativeAndOpen() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "surprise"]
        app.launch()
        let shuffle = app.buttons["Shuffle"]
        XCTAssertTrue(shuffle.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Not feeling it?"].exists)
        shuffle.tap()
        sleep(2)

        let alternative = app.buttons.matching(NSPredicate(format: "label == 'Arrival' OR label == 'Parasite' OR label == 'Past Lives' OR label == 'Oppenheimer'")).firstMatch
        XCTAssertTrue(alternative.waitForExistence(timeout: 5))
        let name = alternative.label
        alternative.tap()
        // Tonight's pick shows its title as text, or as its logo image when TMDB has one.
        let pick = app.descendants(matching: .any).matching(NSPredicate(
            format: "(label ==[c] %@ OR label ==[c] %@) AND elementType != %d", name, name.uppercased(), XCUIElement.ElementType.button.rawValue)).firstMatch
        XCTAssertTrue(pick.waitForExistence(timeout: 5), "picked alternative becomes tonight's pick")

        app.buttons["Watch This"].tap()
        // The title page: its logo (or title) and its own Back button.
        XCTAssertTrue(app.buttons["Back"].waitForExistence(timeout: 10))
        XCTAssertTrue(pick.waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["Shuffle"].exists, "surprise page closes and the title page opens")
    }

    /// Blast from the past, beside Surprise me on Home: a pick from the (demo) IMDb ratings, with what the user did.
    func testBlastFromThePastPicksSomethingWatched() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoIMDb"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Surprise Me'")).firstMatch.waitForExistence(timeout: 20))
        let blast = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Blast from the Past'")).firstMatch
        XCTAssertTrue(blast.exists)
        attach("1-home-card")
        blast.tap()
        let note = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'You rated it'")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 20), "the pick says how the user rated it")
        XCTAssertTrue(app.buttons["Watch Again"].exists)
        XCTAssertTrue(app.staticTexts["BLAST FROM THE PAST"].exists || app.buttons["Shuffle"].exists)
        attach("2-blast")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
