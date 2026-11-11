import XCTest

@MainActor
final class NextUpUITests: XCTestCase {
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

    /// When the credits start, the Next Episode card appears; Watch Credits hides it.
    func testNextEpisodeCardAndWatchCredits() {
        let app = launch()
        let next = app.buttons["Next episode, S2 E5"]
        XCTAssertTrue(next.waitForExistence(timeout: 40), "card appears when the credits start")
        shot("nextup-card")
        app.buttons["Watch Credits"].tap()
        XCTAssertTrue(next.waitForNonExistence(timeout: 3), "Watch Credits hides it")
    }

    /// Left alone, the Next Episode button fills up and the next episode starts by itself.
    func testCountdownPlaysTheNextEpisode() {
        let app = launch()
        XCTAssertTrue(app.buttons["Next episode, S2 E5"].waitForExistence(timeout: 40))
        let nextEpisode = app.staticTexts["Season 2 · Episode 5"]
        XCTAssertTrue(nextEpisode.waitForExistence(timeout: 20), "S2 E5 starts after the countdown")
        shot("nextup-playing")
    }

    /// A credits marker from the server after the resume point (1745 s): no card until the stream passes it.
    func testCardWaitsForTheCreditsMarker() {
        let app = launch(creditsAt: 1760)
        let next = app.buttons["Next episode, S2 E5"]
        // Playback starts at 1745 s only after Resume: 13 s later it can't have reached 1760 s yet (a 30-min
        // episode's old estimate, at 1755 s, would show the card by then).
        XCTAssertFalse(next.waitForExistence(timeout: 13), "no card before the credits start")
        shot("nextup-before-credits")
        XCTAssertTrue(next.waitForExistence(timeout: 40), "card appears once the stream passes 1760 s")
    }

    /// Resuming inside the credits (the marker at 1700 s): the card is there at once.
    func testCardIsThereInsideTheCredits() {
        let app = launch(creditsAt: 1700)
        XCTAssertTrue(app.buttons["Next episode, S2 E5"].waitForExistence(timeout: 8), "card shows at once in the credits")
    }

    private func launch(creditsAt: Int? = nil) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player-episode"] + (creditsAt.map { ["-demoCreditsAt", String($0)] } ?? [])
        app.launch()
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume from'")).firstMatch
        if resume.waitForExistence(timeout: 20) { resume.tap() }
        return app
    }
}
