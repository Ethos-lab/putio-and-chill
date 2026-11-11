import XCTest

/// "How was it?" after watching (iPhone, iPad, Mac): the card when the player closes on a title watched in this play,
/// the rating on the show's episode row and on a movie's page, and the setting that turns the question off.
@MainActor
final class RatingUITests: XCTestCase {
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

    /// Severance S2 E4 resumed inside its credits (the demo server's marker at 1700 s): watched in this play.
    private func launchInTheCredits(_ extra: [String] = ["-demoResetSettings"]) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player-episode", "-demoCreditsAt", "1700"] + extra
        app.launch()
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume from'")).firstMatch
        if resume.waitForExistence(timeout: 10) { resume.tap() }
        // Playing in the credits (the stream has loaded): the Next Episode card is up.
        XCTAssertTrue(app.buttons["Next episode, S2 E5"].waitForExistence(timeout: 30), "playing in the credits")
        return app
    }

    /// Closes the player with its own close button (shown first if the controls have faded).
    /// `settle`: wait a moment first (false in the credits, before the countdown starts the next episode).
    private func closePlayer(_ app: XCUIApplication, settle: Bool = true) {
        let close = app.buttons["Close"]
        // Up with its controls, or with them already faded.
        _ = close.waitForExistence(timeout: 20)
        if settle { sleep(2) }
        // The controls fade (and leave the screen): a tap on the picture brings them back.
        for _ in 0..<6 where !(close.exists && close.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
            sleep(2)
        }
        XCTAssertTrue(close.exists && close.isHittable, "the close button shows")
        close.tap()
    }

    /// The card upright (the player leaves the phone on its side), for the screenshot.
    private func upright(_ app: XCUIApplication) {
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
    }

    private func card(_ app: XCUIApplication) -> XCUIElement { app.staticTexts["How was it?"] }

    /// Library → Severance: the show's page, on the season being watched.
    private func openSeverance(_ app: XCUIApplication) {
        let library = app.buttons["Library"].firstMatch
        XCTAssertTrue(library.waitForExistence(timeout: 10))
        library.tap()
        let show = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Severance'")).firstMatch
        XCTAssertTrue(show.waitForExistence(timeout: 15), "Severance is in the Library")
        show.tap()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Season 2'")).firstMatch
            .waitForExistence(timeout: 20), "the page opens on Season 2")
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 where !(element.exists && element.isHittable) {
            app.swipeUp()
            sleep(1)
        }
    }

    /// Close the player after watching → "How was it?" → 8 → Save: S2 E4's row on Severance's page shows "★ 8".
    func testRateAfterWatchingShowsOnTheEpisodeRow() {
        let app = launchInTheCredits()
        closePlayer(app, settle: false)
        XCTAssertTrue(card(app).waitForExistence(timeout: 10), "the card asks after the player has closed")
        XCTAssertTrue(app.staticTexts["Severance · S2 E4 · Episode 4"].exists, "the card names the episode")
        XCTAssertTrue(app.staticTexts["You can turn this off in Settings."].exists)
        let save = app.buttons["Save"]
        XCTAssertFalse(save.isEnabled, "Save waits for a pick")
        for value in 1...10 { XCTAssertTrue(app.buttons["Rate \(value) out of 10"].exists, "button \(value)") }
        XCTAssertTrue(app.buttons["Rate on IMDb"].waitForExistence(timeout: 5), "the show's IMDb page is known")
        let eight = app.buttons["Rate 8 out of 10"]
        eight.tap()
        XCTAssertTrue(eight.isSelected, "the picked one is selected")
        XCTAssertTrue(save.isEnabled)
        // On its side (the player usually leaves the phone so): the card is full height, Save in reach.
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        XCTAssertTrue(save.isHittable, "Save shows on its side")
        shot("rating-card-landscape")
        upright(app)
        sleep(1)
        XCTAssertTrue(save.isHittable)
        shot("rating-card")
        save.tap()
        XCTAssertTrue(card(app).waitForNonExistence(timeout: 5), "Save closes the card")

        openSeverance(app)
        let mine = app.descendants(matching: .any)["Your rating, 8 out of 10"].firstMatch
        scrollTo(mine, in: app)
        XCTAssertTrue(mine.exists, "S2 E4's row shows the rating")
        sleep(1)
        shot("rating-episode-row")
    }

    /// Settings → Playback → "Ask for a rating after watching" off: closing after watching asks nothing.
    func testNoCardWithTheSettingOff() {
        var app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoResetSettings", "-demoScreen", "settings"]
        app.launch()
        let playback = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Playback'")).firstMatch
        XCTAssertTrue(playback.waitForExistence(timeout: 20))
        playback.tap()
        let toggle = app.switches["Ask for a rating after watching"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        XCTAssertEqual(toggle.value as? String, "1", "on by default")
        toggle.switches.firstMatch.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        shot("rating-setting")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        app.buttons["Done"].tap()
        sleep(1)
        app.terminate()

        app = launchInTheCredits([])
        closePlayer(app, settle: false)
        XCTAssertTrue(app.buttons["Home"].waitForExistence(timeout: 10))
        XCTAssertFalse(card(app).waitForExistence(timeout: 6), "no card with the setting off")
        app.terminate()
        // Leave the setting as it was for the other tests.
        app.launchArguments = ["-demo", "-demoResetSettings"]
        app.launch()
    }

    /// "Not now", then the same episode played again past its watched point: no card the second time.
    func testNotNowIsNotAskedAgain() {
        let app = launchInTheCredits()
        closePlayer(app, settle: false)
        XCTAssertTrue(card(app).waitForExistence(timeout: 10))
        app.buttons["Not now"].tap()
        XCTAssertTrue(card(app).waitForNonExistence(timeout: 5))

        openSeverance(app)
        let more = app.buttons["More for episode 4"].firstMatch
        scrollTo(more, in: app)
        more.tap()
        let stream = app.buttons["Stream from put.io"].firstMatch
        XCTAssertTrue(stream.waitForExistence(timeout: 5))
        stream.tap()
        let close = app.buttons["Close"]
        XCTAssertTrue(close.waitForExistence(timeout: 20), "the episode plays again")
        sleep(3)
        if !close.isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap() }
        // Past the watched point again: the scrubber near its end.
        let position = app.otherElements["Playback position"].firstMatch
        for _ in 0..<4 where !(position.exists && position.isHittable) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4)).tap()
            sleep(1)
        }
        XCTAssertTrue(position.exists, "the scrubber shows")
        position.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.5)).tap()
        sleep(3)
        closePlayer(app)
        XCTAssertTrue(app.buttons["Home"].waitForExistence(timeout: 10) || app.buttons["Back"].waitForExistence(timeout: 5))
        XCTAssertFalse(card(app).waitForExistence(timeout: 6), "asked once already")
    }

    /// A movie rated earlier: its page shows "★ 8 Your rating"; tapping it opens the card on 8, with Remove rating.
    func testTitlePageShowsYourRatingAndRemovesIt() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoResetSettings", "-demoRatings", "-demoScreen", "title"]
        app.launch()
        let chip = app.buttons["Your rating, 8 out of 10"].firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 20), "the page shows the rating")
        sleep(1)
        shot("rating-title-chip")
        chip.tap()
        XCTAssertTrue(card(app).waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Rate 8 out of 10"].isSelected, "the card opens on the rating")
        XCTAssertFalse(app.staticTexts["You can turn this off in Settings."].exists, "not asked: opened from the page")
        shot("rating-card-edit")
        app.buttons["Remove rating"].tap()
        XCTAssertTrue(card(app).waitForNonExistence(timeout: 5))
        XCTAssertTrue(chip.waitForNonExistence(timeout: 5), "the rating is gone")
    }

    /// Autoplay: S2 E4 finishes and S2 E5 starts by itself (no card in between); S2 E5 closed early asks about S2 E4.
    func testAutoplayAsksOnceAboutTheEpisodeFinished() {
        let app = launchInTheCredits()
        XCTAssertTrue(app.buttons["Next episode, S2 E5"].waitForExistence(timeout: 20), "the Next Episode card")
        XCTAssertTrue(app.staticTexts["Season 2 · Episode 5"].waitForExistence(timeout: 30), "S2 E5 starts after the countdown")
        XCTAssertFalse(card(app).exists, "nothing asked while the next episode starts")
        let startOver = app.buttons["Start over"]
        if startOver.waitForExistence(timeout: 3) { startOver.tap() }
        closePlayer(app)
        XCTAssertTrue(card(app).waitForExistence(timeout: 10), "asked once the player closes for good")
        XCTAssertTrue(app.staticTexts["Severance · S2 E4 · Episode 4"].exists, "about the episode finished")
        app.buttons["Not now"].tap()
        XCTAssertTrue(card(app).waitForNonExistence(timeout: 5))
    }

    /// Autoplay reaches S2 E5, which has a saved position; its resume prompt is cancelled, so no player starts: the
    /// episode finished (S2 E4) is asked about then, not held and lost.
    func testCancellingTheNextEpisodesResumePromptAsksAboutTheOneFinished() {
        let app = launchInTheCredits(["-demoResetSettings", "-demoNextResume"])
        let resume = app.buttons["Resume from 10:00"]
        XCTAssertTrue(resume.waitForExistence(timeout: 40), "the countdown reaches S2 E5, which asks where to start")
        XCTAssertFalse(card(app).exists, "nothing asked while the next episode starts")
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(card(app).waitForExistence(timeout: 10), "asked once S2 E5 isn't starting after all")
        XCTAssertTrue(app.staticTexts["Severance · S2 E4 · Episode 4"].exists, "about the episode finished")
        app.buttons["Not now"].tap()
        XCTAssertTrue(card(app).waitForNonExistence(timeout: 5))
    }
}
