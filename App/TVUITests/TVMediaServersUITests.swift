import XCTest

/// Settings → Media Servers lists put.io and offers to add a Jellyfin server, which asks for its address first.
@MainActor
final class TVMediaServersUITests: XCTestCase {
    private let remote = XCUIRemote.shared

    private func focused(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true AND label != ''")).firstMatch
    }

    private func focus(_ app: XCUIApplication, _ prefix: String, direction: XCUIRemote.Button = .down, max: Int = 8) {
        let focus = focused(app)
        for _ in 0..<max where !(focus.exists && focus.label.hasPrefix(prefix)) {
            remote.press(direction)
            sleep(1)
        }
    }

    func testAddJellyfinServerAsksForAddress() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "settings"]
        app.launch()
        sleep(6)
        remote.press(.right); sleep(1)
        remote.press(.right); sleep(1)
        focus(app, "Media Servers", direction: .up)
        focus(app, "Media Servers")
        remote.press(.select); sleep(2)
        let add = app.descendants(matching: .any).matching(identifier: "add-jellyfin-server").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10), "Add Jellyfin Server in Media Servers")
        focus(app, "Add Jellyfin Server")
        remote.press(.select); sleep(2)
        let field = app.descendants(matching: .any).matching(identifier: "jellyfin-address").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the address field")
        remote.press(.menu); sleep(2)
        XCTAssertTrue(add.waitForExistence(timeout: 5), "Back returns to Sources")
    }

    func testAddPlexAccountShowsCodeScreen() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "settings"]
        app.launch()
        sleep(6)
        remote.press(.right); sleep(1)
        remote.press(.right); sleep(1)
        focus(app, "Media Servers", direction: .up)
        focus(app, "Media Servers")
        remote.press(.select); sleep(2)
        let add = app.descendants(matching: .any).matching(identifier: "add-plex-account").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10), "Add Plex Account in Media Servers")
        focus(app, "Add Plex Account")
        remote.press(.select); sleep(2)
        let code = app.descendants(matching: .any).matching(identifier: "plex-code").firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: 10), "the demo code shows")
        XCTAssertEqual(code.label, "Code D E M O")
        remote.press(.menu); sleep(2)
        XCTAssertTrue(add.waitForExistence(timeout: 5), "Back returns to Sources")
    }

    func testAddWebDAVServerOpensTheForm() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "settings"]
        app.launch()
        sleep(6)
        remote.press(.right); sleep(1)
        remote.press(.right); sleep(1)
        focus(app, "Media Servers", direction: .up)
        focus(app, "Media Servers")
        remote.press(.select); sleep(2)
        let add = app.descendants(matching: .any).matching(identifier: "add-webdav-server").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10), "Add WebDAV Server in Media Servers")
        focus(app, "Add WebDAV Server")
        remote.press(.select); sleep(2)
        let field = app.descendants(matching: .any).matching(identifier: "webdav-address").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10), "the address field")
        // The demo can't add a real server: the form says so and Save is off.
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "webdav-demo-note").firstMatch.waitForExistence(timeout: 5),
                      "the demo note shows")
        XCTAssertFalse(app.buttons["webdav-save"].isEnabled, "Save is off in the demo")
        remote.press(.menu); sleep(2)
        XCTAssertTrue(add.waitForExistence(timeout: 5), "Back returns to Sources")
    }
}
