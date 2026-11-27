import XCTest

@MainActor
final class TVSettingsPickerUITests: XCTestCase {
    private func shot(_ name: String) {
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? XCUIScreen.main.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }

    private func focus(_ app: XCUIApplication, _ prefix: String, max: Int = 8) {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true AND label != ''")).firstMatch
        for _ in 0..<max where !(focused.exists && focused.label.hasPrefix(prefix)) {
            XCUIRemote.shared.press(.down)
            sleep(1)
        }
    }

    /// Settings → Smart Get → Quality: the choices open, and Back returns, twice, to Settings.
    func testPickerOpensAndBackReturns() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "settings"]
        app.launch()
        sleep(6)
        let remote = XCUIRemote.shared
        // Into the page (the sidebar may have focus at launch), then down to Smart Get.
        remote.press(.right); sleep(1)
        remote.press(.right); sleep(1)
        focus(app, "Smart Get")
        remote.press(.select); sleep(2)
        shot("p1-smartget")
        focus(app, "Quality")
        remote.press(.select); sleep(2)
        shot("p2-quality")
        XCTAssertTrue(app.buttons["4K"].waitForExistence(timeout: 5), "the choices show")
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true AND label != ''")).firstMatch
        for _ in 0..<4 where !(focused.exists && focused.label.hasPrefix("4K")) {
            remote.press(.up)
            sleep(1)
        }
        remote.press(.select); sleep(2)
        shot("p3-chosen")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Quality' AND label CONTAINS '4K'")).firstMatch
            .waitForExistence(timeout: 5) || app.staticTexts["4K"].exists, "back on Smart Get, Quality is 4K")
        remote.press(.menu); sleep(2)
        shot("p4-back")
        XCTAssertTrue(app.state == .runningForeground, "Back went up to Settings, not out of the app")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Playback'")).firstMatch.exists)
        XCTAssertTrue(app.state == .runningForeground)
    }

    /// Settings → Subtitles → Subtitle Languages: French then English; English moves up, Spanish is added at the end, and
    /// the Subtitles page sums it up as "English +2".
    func testSubtitleLanguagesMoveAndAdd() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "settings", "-demoSubtitleLanguages", "fr,en", "-demoResetSettings"]
        app.launch()
        sleep(6)
        let remote = XCUIRemote.shared
        remote.press(.right); sleep(1)
        remote.press(.right); sleep(1)
        focus(app, "Subtitles")
        remote.press(.select); sleep(2)
        focus(app, "Subtitle Languages")
        remote.press(.select); sleep(2)
        let french = app.buttons["subtitle-language-fr"], english = app.buttons["subtitle-language-en"]
        XCTAssertTrue(french.waitForExistence(timeout: 5) && english.exists, "both languages are listed")
        XCTAssertLessThan(french.frame.minY, english.frame.minY, "French first")
        shot("tv-subs-settings-1-list")
        focus(app, "English")
        remote.press(.select); sleep(2)
        let moveUp = app.buttons["Move Up"]
        XCTAssertTrue(moveUp.waitForExistence(timeout: 5), "the language's choices show")
        shot("tv-subs-settings-2-choices")
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true AND label != ''")).firstMatch
        for _ in 0..<3 where !(focused.exists && focused.label == "Move Up") { remote.press(.up); sleep(1) }
        remote.press(.select); sleep(2)
        XCTAssertLessThan(english.frame.minY, french.frame.minY, "English moved up")
        focus(app, "Add Language")
        remote.press(.select); sleep(2)
        XCTAssertTrue(app.buttons["Spanish"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["French"].exists, "languages already in the list aren't offered")
        focus(app, "Spanish", max: 12)
        remote.press(.select); sleep(2)
        let spanish = app.buttons["subtitle-language-es"]
        XCTAssertTrue(spanish.waitForExistence(timeout: 5), "Spanish is added")
        XCTAssertLessThan(french.frame.minY, spanish.frame.minY, "at the end")
        shot("tv-subs-settings-3-reordered")
        remote.press(.menu); sleep(2)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Subtitle Languages' AND label CONTAINS 'English +2'"))
            .firstMatch.waitForExistence(timeout: 5) || app.staticTexts["English +2"].exists, "the summary says English +2")
        shot("tv-subs-settings-4-summary")
    }
}
