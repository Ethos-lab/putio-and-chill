import XCTest

/// Who's watching? on iPhone and iPad: pick a profile, switch, rename, and start a profile with this device's history.
@MainActor
final class ProfilesUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    private func button(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    private func shot(_ name: String) {
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? image.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    /// No limit: a seventh profile can be added, and Who's watching? scrolls.
    func testMoreThanSixProfiles() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoResetSettings"]
        app.launch()
        XCTAssertTrue(button(app, "profile-Alex").waitForExistence(timeout: 20))
        for name in ["P4", "P5", "P6", "P7"] {
            let add = button(app, "profile-add")
            for _ in 0..<4 where !add.isHittable { app.swipeUp() }
            add.tap()
            let field = app.textFields["profile-name"]
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            field.tap()
            field.typeText(name)
            app.buttons["profile-save"].tap()
            XCTAssertTrue(button(app, "profile-\(name)").waitForExistence(timeout: 15))
        }
        XCTAssertTrue(button(app, "profile-add").exists, "still offered after seven")
    }

    func testPickASwitchAndEdit() {
        let app = XCUIApplication()
        // The demo profiles have stable ids, so the pick of an earlier run would be remembered: start over.
        app.launchArguments = ["-demo", "-demoProfiles", "-demoResetSettings"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForExistence(timeout: 20))
        XCTAssertTrue(button(app, "profile-Sam").waitForExistence(timeout: 5))
        sleep(1)
        shot("ios-profiles-1-picker")
        button(app, "profile-Sam").tap()
        XCTAssertTrue(button(app, "profile-switch").waitForExistence(timeout: 15))
        // Past Lives is in Sam's My List only.
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForExistence(timeout: 15))
        let saved = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Past Lives'")).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 15), "Sam's My List shows Past Lives")
        shot("ios-profiles-2-sam")

        button(app, "profile-switch").tap()
        XCTAssertTrue(button(app, "profiles-manage").waitForExistence(timeout: 5))
        button(app, "profiles-manage").tap()
        let kids = button(app, "profile-Kids")
        XCTAssertTrue(kids.waitForExistence(timeout: 5))
        let name = app.textFields["Name"]
        for _ in 0..<3 where !name.exists {
            sleep(1)
            if kids.isHittable { kids.tap() }
            _ = name.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(name.exists)
        name.tap()
        name.typeText(" Club")
        app.buttons["Save"].tap()
        XCTAssertTrue(button(app, "profile-Kids Club").waitForExistence(timeout: 10))
    }

    /// A device with no profile remembered: "Getting your profiles…" with its bar instead of Home (`-demoSlowProfiles`
    /// reads them slowly), then Who's watching?; Home only after the pick.
    func testGettingYourProfilesThenWhoIsWatching() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoSlowProfiles", "-demoResetSettings"]
        app.launch()
        let loading = app.staticTexts["Getting your profiles…"]
        XCTAssertTrue(loading.waitForExistence(timeout: 20), "the loading screen, not Home")
        XCTAssertTrue(button(app, "profiles-loading-progress").exists, "with a progress bar")
        XCTAssertFalse(button(app, "profile-switch").exists, "Home isn't shown")
        sleep(2)
        shot("ios-profiles-0-loading")
        let picker = app.staticTexts["Who's watching?"]
        XCTAssertTrue(picker.waitForExistence(timeout: 30), "then Who's watching?")
        XCTAssertFalse(loading.exists)
        button(app, "profile-Sam").tap()
        XCTAssertTrue(button(app, "profile-switch").waitForExistence(timeout: 15), "Home after the pick")
    }

    /// put.io's profiles can't be read (`-demoProfilesFail`, for the demo's first seconds): "Couldn't load your
    /// profiles." with Try Again, which reads them again; then Who's watching?.
    func testCouldNotLoadThenTryAgain() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoProfilesFail", "-demoResetSettings"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Couldn't load your profiles."].waitForExistence(timeout: 20))
        let tryAgain = button(app, "profiles-try-again")
        XCTAssertTrue(tryAgain.exists, "Try Again")
        XCTAssertFalse(button(app, "profile-switch").exists, "never Home as nobody")
        sleep(1)
        shot("ios-profiles-0-failed")
        let picker = app.staticTexts["Who's watching?"]
        for _ in 0..<10 where !picker.exists {
            if tryAgain.exists, tryAgain.isHittable { tryAgain.tap() }
            _ = picker.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(picker.exists, "Try Again read them")
        XCTAssertTrue(button(app, "profile-Alex").exists)
    }

    func testAddProfileWithThisDevicesHistory() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoWhoIsWatching", "-demoUnclaimedHistory"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForExistence(timeout: 20))
        XCTAssertTrue(button(app, "profile-add").waitForExistence(timeout: 10))
        button(app, "profile-add").tap()
        let history = app.switches["profile-take-history"]
        XCTAssertTrue(history.waitForExistence(timeout: 5), "Start with this device's watch history")
        let name = app.textFields["Name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Robin")
        history.switches.firstMatch.exists ? history.switches.firstMatch.tap() : history.tap()
        sleep(1)
        shot("ios-profiles-3-add-with-history")
        app.buttons["Save"].tap()
        XCTAssertTrue(button(app, "profile-switch").waitForExistence(timeout: 20), "the app opens as the new profile")
        let gone = app.staticTexts["Who's watching?"].waitForNonExistence(timeout: 10)
        if !gone { shot("ios-profiles-4-still-picker") }
        XCTAssertTrue(gone)
    }
}
