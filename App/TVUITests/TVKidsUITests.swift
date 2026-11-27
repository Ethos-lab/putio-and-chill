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
