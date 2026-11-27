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
        let inTheFile = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'In the File'")).firstMatch
        scroll(app, to: inTheFile)
        XCTAssertTrue(inTheFile.exists, "a row's source line says In the File")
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
        let timingHeader = app.staticTexts["subtitles-section-timing"]
        XCTAssertTrue(timingHeader.waitForExistence(timeout: 5), "the Timing section has its header")
        XCTAssertLessThan(timingHeader.frame.minY, timing.frame.minY)
        // At the top of the sheet nothing else sits above Timing (AirPlay, Audio, Style, Off come after it).
        let others = [app.staticTexts["subtitles-section-airplay"], app.staticTexts["subtitles-section-audio"],
                      app.descendants(matching: .any)["subtitle-style"].firstMatch, app.buttons["subtitle-off"]]
        let present = others.filter(\.exists)
        XCTAssertFalse(present.isEmpty, "some section follows Timing on screen")
        for other in present {
            XCTAssertLessThan(timingHeader.frame.minY, other.frame.minY, "Timing is the first section: \(other.identifier)")
        }
        app.buttons["timing-step--5"].tap()
        app.buttons["timing-step--5"].tap()
        XCTAssertEqual(timing.label, "−10.0 s")
        attach("subtitles-timing-top")
        app.buttons["timing-reset"].tap()
        XCTAssertEqual(timing.label, "In sync")

        // French's group comes before English's (the first preferred language first). The list is lazy and the sheet
        // short: back to the top, then small drags down; the first group header seen must be French's.
        let french = app.staticTexts["subtitle-row-fr"]
        let english = app.staticTexts["subtitle-row-en"]
        for _ in 0..<15 { dragSheet(app, up: false) }
        var frenchSeen = false
        for _ in 0..<40 {
            let frenchNow = french.exists && french.isHittable
            let englishNow = english.exists && english.isHittable
            if englishNow, !frenchSeen, !frenchNow { XCTFail("English's group came before French's"); break }
            if frenchNow, englishNow {
                XCTAssertLessThan(french.frame.minY, english.frame.minY, "French first: it's the first preferred language")
            }
            if frenchNow { frenchSeen = true }
            if frenchSeen, englishNow { break }
            dragSheet(app, up: true)
        }
        XCTAssertTrue(frenchSeen, "French's group is in the sheet")
        XCTAssertTrue(english.exists, "English's group is in the sheet")
        attach("subtitles-grouped")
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

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
