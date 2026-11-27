import XCTest

/// A setting changed on a Settings page stays changed: back on the Settings list, after leaving Settings, and after a
/// relaunch (tester report on build 53: "change subtitles to English → back → still says Off").
@MainActor
final class SettingsRoundTripUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    private func shot(_ name: String) {
        let image = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: image); attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? image.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    private func subtitlesRow(_ app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Subtitles'")).firstMatch
    }

    private func launch(_ extra: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "settings"] + extra
        app.launch()
        return app
    }

    private func openSettings(_ app: XCUIApplication) {
        let gear = app.buttons["Settings"].firstMatch
        XCTAssertTrue(gear.waitForExistence(timeout: 10))
        gear.tap()
    }

    /// Subtitles → Language → English → back: the list says English; Done, Settings again: English; relaunch: English.
    func testSubtitleLanguageRoundTrip() throws {
        try roundTrip(extra: ["-demoResetSettings"])
    }

    /// The same as Sam, with several profiles. Not relaunched: the demo's profiles live in memory, so a relaunch
    /// starts them over (`AppProfilesTests.aSettingChangedHereSurvivesARefreshASaveAndARelaunch` covers it).
    func testSubtitleLanguageRoundTripWithProfiles() throws {
        try roundTrip(extra: ["-demoResetSettings", "-demoProfiles"], profile: "Sam")
    }

    private func roundTrip(extra: [String], profile: String? = nil) throws {
        var app: XCUIApplication
        if let profile {
            app = XCUIApplication()
            app.launchArguments = ["-demo"] + extra
            app.launch()
            let pick = app.buttons["profile-\(profile)"].firstMatch
            XCTAssertTrue(pick.waitForExistence(timeout: 20))
            pick.tap()
            XCTAssertTrue(app.buttons["profile-switch"].firstMatch.waitForExistence(timeout: 15))
            XCTAssertTrue(app.buttons["profile-\(profile)"].firstMatch.waitForNonExistence(timeout: 10))
            sleep(1)
            openSettings(app)
        } else {
            app = launch(extra)
        }
        let row = subtitlesRow(app)
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        XCTAssertTrue(row.label.contains("Off"), "starts Off: \(row.label)")
        row.tap()
        let add = app.descendants(matching: .any)["subtitle-languages-add"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        XCTAssertTrue(add.waitForHittable(), "Add Language is ready to tap")
        add.tap()
        let english = app.buttons["English"].firstMatch
        XCTAssertTrue(english.waitForExistence(timeout: 10), "Add Language opens its menu")
        english.tap()
        XCTAssertTrue(app.staticTexts["English"].firstMatch.waitForExistence(timeout: 5), "the page lists English")
        shot("subs-settings-list")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        sleep(1)
        shot("settings-roundtrip-1-back")
        XCTAssertTrue(subtitlesRow(app).label.contains("English"), "back on Settings: \(subtitlesRow(app).label)")

        // Leave Settings (Done) and open it again.
        app.buttons["Done"].tap()
        openSettings(app)
        XCTAssertTrue(subtitlesRow(app).waitForExistence(timeout: 10))
        sleep(1)
        shot("settings-roundtrip-2-reopened")
        XCTAssertTrue(subtitlesRow(app).label.contains("English"), "Settings opened again: \(subtitlesRow(app).label)")

        guard profile == nil else { return }
        // Relaunch (keeping what was saved).
        app.terminate()
        app = launch(extra.filter { $0 != "-demoResetSettings" })
        XCTAssertTrue(subtitlesRow(app).waitForExistence(timeout: 20))
        sleep(3)
        shot("settings-roundtrip-3-relaunched")
        XCTAssertTrue(subtitlesRow(app).label.contains("English"), "after a relaunch: \(subtitlesRow(app).label)")
    }
}
