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

    /// No limit: eight profiles sit in one row that scrolls; Add Profile comes after the last.
    func testEightProfilesScrollSideways() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoManyProfiles", "-demoResetSettings", "-demoScreen", "library"]
        app.launch()
        XCTAssertTrue(app.staticTexts["Who's watching?"].waitForExistence(timeout: 20))
        sleep(2)
        // Main first, then by creation (all the same here), then by name: Alex, Kids, P4…P8, Sam.
        for _ in 0..<6 { press(.right) }
        XCTAssertEqual(focusedLabel(app), "P8")
        press(.right)
        XCTAssertEqual(focusedLabel(app), "Sam", "the last profile, scrolled into view")
        press(.right)
        XCTAssertEqual(focusedLabel(app), "Add Profile")
        XCTAssertTrue(app.descendants(matching: .any)["profile-add"].isHittable, "Add Profile on screen")
        shot("tv-profiles-many")
    }

    /// With one profile Apple TV still asks at launch (a second person is invited to add theirs): the profile and
    /// Add Profile; picking it goes in.
    func testAsksWithOneProfile() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoWhoIsWatching", "-demoScreen", "library", "-demoResetSettings"]
        app.launch()
        let title = app.staticTexts["Who's watching?"]
        XCTAssertTrue(title.waitForExistence(timeout: 20), "asks at launch with one profile")
        XCTAssertTrue(app.descendants(matching: .any)["profile-add"].exists, "Add Profile beside it")
        sleep(2)
        press(.right)
        XCTAssertEqual(focusedLabel(app), "Add Profile")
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
