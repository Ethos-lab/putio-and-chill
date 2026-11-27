import XCTest

/// Kids profiles (iPhone, iPad, Mac). `-demoKids`: the demo's "Kids" profile is 13 and the parent PIN is 1234. Dune:
/// Part Two is PG-13 (shown); Heat is R and Everything Everywhere All at Once has no rating (both hidden).
@MainActor
final class KidsUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    /// The profile avatars and the switch button aren't plain buttons to XCUITest (their button style): by identifier.
    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func launchAsKids(reset: Bool = true, pin: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", pin ? "-demoKids" : "-demoKidsNoPin"] + (reset ? ["-demoResetSettings"] : [])
        app.launch()
        let kids = element(app, "profile-Kids")
        XCTAssertTrue(kids.waitForExistence(timeout: 20), "Who's watching?")
        kids.tap()
        XCTAssertTrue(element(app, "profile-switch").waitForExistence(timeout: 20), "in, with no PIN going in")
        return app
    }

    private func search(_ text: String, in app: XCUIApplication) -> XCUIElement {
        let field = app.textFields["Movies, shows, people"]
        if !field.exists { app.buttons["Search"].firstMatch.tap() }
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        if let current = field.value as? String, !current.isEmpty, current != "Movies, shows, people" {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        field.typeText(text)
        return field
    }

    /// A result poster (its label starts with the title; "Search releases for “Heat”" doesn't).
    private func result(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    /// The search has settled with nothing to show: "No titles match." shows only once the search is done and every
    /// result's rating is in (typing hides it again until then).
    private func waitForNoMatch(in app: XCUIApplication, _ message: String) {
        XCTAssertTrue(app.staticTexts["No titles match."].waitForExistence(timeout: 20), message)
    }

    func testOnlyAgeAppropriateTitlesShow() {
        let app = launchAsKids()
        _ = search("Heat", in: app)
        waitForNoMatch(in: app, "the search for Heat settled")
        XCTAssertFalse(result("Heat", in: app).exists, "R is hidden at 13")
        _ = search("Everything", in: app)
        waitForNoMatch(in: app, "the search for Everything settled")
        XCTAssertFalse(result("Everything Everywhere", in: app).exists, "unrated is hidden")
        _ = search("Dune", in: app)
        let dune = result("Dune: Part Two", in: app)
        XCTAssertTrue(dune.waitForExistence(timeout: 15), "PG-13 shows at 13")
        dune.tap()
        let badge = app.staticTexts["age-rating"]
        XCTAssertTrue(badge.waitForExistence(timeout: 15), "the age rating on the title page")
        XCTAssertEqual(badge.label, "PG-13")
        XCTAssertFalse(app.buttons["Get & Watch"].exists, "no Get in a Kids profile")
        shot("kids-1-title")
    }

    func testALinkToAHiddenTitleSaysSo() {
        let app = launchAsKids()
        XCUIDevice.shared.system.open(URL(string: "amdb://title/movie/107")!)   // Heat
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.buttons["Open"].waitForExistence(timeout: 5) { springboard.buttons["Open"].tap() }
        XCTAssertTrue(app.staticTexts["Not available in this profile"].waitForExistence(timeout: 20))
        shot("kids-2-not-available")
    }

    func testAnOrdinaryProfileSeesEverythingAndTheBadge() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoKids", "-demoResetSettings"]
        app.launch()
        let alex = element(app, "profile-Alex")
        XCTAssertTrue(alex.waitForExistence(timeout: 20))
        alex.tap()
        XCTAssertTrue(element(app, "profile-switch").waitForExistence(timeout: 20), "in")
        _ = search("Heat", in: app)
        let heat = result("Heat", in: app)
        XCTAssertTrue(heat.waitForExistence(timeout: 15))
        heat.tap()
        let badge = app.staticTexts["age-rating"]
        XCTAssertTrue(badge.waitForExistence(timeout: 15))
        XCTAssertEqual(badge.label, "R")
    }

    private func enter(_ pin: String, in app: XCUIApplication) {
        for digit in pin { app.buttons["pin-key-\(digit)"].tap() }
    }

    func testLeavingKidsAndSettingsNeedThePin() {
        let app = launchAsKids()
        element(app, "profile-switch").tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 10), "leaving a Kids profile asks")
        enter("0000", in: app)
        XCTAssertTrue(app.staticTexts["Wrong PIN. Try again."].waitForExistence(timeout: 10))
        shot("kids-3-wrong-pin")
        enter("1234", in: app)
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForExistence(timeout: 10))
        element(app, "profiles-close").tap()

        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 10), "Settings asks too")
        XCTAssertTrue(app.buttons["Forgot PIN?"].exists)
        shot("kids-6-settings-gate")
        enter("1234", in: app)
        XCTAssertTrue(element(app, "settings-profiles").waitForExistence(timeout: 10), "Settings, after the PIN")
        XCTAssertFalse(element(app, "settings-change-pin").exists, "no Change PIN inside a Kids profile")
    }

    /// A Kids profile with no PIN set anywhere (made on another device or by an older build): no digits open the gate;
    /// it says a PIN must be set, and only Forgot PIN? (put.io's sign-in, not tested: it's put.io's own page) goes on.
    func testWithNoPinSetNoDigitsOpenTheGate() {
        let app = launchAsKids(pin: false)
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["No PIN is set yet. Use Forgot PIN? to sign in to put.io and make one."].exists)
        XCTAssertTrue(app.buttons["Forgot PIN?"].exists, "the way through")
        XCTAssertFalse(app.buttons["pin-key-1"].isEnabled, "the keys are off")
        shot("kids-9-no-pin")
        for pin in ["1234", "0000"] {
            for digit in pin { app.buttons["pin-key-\(digit)"].tap() }
        }
        sleep(1)
        XCTAssertTrue(app.staticTexts["Enter PIN"].exists, "still asking")
        XCTAssertFalse(element(app, "settings-profiles").exists, "Settings stays shut")
        XCTAssertFalse(app.staticTexts["Wrong PIN. Try again."].exists, "nothing was checked")
        element(app, "pin-cancel").tap()

        element(app, "profile-switch").tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 10), "leaving asks the same")
        for digit in "1234" { app.buttons["pin-key-\(digit)"].tap() }
        sleep(1)
        XCTAssertFalse(app.staticTexts["Who's watching?"].exists, "the Kids profile stays")
    }

    /// The main profile is never a Kids profile: its editor has no Kids switch (another profile's has).
    func testTheMainProfileHasNoKidsSwitch() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoResetSettings"]
        app.launch()
        XCTAssertTrue(element(app, "profile-Alex").waitForExistence(timeout: 20))
        openEditor("Sam", in: app)
        XCTAssertTrue(app.switches["profile-kids"].firstMatch.exists, "an ordinary profile has the switch")
        app.buttons["Cancel"].firstMatch.tap()
        openEditor("Alex", in: app)
        XCTAssertFalse(app.switches["profile-kids"].firstMatch.exists, "the main profile doesn't")
        XCTAssertFalse(element(app, "profile-kids").exists)
    }

    /// Manage Profiles, then the profile's avatar: its editor.
    private func openEditor(_ name: String, in app: XCUIApplication) {
        let manage = element(app, "profiles-manage")
        if manage.label == "Manage Profiles" {
            manage.tap()
            XCTAssertTrue(app.staticTexts["Manage Profiles"].waitForExistence(timeout: 5))
        }
        let tile = element(app, "profile-\(name)")
        let field = app.textFields["profile-name"]
        for _ in 0..<3 where !field.exists {
            sleep(1)
            if tile.isHittable { tile.tap() }
            _ = field.waitForExistence(timeout: 4)
        }
        XCTAssertTrue(field.exists, "\(name)'s editor")
    }

    func testFiveWrongTriesWaitAMinute() {
        let app = launchAsKids()
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 10))
        for _ in 0..<5 { enter("0000", in: app); sleep(1) }
        let locked = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Too many tries. Try again in'")).firstMatch
        XCTAssertTrue(locked.waitForExistence(timeout: 10))
        shot("kids-4-locked")
    }

    func testMakingAKidsProfileAsksForAPinTwice() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoResetSettings", "-demoScreen", "profile-add"]
        app.launch()
        let name = app.textFields["profile-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 20))
        name.tap()
        name.typeText("Mia")
        // The switch itself, at the row's trailing end (the row's middle is its label).
        app.switches["profile-kids"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["Birth year"].waitForExistence(timeout: 5), "birth month and year appear")
        shot("kids-7-editor")
        app.buttons["profile-save"].tap()
        XCTAssertTrue(app.staticTexts["Create a PIN"].waitForExistence(timeout: 10))
        shot("kids-8-create-pin")
        enter("4321", in: app)
        XCTAssertTrue(app.staticTexts["Enter it again"].waitForExistence(timeout: 5))
        enter("4321", in: app)
        XCTAssertTrue(element(app, "profile-Mia").waitForExistence(timeout: 15), "saved")
        shot("kids-5-new-kids-profile")
        // Opened again: Mia is a Kids profile.
        openEditor("Mia", in: app)
        let kids = app.switches["profile-kids"].firstMatch
        XCTAssertTrue(kids.waitForExistence(timeout: 5))
        XCTAssertEqual(kids.value as? String, "1", "saved as a Kids profile")
        XCTAssertTrue(app.staticTexts["Birth year"].exists)
    }

    /// Settings → Change PIN (an ordinary profile): the current PIN, then a new one twice; the new one is the PIN then.
    func testChangingThePin() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoKids", "-demoResetSettings"]
        app.launch()
        let alex = element(app, "profile-Alex")
        XCTAssertTrue(alex.waitForExistence(timeout: 20))
        alex.tap()
        XCTAssertTrue(element(app, "profile-switch").waitForExistence(timeout: 20), "in")
        app.buttons["Settings"].firstMatch.tap()
        let change = element(app, "settings-change-pin")
        XCTAssertTrue(change.waitForExistence(timeout: 10), "an ordinary profile opens Settings without the PIN")
        change.tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 10))
        enter("1234", in: app)
        XCTAssertTrue(app.staticTexts["Enter a new PIN"].waitForExistence(timeout: 10))
        enter("5678", in: app)
        XCTAssertTrue(app.staticTexts["Enter it again"].waitForExistence(timeout: 5))
        enter("5679", in: app)
        XCTAssertTrue(app.staticTexts["The PINs didn't match. Try again."].waitForExistence(timeout: 5))
        enter("5678", in: app)
        enter("5678", in: app)
        XCTAssertTrue(change.waitForExistence(timeout: 10))
        sleep(1)
        change.tap()
        XCTAssertTrue(app.staticTexts["Enter PIN"].waitForExistence(timeout: 10))
        enter("1234", in: app)
        XCTAssertTrue(app.staticTexts["Wrong PIN. Try again."].waitForExistence(timeout: 5), "the old PIN is gone")
        enter("5678", in: app)
        XCTAssertTrue(app.staticTexts["Enter a new PIN"].waitForExistence(timeout: 10), "the new one works")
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
