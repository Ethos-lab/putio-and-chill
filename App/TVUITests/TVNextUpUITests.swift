import XCTest

@MainActor
final class TVNextUpUITests: XCTestCase {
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

    /// Records the screen when the credits start and after the countdown. A marker at 1755 s, 10 s after where the
    /// demo episode starts: without one, its estimate (1737 s) would have the panel up from the first frame.
    func testNextEpisodeOffer() {
        let app = launch(creditsAt: 1755)
        XCTAssertTrue(nextEpisode(in: app).waitForExistence(timeout: 40), "Next Episode once the credits start")
        shot("tv-nextup-offer")
        sleep(9)
        shot("tv-nextup-after-countdown")
    }

    /// A server marker at 1780 s: playback starts at 1745 s, so Next Episode isn't offered for the first 20 s (the
    /// old 2.5% guess, at 1755 s, offered it 10 s in), then is once the stream passes 1780 s.
    func testNextEpisodeWaitsForTheCreditsMarker() {
        let app = launch(creditsAt: 1780)
        let next = nextEpisode(in: app)
        XCTAssertFalse(next.waitForExistence(timeout: 20), "no Next Episode before the credits start")
        shot("tv-nextup-before-credits")
        XCTAssertTrue(next.waitForExistence(timeout: 45), "Next Episode once the stream passes 1780 s")
        shot("tv-nextup-at-marker")
    }

    /// A server marker at 1700 s: playback starts inside the credits, so Next Episode is offered at once.
    func testNextEpisodeIsThereInsideTheCredits() {
        let app = launch(creditsAt: 1700)
        XCTAssertTrue(nextEpisode(in: app).waitForExistence(timeout: 12), "Next Episode at once in the credits")
    }

    /// Severance S2 E4 (demo), from 1745 s.
    private func launch(creditsAt: Int) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player-episode", "-demoCreditsAt", String(creditsAt)]
        app.launch()
        return app
    }

    /// The panel's Next Episode button ("Next Episode · 8" while it counts down).
    private func nextEpisode(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Next Episode'")).firstMatch
    }
}
