import XCTest

/// End to end on Apple TV against the local open WebDAV server (see ~/Downloads/JellyfinTest/WEBDAV.md, port 8097, no
/// sign-in). Opt in with `CHILL_WEBDAV_E2E=1`. Start from a fresh install (`xcrun simctl uninstall <sim> app.amdb.player.tv`).
@MainActor
final class WebDAVE2ETVUITests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private let remote = XCUIRemote.shared
    private var base: String { env["WEBDAV_OPEN_BASE"] ?? "http://localhost:8097" }

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(env["CHILL_WEBDAV_E2E"] == "1", "set CHILL_WEBDAV_E2E=1 to run against the local WebDAV servers")
    }

    func testWebDAVEndToEndOnTV() async throws {
        var app = XCUIApplication()
        app.launchArguments = ["-demoScreen", "settings"]
        app.launch()
        NSLog("E2E STEP add the server")
        addServer(app)

        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-demoScreen", "library"]
        app.launch()
        NSLog("E2E STEP library shows the titles")
        for title in ["Big Buck Bunny", "Sintel", "Elephants Dream", "Flash Gordon"] {
            XCTAssertTrue(label(app, title).waitForExistence(timeout: 40), "Library shows \(title)")
        }
        shot("tv-webdav-2-library")

        NSLog("E2E STEP play Big Buck Bunny")
        openTitle(app, "Big Buck Bunny")
        let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play' OR label BEGINSWITH 'Resume'")).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        focus(app, "Play", max: 3)
        remote.press(.select)
        sleep(3)
        if app.buttons["Start over"].exists { remote.press(.down); remote.press(.select) }
        sleep(35)
        shot("tv-webdav-3-playing")
        remote.press(.menu)
        sleep(4)

        NSLog("E2E STEP Continue Watching")
        app.terminate()
        app = XCUIApplication()
        app.launch()
        XCTAssertTrue(label(app, "Continue Watching").waitForExistence(timeout: 40), "Home has Continue Watching")
        XCTAssertTrue(label(app, "Big Buck Bunny").waitForExistence(timeout: 20), "Big Buck Bunny is in it")
        shot("tv-webdav-4-continue-watching")
    }

    private func addServer(_ app: XCUIApplication) {
        sleep(6)
        remote.press(.right); sleep(1)
        remote.press(.right); sleep(1)
        focus(app, "Media Servers", direction: .up)
        focus(app, "Media Servers")
        remote.press(.select); sleep(2)
        let add = app.descendants(matching: .any).matching(identifier: "add-webdav-server").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        focus(app, "Add WebDAV Server")
        remote.press(.select); sleep(2)
        let field = app.descendants(matching: .any).matching(identifier: "webdav-address").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        remote.press(.select); sleep(2)
        app.typeText(base)
        sleep(1)
        remote.press(.menu); sleep(1)
        shot("tv-webdav-1-address-typed")
        focus(app, "Save")
        remote.press(.select)
        XCTAssertTrue(add.waitForExistence(timeout: 30), "saved, back on Sources")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'source-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the server row shows")
        shot("tv-webdav-1-sources-with-server")
    }

    // MARK: Helpers

    private func label(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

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

    private func openTitle(_ app: XCUIApplication, _ title: String) {
        XCTAssertTrue(label(app, title).waitForExistence(timeout: 30), "\(title) is on screen")
        let focus = focused(app)
        let onTitle = { focus.exists && focus.label.contains(title) }
        remote.press(.right); sleep(1)
        for _ in 0..<4 where !onTitle() { remote.press(.down); sleep(1) }
        for _ in 0..<4 where !onTitle() { remote.press(.right); sleep(1) }
        XCTAssertTrue(onTitle(), "focus is on \(title)")
        remote.press(.select)
        sleep(3)
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = env["SHOTS_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}
