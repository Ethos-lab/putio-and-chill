import XCTest

/// Kids profiles on Apple TV. `-demoKids`: "Kids" is 13 (focus: Right from Alex), the PIN is 1234.
@MainActor
final class TVKidsUITests: XCTestCase {
    let remote = XCUIRemote.shared

    func press(_ button: XCUIRemote.Button, times: Int = 1) {
        for _ in 0..<times { remote.press(button); sleep(1) }
    }

    func pickKids(_ app: XCUIApplication) {
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForExistence(timeout: 20))
        sleep(2)
        press(.right)
        press(.select)
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForNonExistence(timeout: 15))
    }

    func testFilesAndListsAreGoneAndTheTVReopensIntoKids() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoKids", "-demoResetSettings", "-demoScreen", "library"]
        app.launch()
        pickKids(app)
        sleep(3)
        press(.left, times: 3)   // into the sidebar
        XCTAssertFalse(app.descendants(matching: .any)["Files"].exists, "no put.io folders in Kids")
        XCTAssertFalse(app.descendants(matching: .any)["IMDb Watchlist"].exists)
        shot("tv-kids-1-sidebar")

        app.terminate()
        app.launchArguments = ["-demo", "-demoKids", "-demoScreen", "library"]
        app.launch()
        XCTAssertFalse(app.staticTexts["Who's watching?"].waitForExistence(timeout: 10), "straight into the Kids profile")
        // Still Kids, not just no picker: the sidebar still has no Files and no IMDb Watchlist.
        press(.left, times: 3)
        XCTAssertTrue(app.descendants(matching: .any)["My List"].waitForExistence(timeout: 5), "the sidebar is open")
        XCTAssertFalse(app.descendants(matching: .any)["Files"].exists, "reopened in Kids: no put.io folders")
        XCTAssertFalse(app.descendants(matching: .any)["IMDb Watchlist"].exists, "reopened in Kids: no IMDb Watchlist")
        shot("tv-kids-2-reopened")
    }

    func focusedLabel(_ app: XCUIApplication) -> String? {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true AND label != ''")).firstMatch
        return focused.exists ? focused.label : nil
    }

    /// Opens the sidebar and goes to its top row (Switch Profile), then `downs` rows down (1: Settings), and selects it.
    func sidebar(_ app: XCUIApplication, downs: Int = 0) {
        press(.left, times: 4)
        press(.up, times: 12)   // Switch Profile is at the top of the sidebar
        press(.down, times: downs)
        press(.select)
    }

    func testSwitchProfileAsksForThePin() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoKids", "-demoResetSettings", "-demoScreen", "library"]
        app.launch()
        pickKids(app)
        sleep(2)
        sidebar(app)
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Forgot PIN?"].exists)
        XCTAssertFalse(app.staticTexts["Who's watching?"].exists, "the picker waits for the PIN")
        shot("tv-kids-3-pin")
        // A wrong PIN first: 1, 1, 1, 1.
        press(.select, times: 4)
        XCTAssertTrue(app.staticTexts["Wrong PIN. Try again."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["Who's watching?"].exists)
        // 1, 2, 3, 4 on the pad (focus is on 1; the pad is 1-2-3 / 4-5-6 / 7-8-9 / 0).
        press(.select)            // 1
        press(.right); press(.select)   // 2
        press(.right); press(.select)   // 3
        press(.down); press(.left, times: 2); press(.select)   // 4
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForExistence(timeout: 10))
        shot("tv-kids-4-unlocked")

        // Home, then Switch Profile again: locked again.
        press(.menu)
        sidebar(app, downs: 4)   // Home (Switch Profile, Settings, Search, Home)
        sleep(1)
        sidebar(app)
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 10), "locked again once left")
    }

    /// Settings in a Kids profile asks for the PIN; once in, there's no Change PIN (only an ordinary profile changes it).
    func testSettingsAsksForThePin() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoKids", "-demoResetSettings", "-demoScreen", "library"]
        app.launch()
        pickKids(app)
        sleep(2)
        sidebar(app, downs: 1)
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.descendants(matching: .any)["Playback"].exists, "Settings waits for the PIN")
        shot("tv-kids-5-settings-gate")
        press(.select)
        press(.right); press(.select)
        press(.right); press(.select)
        press(.down); press(.left, times: 2); press(.select)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Playback'")).firstMatch
            .waitForExistence(timeout: 10), "Settings opens")
        XCTAssertFalse(app.descendants(matching: .any)["settings-change-pin"].exists, "no Change PIN in a Kids profile")
    }

    /// Settings → Change PIN in an ordinary profile: the current PIN, then a new one twice; the old one is then refused.
    func testChangingThePin() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoKids", "-demoResetSettings", "-demoScreen", "library"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForExistence(timeout: 20))
        sleep(2)
        press(.right)
        press(.left)
        XCTAssertEqual(focusedLabel(app), "Alex")
        press(.select)
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForNonExistence(timeout: 15))
        sleep(2)
        sidebar(app, downs: 1)
        sleep(1)
        XCTAssertFalse(app.staticTexts["Enter PIN"].exists, "no PIN outside a Kids profile")
        for _ in 0..<6 where focusedLabel(app) != "Change PIN" { press(.up) }
        XCTAssertEqual(focusedLabel(app), "Change PIN")
        press(.select)
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 10))
        press(.select)
        press(.right); press(.select)
        press(.right); press(.select)
        press(.down); press(.left, times: 2); press(.select)   // 1234
        XCTAssertTrue(app.staticTexts["Enter a new PIN"].waitForExistence(timeout: 5))
        press(.select, times: 4)   // 4444 (focus stayed on 4)
        XCTAssertTrue(app.staticTexts["Enter it again"].waitForExistence(timeout: 5))
        press(.select, times: 4)
        XCTAssertTrue(app.staticTexts["Enter it again"].waitForNonExistence(timeout: 10), "changed: the cover closes")

        // Again: 1234 is refused now, 4444 goes on.
        for _ in 0..<3 where focusedLabel(app) != "Change PIN" { press(.up) }
        press(.select)
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 10))
        press(.select)
        press(.right); press(.select)
        press(.right); press(.select)
        press(.down); press(.left, times: 2); press(.select)
        XCTAssertTrue(app.staticTexts["Wrong PIN. Try again."].waitForExistence(timeout: 5), "the old PIN is refused")
        press(.select, times: 4)
        XCTAssertTrue(app.staticTexts["Enter a new PIN"].waitForExistence(timeout: 5), "the new PIN works")
        press(.menu)
        XCTAssertTrue(app.staticTexts["Enter a new PIN"].waitForNonExistence(timeout: 5), "Menu closes it")
    }

    /// No PIN set (`-demoKidsNoPin`): no digits open the gate, only Forgot PIN?, which shows put.io's code sign-in.
    func testWithNoPinSetOnlyForgotPinGoesOn() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoKidsNoPin", "-demoResetSettings", "-demoScreen", "library"]
        app.launch()
        pickKids(app)
        sleep(2)
        sidebar(app)
        XCTAssertTrue(app.staticTexts["No PIN is set yet. Use Forgot PIN? to sign in to put.io and make one."]
            .waitForExistence(timeout: 10))
        XCTAssertEqual(focusedLabel(app), "Forgot PIN?", "focus starts on Forgot PIN?")
        // Up into the keys: 0000 and 1234 do nothing.
        press(.up)
        press(.select, times: 4)
        XCTAssertFalse(app.staticTexts["Who's watching?"].exists)
        XCTAssertFalse(app.staticTexts["Wrong PIN. Try again."].exists, "the keys are off")
        shot("tv-kids-6-no-pin")
        press(.down)
        if focusedLabel(app) != "Forgot PIN?" { press(.left) }
        press(.select)
        XCTAssertTrue(app.staticTexts["Sign in with the put.io account this app uses."].waitForExistence(timeout: 10)
            || app.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'the put.io account this app uses.'")).firstMatch.exists)
        shot("tv-kids-7-forgot")
        press(.menu)
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 5), "Menu leaves Forgot PIN?")
        XCTAssertFalse(app.staticTexts["Who's watching?"].exists)
    }

    /// An ordinary profile makes a Kids profile: the switch, the birth month and year, then the PIN, made first (no PIN
    /// with `-demoProfiles`).
    func testMakingAKidsProfileAsksForAPin() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoResetSettings", "-demoScreen", "profile-edit"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Edit Profile"].waitForExistence(timeout: 15), "the editor opens")
        sleep(2)
        let toggle = app.descendants(matching: .any)["profile-kids"]
        XCTAssertTrue(toggle.exists, "the Kids switch for a profile other than main")
        // Down from the name to the switch.
        for _ in 0..<3 where focusedLabel(app) != "Kids profile" { press(.down) }
        XCTAssertEqual(focusedLabel(app), "Kids profile")
        press(.select)
        XCTAssertTrue(app.descendants(matching: .any)["profile-birth-year"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Shows only movies and series rated for their age. Everything else is hidden."].exists)
        shot("tv-kids-8-editor")
        // Down to Save.
        for _ in 0..<6 where focusedLabel(app) != "Save" { press(.down) }
        XCTAssertEqual(focusedLabel(app), "Save")
        press(.select)
        XCTAssertTrue(app.staticTexts["Create a PIN"].waitForExistence(timeout: 10), "the first Kids profile makes the PIN")
        shot("tv-kids-9-create-pin")
        press(.select, times: 4)
        XCTAssertTrue(app.staticTexts["Enter it again"].waitForExistence(timeout: 5))
        press(.select, times: 4)
        XCTAssertTrue(app.staticTexts["Edit Profile"].waitForNonExistence(timeout: 10), "saved")
        XCTAssertTrue(app.staticTexts["Who's watching?"].exists)
    }

    func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}
