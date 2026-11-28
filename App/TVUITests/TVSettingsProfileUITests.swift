import XCTest

/// Apple TV Settings follow the profile in use: a setting changed as one profile shows as changed, and after switching
/// profile Settings shows the new profile's (not the last one's, which a change there would then have written into it).
@MainActor
final class TVSettingsProfileUITests: XCTestCase {
    private let remote = XCUIRemote.shared

    override func setUp() async throws { continueAfterFailure = false }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func focused(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true AND label != ''")).firstMatch
    }

    private func press(_ button: XCUIRemote.Button) {
        remote.press(button)
        sleep(1)
    }

    private func move(_ app: XCUIApplication, _ direction: XCUIRemote.Button, to prefix: String, max: Int = 10) {
        for _ in 0..<max where !(focused(app).exists && focused(app).label.hasPrefix(prefix)) { press(direction) }
        XCTAssertTrue(focused(app).label.hasPrefix(prefix), "focus on \(prefix): \(focused(app).label)")
    }

    private func subtitlesRow(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Subtitles'")).firstMatch
    }

    /// Opens the sidebar and picks `item` (Switch Profile is the top row, Settings the next).
    private func sidebar(_ app: XCUIApplication, downs: Int) {
        let switchItem = app.descendants(matching: .any)["Switch Profile"]
        for _ in 0..<6 where !switchItem.isHittable { press(.left) }
        for _ in 0..<12 { press(.up) }
        for _ in 0..<downs { press(.down) }
        press(.select)
        sleep(2)
    }

    func testSettingsFollowTheProfileInUse() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoProfiles", "-demoResetSettings", "-demoScreen", "settings"]
        app.launch()
        let title = app.staticTexts["Who's watching?"]
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        sleep(2)
        press(.right)
        move(app, .left, to: "Alex")
        press(.select)
        XCTAssertTrue(title.waitForNonExistence(timeout: 15))
        sleep(2)

        // As Alex: Settings → Subtitles → Subtitle Languages → Add Language → English.
        sidebar(app, downs: 1)
        press(.right)
        press(.right)
        move(app, .down, to: "Subtitles")
        XCTAssertTrue(focused(app).label.contains("Off"), "Alex starts Off: \(focused(app).label)")
        press(.select)
        move(app, .down, to: "Subtitle Languages")
        XCTAssertTrue(focused(app).label.contains("Off"), "Alex's list starts empty: \(focused(app).label)")
        press(.select)
        move(app, .down, to: "Add Language")
        press(.select)
        move(app, .down, to: "English", max: 12)
        press(.select)
        // Chosen, it's added to the list and Add Language goes back to it.
        XCTAssertTrue(app.buttons["subtitle-language-en"].waitForExistence(timeout: 5), "English is in Alex's list")
        press(.menu)
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(
            format: "label BEGINSWITH 'Subtitle Languages' AND label CONTAINS 'English'")).firstMatch.waitForExistence(timeout: 5),
            "the Subtitles page sums it up as English")
        press(.menu)
        sleep(1)
        shot("tv-settings-1-alex-english")
        XCTAssertTrue(subtitlesRow(app).label.contains("English"), "Alex: \(subtitlesRow(app).label)")

        // Switch to Sam (default settings), then Settings again: Sam's, Off.
        sidebar(app, downs: 0)
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        sleep(1)
        move(app, .right, to: "Sam")
        press(.select)
        XCTAssertTrue(title.waitForNonExistence(timeout: 15))
        sleep(2)
        sidebar(app, downs: 1)
        sleep(1)
        shot("tv-settings-2-sam")
        XCTAssertTrue(subtitlesRow(app).label.contains("Off"), "Sam's settings: \(subtitlesRow(app).label)")
    }
}
