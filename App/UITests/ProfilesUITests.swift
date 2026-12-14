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

    /// A hundred profiles (`-demoProfiles 100`): Who's watching? scrolls to the last of them and Guest after it; there's
    /// no Add Profile, and Manage Profiles says why. Guest there only says what it is.
    func testOneHundredProfiles() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "100", "-demoResetSettings"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForExistence(timeout: 20))
        XCTAssertTrue(button(app, "profile-Alex").waitForExistence(timeout: 10))
        sleep(1)
        shot("ios-task8-1-hundred-top")
        let guest = button(app, "profile-Guest")
        for _ in 0..<40 where !(guest.exists && guest.isHittable) { app.swipeUp() }
        XCTAssertTrue(guest.isHittable, "Guest at the end")
        XCTAssertTrue(button(app, "profile-P100").exists, "the hundredth profile")
        XCTAssertFalse(button(app, "profile-add").exists, "no Add Profile at 100")
        let last = button(app, "profile-P100").frame
        XCTAssertTrue(guest.frame.minY > last.minY || (guest.frame.minY == last.minY && guest.frame.minX > last.minX), "Guest after the last profile")
        sleep(1)
        shot("ios-task8-2-hundred-end")
        let manage = button(app, "profiles-manage")
        for _ in 0..<3 where !manage.isHittable { app.swipeUp() }
        manage.tap()
        XCTAssertTrue(app.staticTexts["100 profiles is the most."].waitForExistence(timeout: 5))
        for _ in 0..<40 where !(guest.exists && guest.isHittable) { app.swipeUp() }
        sleep(1)
        shot("ios-task8-3-hundred-manage")
        guest.tap()
        let note = app.staticTexts["Guest doesn't keep history. Anyone can watch here without changing your profiles."]
        XCTAssertTrue(note.waitForExistence(timeout: 5), "Guest's note")
        XCTAssertFalse(app.textFields["Name"].exists, "nothing to rename")
        XCTAssertFalse(app.buttons["Delete Profile"].exists, "nor to delete")
        sleep(1)
        shot("ios-task8-4-guest-note")
        button(app, "guest-done").tap()
        XCTAssertTrue(note.waitForNonExistence(timeout: 5))
    }

    /// The title page as Alex (main, who rated it 8: `-demoRatings`) has My List and "Your rating"; switched to Guest,
    /// last in Who's watching?, the same page has neither.
    func testGuestHasNoMyListOrRating() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoRatings", "-demoResetSettings"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForExistence(timeout: 20))
        XCTAssertTrue(button(app, "profile-Alex").waitForExistence(timeout: 10))
        button(app, "profile-Alex").tap()
        let rating = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Your rating'")).firstMatch
        openFuriosa(app)
        XCTAssertTrue(app.buttons["Add to My List"].waitForExistence(timeout: 10) || app.buttons["Remove from My List"].exists,
                      "Alex has My List")
        XCTAssertTrue(rating.waitForExistence(timeout: 10), "Alex's rating shows")

        // Home, then Guest.
        app.buttons["Home"].tap()
        app.buttons["Home"].tap()
        XCTAssertTrue(button(app, "profile-switch").waitForExistence(timeout: 10))
        button(app, "profile-switch").tap()
        let guest = button(app, "profile-Guest")
        XCTAssertTrue(guest.waitForExistence(timeout: 10), "Guest is offered")
        for _ in 0..<4 where !guest.isHittable { app.swipeUp() }
        sleep(1)
        shot("ios-task8-0-picker-guest")
        guest.tap()
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForNonExistence(timeout: 15), "in as Guest")
        openFuriosa(app)
        sleep(2)
        XCTAssertFalse(app.buttons["Add to My List"].exists, "no My List for Guest")
        XCTAssertFalse(app.buttons["Remove from My List"].exists)
        XCTAssertFalse(rating.exists, "no rating for Guest (Alex's isn't Guest's)")
        shot("ios-task8-5-guest-title")
    }

    /// Opens Furiosa (the demo's first movie) from Search's popular searches. (Its title page shows the title as a
    /// logo, so Trailer marks it.)
    private func openFuriosa(_ app: XCUIApplication) {
        let search = app.tabBars.buttons["Search"].exists ? app.tabBars.buttons["Search"] : app.buttons["Search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 15))
        search.tap()
        search.tap()
        let poster = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Furiosa'")).firstMatch
        XCTAssertTrue(poster.waitForExistence(timeout: 15), "Furiosa in popular searches")
        poster.tap()
        XCTAssertTrue(app.buttons["Trailer"].waitForExistence(timeout: 15), "the title page")
    }

    /// put.io's profiles can't be read: Continue as Guest opens the app as Guest.
    func testContinueAsGuest() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoProfilesFail", "-demoResetSettings"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Couldn't load your profiles."].waitForExistence(timeout: 20))
        let guest = button(app, "profiles-guest")
        XCTAssertTrue(guest.exists, "Continue as Guest")
        guest.tap()
        XCTAssertTrue(button(app, "profile-switch").waitForExistence(timeout: 15), "the app, as Guest")
        XCTAssertFalse(app.staticTexts["Couldn't load your profiles."].exists)
        XCTAssertFalse(app.staticTexts["Who's watching?"].exists)
        sleep(2)
        shot("ios-task8-6-continued-as-guest")
        // The profiles weren't read: Who's watching? offers no Add Profile or Manage Profiles yet.
        button(app, "profile-switch").tap()
        XCTAssertTrue(button(app, "profile-Guest").waitForExistence(timeout: 10), "Who's watching?")
        XCTAssertFalse(button(app, "profile-add").exists, "no Add Profile before the profiles are read")
        XCTAssertFalse(button(app, "profiles-manage").exists, "no Manage Profiles before the profiles are read")
        shot("ios-final-1-picker-before-profiles")
    }

    /// Guest is a visitor: Settings has none of the account's things (Media Servers, Sources, put.io Folders, signing
    /// out of put.io), and keeps the viewing ones.
    func testGuestSettingsHaveNoAccountItems() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoResetSettings"]
        app.launch()
        let guest = button(app, "profile-Guest")
        XCTAssertTrue(guest.waitForExistence(timeout: 20), "Who's watching?")
        for _ in 0..<4 where !guest.isHittable { app.swipeUp() }
        guest.tap()
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForNonExistence(timeout: 15), "in as Guest")
        let gear = app.buttons["Settings"].firstMatch
        XCTAssertTrue(gear.waitForExistence(timeout: 15))
        gear.tap()
        func row(_ title: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
        }
        XCTAssertTrue(row("Playback").waitForExistence(timeout: 20), "Settings")
        XCTAssertTrue(row("Subtitles").exists, "viewing settings stay")
        XCTAssertFalse(row("Media Servers").exists, "no Media Servers for Guest")
        XCTAssertFalse(app.buttons["Sign Out"].exists, "no put.io sign-out for Guest")
        shot("ios-final-2-guest-settings-top")
        for _ in 0..<3 { app.swipeUp() }
        XCTAssertTrue(row("Storage & Downloads").waitForExistence(timeout: 5), "the end of Settings")
        XCTAssertTrue(row("Library").exists)
        XCTAssertTrue(row("About").exists, "the last section")
        XCTAssertFalse(row("Connected Services").exists, "no Connected Services for Guest")
        XCTAssertFalse(row("put.io Folders").exists, "no put.io Folders for Guest")
        XCTAssertFalse(row("Sources").exists, "no Sources for Guest")
        shot("ios-final-3-guest-settings-end")
    }
}
