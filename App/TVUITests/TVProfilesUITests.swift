import XCTest

/// Who's watching? on Apple TV with the Siri Remote: at launch (three profiles in the demo put.io), the sidebar's
/// Switch Profile, and the editor.
@MainActor
final class TVProfilesUITests: XCTestCase {
    private let remote = XCUIRemote.shared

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

    private func focusedLabel(_ app: XCUIApplication) -> String? {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true AND label != ''")).firstMatch
        return focused.exists ? focused.label : nil
    }

    private func press(_ button: XCUIRemote.Button) {
        remote.press(button)
        sleep(1)
    }

    /// Launch asks who's watching with the main profile focused; Left/Right move between avatars, Down reaches Manage
    /// Profiles, Menu does nothing; picking one goes in. The sidebar's Switch Profile page asks again, with the profile
    /// in use focused; picking another goes Home.
    func testPickAtLaunchAndSwitchFromSidebar() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoScreen", "library", "-demoResetSettings"]
        app.launch()
        let title = app.staticTexts["Who's watching?"]
        XCTAssertTrue(title.waitForExistence(timeout: 20), "asks at launch")
        sleep(2)
        // The simulator shows focus only after the first press of the remote.
        press(.right)
        XCTAssertEqual(focusedLabel(app), "Kids", "Right from Alex (main, focused first)")
        press(.left)
        XCTAssertEqual(focusedLabel(app), "Alex")
        press(.left)
        XCTAssertEqual(focusedLabel(app), "Alex", "Left from the first avatar stays (the sidebar behind can't take focus)")
        press(.down)
        XCTAssertEqual(focusedLabel(app), "Manage Profiles")
        press(.menu)
        XCTAssertTrue(title.exists, "Menu at launch does nothing")
        shot("tv-profiles-1-launch")
        press(.select)
        XCTAssertTrue(app.staticTexts["Manage Profiles"].waitForExistence(timeout: 5))
        press(.up)
        XCTAssertNotNil(focusedLabel(app))
        press(.menu)
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Menu leaves Manage Profiles")
        XCTAssertNotNil(focusedLabel(app), "focus stays on the avatars")
        press(.down)
        press(.up)
        for _ in 0..<3 { press(.left) }
        press(.right)
        press(.right)
        XCTAssertEqual(focusedLabel(app), "Sam")
        press(.select)
        XCTAssertTrue(title.waitForNonExistence(timeout: 15), "picked: the app")
        sleep(3)
        shot("tv-profiles-2-in")

        // The sidebar: Switch Profile at the top.
        let switchItem = app.descendants(matching: .any)["Switch Profile"]
        for _ in 0..<4 where !switchItem.exists { press(.left) }
        XCTAssertTrue(switchItem.exists, "Switch Profile in the sidebar")
        // (Sidebar rows don't report focus to UI tests: Up past the top is harmless.)
        for _ in 0..<12 { press(.up) }
        shot("tv-profiles-3-sidebar")
        press(.select)
        XCTAssertTrue(title.waitForExistence(timeout: 10), "Switch Profile shows Who's watching?")
        sleep(1)
        if focusedLabel(app) == "Switch Profile" { press(.right) }
        XCTAssertEqual(focusedLabel(app), "Sam", "the profile in use is focused")
        shot("tv-profiles-4-switch")
        press(.down)
        press(.select)
        XCTAssertTrue(app.staticTexts["Manage Profiles"].waitForExistence(timeout: 5))
        press(.up)
        shot("tv-profiles-5-manage")
        press(.down)
        press(.select)
        XCTAssertTrue(title.waitForExistence(timeout: 5), "Done leaves Manage Profiles")
        press(.up)
        for _ in 0..<3 where focusedLabel(app) != "Kids" { press(.left) }
        XCTAssertEqual(focusedLabel(app), "Kids")
        press(.select)
        XCTAssertTrue(title.waitForNonExistence(timeout: 15), "picked: Home")
        sleep(2)
        shot("tv-profiles-6-home-as-kids")
    }

    /// A hundred profiles (`-demoProfiles 100`): six to a row, the rows scrolling down to Guest, last; no Add Profile,
    /// and Manage Profiles says why. Guest there only says what it is.
    func testOneHundredProfilesInRowsOfSix() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "100", "-demoResetSettings", "-demoScreen", "library"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForExistence(timeout: 20))
        sleep(2)
        // The simulator shows focus only after the first press of the remote.
        press(.right)
        press(.left)
        XCTAssertEqual(focusedLabel(app), "Alex", "main focused first")
        shot("tv-task8-1-hundred-top")
        for _ in 0..<5 { press(.right) }
        let sixth = focusedLabel(app)
        press(.right)
        XCTAssertEqual(focusedLabel(app), sixth, "six to a row")
        for _ in 0..<5 { press(.left) }
        XCTAssertEqual(focusedLabel(app), "Alex")
        // 100 profiles and Guest: 16 full rows, then the last four profiles and Guest.
        for _ in 0..<16 { press(.down) }
        for _ in 0..<4 { press(.right) }
        XCTAssertEqual(focusedLabel(app), "Guest", "Guest last, the rows scrolled down")
        XCTAssertTrue(app.descendants(matching: .any)["profile-Guest"].isHittable, "on screen")
        XCTAssertFalse(app.descendants(matching: .any)["profile-add"].exists, "no Add Profile at 100")
        shot("tv-task8-2-hundred-end")
        press(.down)
        XCTAssertEqual(focusedLabel(app), "Manage Profiles")
        press(.select)
        XCTAssertTrue(app.staticTexts["100 profiles is the most."].waitForExistence(timeout: 5))
        // Up from Done lands in the last rows (still scrolled there): Guest is the last avatar of the last row.
        press(.up)
        for _ in 0..<5 where focusedLabel(app) != "About Guest" { press(.right) }
        if focusedLabel(app) != "About Guest" { press(.down) }
        XCTAssertEqual(focusedLabel(app), "About Guest", "focus on Guest")
        shot("tv-task8-3-hundred-manage")
        press(.select)
        let note = app.staticTexts["Guest doesn't keep history. Anyone can watch here without changing your profiles."]
        XCTAssertTrue(note.waitForExistence(timeout: 5), "Guest's note")
        XCTAssertFalse(app.descendants(matching: .any)["profile-delete"].exists, "nothing to delete")
        sleep(1)
        shot("tv-task8-4-guest-note")
        press(.menu)
        XCTAssertTrue(note.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Manage Profiles"].exists)
    }

    /// Guest is last; picking it goes in.
    func testPickGuest() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoScreen", "library", "-demoResetSettings"]
        app.launch()
        let title = app.staticTexts["Who's watching?"]
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        sleep(2)
        // Alex, Kids, Sam, Guest, Add Profile.
        for _ in 0..<3 { press(.right) }
        XCTAssertEqual(focusedLabel(app), "Guest")
        press(.right)
        XCTAssertEqual(focusedLabel(app), "Add Profile", "after Guest")
        press(.left)
        shot("tv-task8-0-picker-guest")
        press(.select)
        XCTAssertTrue(title.waitForNonExistence(timeout: 15), "picked: the app, as Guest")
    }

    /// put.io's profiles can't be read: Continue as Guest opens the app.
    func testContinueAsGuest() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoProfilesFail", "-demoScreen", "library", "-demoResetSettings"]
        app.launch()
        let failed = app.staticTexts["Couldn't load your profiles."]
        XCTAssertTrue(failed.waitForExistence(timeout: 20))
        sleep(2)
        press(.down)
        press(.right)
        XCTAssertEqual(focusedLabel(app), "Continue as Guest")
        shot("tv-task8-5-failed-guest")
        press(.select)
        XCTAssertTrue(failed.waitForNonExistence(timeout: 15), "the app, as Guest")
        XCTAssertFalse(app.staticTexts["Who's watching?"].exists)
        sleep(2)
        shot("tv-task8-6-continued-as-guest")
    }

    /// With one profile Apple TV still asks at launch (a second person is invited to add theirs): the profile, Guest
    /// and Add Profile; picking it goes in.
    func testAsksWithOneProfile() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoWhoIsWatching", "-demoScreen", "library", "-demoResetSettings"]
        app.launch()
        let title = app.staticTexts["Who's watching?"]
        XCTAssertTrue(title.waitForExistence(timeout: 20), "asks at launch with one profile")
        XCTAssertTrue(app.descendants(matching: .any)["profile-add"].exists, "Add Profile beside it")
        sleep(2)
        press(.right)
        XCTAssertEqual(focusedLabel(app), "Guest", "Guest after the profile")
        press(.right)
        XCTAssertEqual(focusedLabel(app), "Add Profile")
        press(.left)
        press(.left)
        XCTAssertNotNil(focusedLabel(app))
        shot("tv-profiles-0-one-profile")
        press(.select)
        XCTAssertTrue(title.waitForNonExistence(timeout: 15), "picked: the app")
    }

    /// At launch: "Getting your profiles…" with its bar (`-demoSlowProfiles` reads them slowly), then Who's watching?;
    /// the app only after the pick.
    func testGettingYourProfilesThenWhoIsWatching() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoSlowProfiles", "-demoScreen", "library", "-demoResetSettings"]
        app.launch()
        let loading = app.staticTexts["Getting your profiles…"]
        XCTAssertTrue(loading.waitForExistence(timeout: 20), "the loading screen, not Home")
        XCTAssertTrue(app.descendants(matching: .any)["profiles-loading-progress"].exists, "with a progress bar")
        sleep(2)
        shot("tv-profiles-0-loading")
        let title = app.staticTexts["Who's watching?"]
        XCTAssertTrue(title.waitForExistence(timeout: 30), "then Who's watching?")
        XCTAssertFalse(loading.exists)
        sleep(2)
        press(.right)
        press(.left)
        XCTAssertEqual(focusedLabel(app), "Alex")
        press(.select)
        XCTAssertTrue(title.waitForNonExistence(timeout: 15), "picked: the app")
    }

    /// put.io's profiles can't be read (`-demoProfilesFail`, for the demo's first seconds): "Couldn't load your
    /// profiles." with Try Again focused, which reads them again; then Who's watching?.
    func testCouldNotLoadThenTryAgain() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoProfilesFail", "-demoScreen", "library", "-demoResetSettings"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Couldn't load your profiles."].waitForExistence(timeout: 20))
        XCTAssertTrue(app.descendants(matching: .any)["profiles-try-again"].exists, "Try Again")
        sleep(2)
        // The simulator shows focus only after the first press of the remote.
        press(.down)
        XCTAssertEqual(focusedLabel(app), "Try Again")
        shot("tv-profiles-0-failed")
        let title = app.staticTexts["Who's watching?"]
        for _ in 0..<10 where !title.exists {
            press(.select)
            _ = title.waitForExistence(timeout: 3)
        }
        XCTAssertTrue(title.exists, "Try Again read them")
    }

    /// The editor of a profile other than main: the name, the twelve icons, Save, Cancel and Delete.
    func testEditor() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoScreen", "profile-edit", "-demoResetSettings"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Edit Profile"].waitForExistence(timeout: 15), "the editor opens")
        sleep(2)
        shot("tv-profiles-7-editor")
        XCTAssertTrue(app.descendants(matching: .any)["profile-delete"].exists, "Delete for a profile other than main")
        // Down from the name to the buttons, Up into the icons.
        press(.down)
        press(.up)
        press(.right)
        shot("tv-profiles-8-editor-icon")
        press(.select)
        press(.menu)
        XCTAssertTrue(app.staticTexts["Edit Profile"].waitForNonExistence(timeout: 5), "Menu cancels")
        XCTAssertTrue(app.staticTexts["Who's watching?"].exists, "back to the picker")
    }
}
