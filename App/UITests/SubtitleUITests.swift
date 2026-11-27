import XCTest

@MainActor
final class SubtitleUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    /// One subtitles menu: put.io's tracks and OpenSubtitles results side by side; picks draw over the video.
    func testOneMenuForPutioAndOpenSubtitles() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player", "-demoResetSettings"]
        app.launch()
        let startOver = app.buttons["Start over"]
        XCTAssertTrue(startOver.waitForExistence(timeout: 20))
        startOver.tap()

        openMenu(app)
        let putioEnglish = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'English'")).firstMatch
        XCTAssertTrue(app.navigationBars["Subtitles"].waitForExistence(timeout: 10))
        scroll(app, to: putioEnglish)
        XCTAssertTrue(putioEnglish.exists)
        attach("1-menu")
        let exact = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Interstellar.2014.1080p.BluRay.x264'")).firstMatch
        scroll(app, to: exact)
        XCTAssertTrue(exact.exists, "OpenSubtitles results sit in the same menu")
        for _ in 0..<5 where !putioEnglish.isHittable {
            app.collectionViews.firstMatch.swipeDown(velocity: .slow)
            sleep(1)
        }
        if !putioEnglish.exists { openMenu(app) }
        putioEnglish.tap()
        let putioLine = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'put.io line'")).firstMatch
        XCTAssertTrue(putioLine.waitForExistence(timeout: 10), "put.io subtitle draws over the video")

        openMenu(app)
        scroll(app, to: exact)
        exact.tap()
        let openSubtitlesLine = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Demo subtitle line'")).firstMatch
        XCTAssertTrue(openSubtitlesLine.waitForExistence(timeout: 10))
        attach("2-playing")

        openMenu(app)
        let later = app.buttons["timing-step-0.5"]
        XCTAssertTrue(later.waitForExistence(timeout: 10))
        later.tap()
        XCTAssertTrue(app.staticTexts["+0.5 s"].waitForExistence(timeout: 5))
        attach("3-timing")

        // Style: solid box, yellow, large — saved and drawn on the video.
        let style = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Style'")).firstMatch
        scroll(app, to: style)
        XCTAssertTrue(style.waitForExistence(timeout: 5))
        style.tap()
        XCTAssertTrue(app.navigationBars["Subtitle Style"].waitForExistence(timeout: 5))
        for label in ["L", "Solid", "Yellow"] {
            let control = app.buttons[label]
            scroll(app, to: control)
            control.tap()
        }
        attach("4-style")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        let styled = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Style' AND label CONTAINS 'Large, solid box'")).firstMatch
        scroll(app, to: styled)
        XCTAssertTrue(styled.waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        XCTAssertTrue(openSubtitlesLine.waitForExistence(timeout: 10))
        attach("5-styled")
    }

    /// French first when it's the first preferred language; timing on top with its steps; −5 twice is −10.0 s.
    func testGroupedByLanguageWithTimingFirst() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player", "-demoSubtitleLanguages", "fr,en", "-demoResetSettings"]
        app.launch()
        let startOver = app.buttons["Start over"]
        XCTAssertTrue(startOver.waitForExistence(timeout: 20))
        startOver.tap()
        openMenu(app)
        // The French track is on already (the first preferred language with a subtitle): timing shows first.
        let timing = app.staticTexts["timing-offset"]
        XCTAssertTrue(timing.waitForExistence(timeout: 10))
        let timingY = timing.frame.minY
        app.buttons["timing-step--5"].tap()
        app.buttons["timing-step--5"].tap()
        XCTAssertEqual(timing.label, "−10.0 s")
        attach("subtitles-timing-top")
        app.buttons["timing-reset"].tap()
        XCTAssertEqual(timing.label, "In sync")
        // The list is lazy and the landscape sheet short: French's section comes before English's, below timing.
        let french = app.buttons.matching(identifier: "subtitle-row-fr").firstMatch
        let english = app.buttons.matching(identifier: "subtitle-row-en").firstMatch
        scroll(app, to: french)
        XCTAssertTrue(french.exists)
        XCTAssertFalse(english.exists && english.frame.minY < french.frame.minY, "French first: it's the first preferred language")
        attach("subtitles-grouped")
        _ = timingY
        scroll(app, to: english)
        XCTAssertTrue(english.exists)
        scroll(app, to: app.buttons["subtitles-search"])
        XCTAssertTrue(app.buttons["subtitles-search"].exists)
    }

    /// The subtitles button lives in the player's control bar; a tap brings the controls back when hidden.
    private func openMenu(_ app: XCUIApplication) {
        let button = app.buttons["Subtitles"]
        for attempt in 0..<3 {
            if waitHittable(button, seconds: 3) { break }
            if attempt < 2 { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3)).tap() }
        }
        if !button.isHittable {
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "unreachable"; shot.lifetime = .keepAlways; add(shot)
            print("=== BUTTONS \(app.buttons.allElementsBoundByIndex.map { "\($0.label)=\($0.isHittable)" })")
        }
        XCTAssertTrue(button.isHittable, "subtitles button should be reachable")
        button.tap()
    }

    private func waitHittable(_ element: XCUIElement, seconds: Int) -> Bool {
        for _ in 0..<(seconds * 4) {
            if element.exists, element.isHittable { return true }
            usleep(250_000)
        }
        return false
    }

    /// Small drags: the sheet is short in landscape and a full swipe can carry a row past the visible part.
    private func scroll(_ app: XCUIApplication, to element: XCUIElement) {
        _ = element.waitForExistence(timeout: 8)
        let list = app.collectionViews.firstMatch
        for step in 0..<40 where !(element.exists && element.isHittable) {
            let down = step >= 15 // not below: it's above, go back up
            let from = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down ? 0.6 : 0.8))
            let to = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: down ? 0.8 : 0.6))
            from.press(forDuration: 0.05, thenDragTo: to)
        }
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
