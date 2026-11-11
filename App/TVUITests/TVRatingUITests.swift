import XCTest

/// "How was it?" on Apple TV with the Siri Remote: the full-screen card once the player has closed on an episode
/// watched in this play, the rating on the show's episode card and on a movie's page, autoplay asking once, and the
/// setting that turns the question off.
@MainActor
final class TVRatingUITests: XCTestCase {
    private let remote = XCUIRemote.shared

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

    private func press(_ button: XCUIRemote.Button) {
        remote.press(button)
        sleep(1)
    }

    private func focused(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true AND label != ''")).firstMatch
    }

    private func focusedLabel(_ app: XCUIApplication) -> String { focused(app).exists ? focused(app).label : "" }

    /// Moves focus with `direction` until the focused element's label passes `test`.
    @discardableResult
    private func move(_ app: XCUIApplication, _ direction: XCUIRemote.Button, max: Int = 8,
                      until test: (String) -> Bool) -> Bool {
        for _ in 0..<max where !test(focusedLabel(app)) { press(direction) }
        return test(focusedLabel(app))
    }

    private func card(_ app: XCUIApplication) -> XCUIElement { app.staticTexts["How was it?"] }

    private func homeShelf(_ app: XCUIApplication) -> XCUIElement { app.descendants(matching: .any)["shelf.Continue Watching"] }

    /// The player's Next Episode panel ("Next Episode · 8" while it counts down).
    private func nextEpisode(in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Next Episode'")).firstMatch
    }

    /// Severance S2 E4 (demo) from 1745 s, inside its credits (the demo server's marker at 1700 s): watched in this play.
    private func launchInTheCredits(_ extra: [String] = ["-demoResetSettings"]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player-episode", "-demoCreditsAt", "1700"] + extra
        app.launch()
        XCTAssertTrue(nextEpisode(in: app).waitForExistence(timeout: 40), "playing in the credits")
        return app
    }

    /// Menu until the player has gone: the Next Episode panel takes the first press (Watch Credits), Apple's player
    /// may take one to hide its controls, then it closes. Stops as soon as the card or Home is there.
    private func closePlayer(_ app: XCUIApplication) {
        for _ in 0..<5 {
            remote.press(.menu)
            sleep(2)
            if card(app).exists || (homeShelf(app).exists && homeShelf(app).isHittable) { return }
        }
    }

    private func assertTheCardAsksAboutSeverance(_ app: XCUIApplication) {
        XCTAssertTrue(card(app).waitForExistence(timeout: 10), "asked once the player has closed")
        XCTAssertTrue(app.staticTexts["Severance · S2 E4 · Episode 4"].waitForExistence(timeout: 5), "the card names the episode")
    }

    /// Close after watching → "How was it?", focus on 7 → Right, Select: 8 is saved at once and the card closes. The
    /// show's page then says "Rated 8" on S2 E4's card.
    func testRateAfterWatchingShowsOnTheEpisodeCard() {
        let app = launchInTheCredits()
        closePlayer(app)
        assertTheCardAsksAboutSeverance(app)
        XCTAssertTrue(app.staticTexts["You can turn this off in Settings."].exists)
        XCTAssertTrue(app.buttons["Not now"].exists)
        for value in 1...10 { XCTAssertTrue(app.buttons["Rate \(value) out of 10"].exists, "button \(value)") }
        XCTAssertFalse(app.buttons["Rate on IMDb"].exists, "no browser on the TV: no IMDb button")
        XCTAssertFalse(app.buttons["Save"].exists, "a number saves by itself")
        // The simulator shows focus only after the first press: Right from 7 is 8.
        press(.right)
        XCTAssertEqual(focusedLabel(app), "Rate 8 out of 10", "focus started on 7")
        shot("tv-rating-card")
        press(.select)
        XCTAssertTrue(card(app).waitForNonExistence(timeout: 5), "a number saves and closes")

        // Home → Continue Watching → Severance's Up Next card → hold Select → Go to Show. (Launched straight into the
        // player, Home's page never had focus: the sidebar has it now, as after any close here. Right goes in.)
        XCTAssertTrue(homeShelf(app).waitForExistence(timeout: 10), "back on Home")
        press(.right)
        XCTAssertTrue(move(app, .down, until: { $0.contains("Up Next · S2 E5") }), "the Up Next card: \(focusedLabel(app))")
        remote.press(.select, forDuration: 1.6)
        sleep(1)
        let goToShow = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Go to Show'")).firstMatch
        XCTAssertTrue(goToShow.waitForExistence(timeout: 5), "hold Select shows Go to Show")
        // Play is first; Go to Show next.
        press(.down)
        press(.select)
        let rated = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Rated 8'")).firstMatch
        XCTAssertTrue(rated.waitForExistence(timeout: 20), "S2 E4's card says Rated 8")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Your rating'")).firstMatch.exists,
                       "a show isn't rated as a whole")
        sleep(1)
        move(app, .down, max: 4, until: { $0.contains("Episode") })
        move(app, .right, max: 6, until: { $0.contains("Rated 8") })
        XCTAssertTrue(focusedLabel(app).contains("Rated 8"), "S2 E4's card: \(focusedLabel(app))")
        sleep(1)
        shot("tv-rating-episode-card")
    }

    /// A movie rated earlier: "Your rating 8/10" in its page's meta line.
    func testTitlePageShowsYourRating() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoResetSettings", "-demoRatings", "-demoScreen", "title"]
        app.launch()
        let line = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Your rating 8/10'")).firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 20), "the header shows the rating")
        sleep(2)
        // Focus into the page: the sidebar folds away.
        app.enterContent()
        sleep(2)
        shot("tv-rating-title")
    }

    /// Not now closes the card (it counts as asked).
    func testNotNowClosesTheCard() {
        let app = launchInTheCredits()
        closePlayer(app)
        assertTheCardAsksAboutSeverance(app)
        press(.down)
        XCTAssertTrue(move(app, .down, max: 3, until: { $0 == "Not now" }), "Not now: \(focusedLabel(app))")
        press(.select)
        XCTAssertTrue(card(app).waitForNonExistence(timeout: 5), "Not now closes it")
        XCTAssertTrue(homeShelf(app).waitForExistence(timeout: 10))
    }

    /// Autoplay: the countdown starts S2 E5 (nothing asked in between); S2 E5 closed early asks about S2 E4, and Menu
    /// is Not now.
    func testAutoplayAsksOnceAboutTheEpisodeFinished() {
        let app = launchInTheCredits()
        XCTAssertTrue(nextEpisode(in: app).waitForNonExistence(timeout: 30), "the countdown starts S2 E5")
        sleep(6)
        XCTAssertFalse(card(app).exists, "nothing asked while the next episode starts")
        closePlayer(app)
        assertTheCardAsksAboutSeverance(app)
        press(.menu)
        XCTAssertTrue(card(app).waitForNonExistence(timeout: 5), "Menu is Not now")
        XCTAssertTrue(homeShelf(app).waitForExistence(timeout: 10))
        XCTAssertFalse(card(app).waitForExistence(timeout: 4), "asked once")
    }

    /// Who's watching? up behind the player (the demo plays before anyone is picked): the card never shows over it,
    /// and the pick lets it go (it was asked of whoever watched before).
    func testNoCardOverWhoIsWatching() {
        let app = launchInTheCredits(["-demoResetSettings", "-demoProfiles"])
        let picker = app.staticTexts["Who's watching?"]
        for _ in 0..<5 where !(picker.exists && picker.isHittable) {
            remote.press(.menu)
            sleep(2)
            XCTAssertFalse(card(app).exists, "never over the player or the picker")
        }
        XCTAssertTrue(picker.waitForExistence(timeout: 10), "Who's watching? after the player")
        sleep(3)
        XCTAssertFalse(card(app).exists, "not over Who's watching?")
        shot("tv-rating-not-over-picker")
        press(.right)
        XCTAssertTrue(move(app, .left, max: 4, until: { $0 == "Alex" }), "Alex: \(focusedLabel(app))")
        press(.select)
        XCTAssertTrue(picker.waitForNonExistence(timeout: 15), "picked")
        XCTAssertFalse(card(app).waitForExistence(timeout: 5), "not asked after the pick either")
    }

    /// Settings → Playback → "Ask for a rating after watching" off: closing after watching asks nothing.
    func testNoCardWithTheSettingOff() {
        var app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoResetSettings", "-demoScreen", "settings"]
        app.launch()
        sleep(6)
        press(.right)
        press(.right)
        XCTAssertTrue(move(app, .down, until: { $0.hasPrefix("Playback") }), "Playback: \(focusedLabel(app))")
        press(.select)
        sleep(1)
        XCTAssertTrue(move(app, .down, until: { $0.hasPrefix("Ask for a rating after watching") }),
                      "the setting: \(focusedLabel(app))")
        let toggle = app.switches["Ask for a rating after watching"]
        XCTAssertEqual(toggle.value as? String, "1", "on by default")
        press(.select)
        XCTAssertEqual(toggle.value as? String, "0", "turned off")
        shot("tv-rating-setting")
        app.terminate()

        app = launchInTheCredits([])
        closePlayer(app)
        XCTAssertTrue(homeShelf(app).waitForExistence(timeout: 10), "back on Home")
        XCTAssertFalse(card(app).waitForExistence(timeout: 6), "no card with the setting off")
        app.terminate()
        // Leave the setting as it was for the other tests.
        app.launchArguments = ["-demo", "-demoResetSettings"]
        app.launch()
    }
}
