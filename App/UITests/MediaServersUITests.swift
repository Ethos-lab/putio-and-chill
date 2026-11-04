import XCTest

@MainActor
final class MediaServersUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    /// Settings has a Sources page with an Add Jellyfin Server button that opens the address form.
    func testSourcesPageOffersAddingAJellyfinServer() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        settings.tap()
        let sources = app.staticTexts["Media Servers"].firstMatch
        XCTAssertTrue(sources.waitForExistence(timeout: 10))
        sources.tap()
        let addServer = app.buttons["Add Jellyfin Server"]
        XCTAssertTrue(addServer.waitForExistence(timeout: 10))
        addServer.tap()
        XCTAssertTrue(app.textFields["jellyfin-address"].waitForExistence(timeout: 10))
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "add-jellyfin"; shot.lifetime = .keepAlways; add(shot)
    }

    /// Sources also offers Add Plex Account, which opens the sign-in screen: the demo code (no network).
    func testSourcesPageOffersAddingAPlexAccount() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        settings.tap()
        let sources = app.staticTexts["Media Servers"].firstMatch
        XCTAssertTrue(sources.waitForExistence(timeout: 10))
        sources.tap()
        let addPlex = app.buttons["Add Plex Account"]
        XCTAssertTrue(addPlex.waitForExistence(timeout: 10))
        addPlex.tap()
        XCTAssertTrue(app.navigationBars["Add Plex Account"].waitForExistence(timeout: 10))
        // Demo mode shows a fixed code without contacting plex.tv.
        let code = app.staticTexts["plex-code"]
        XCTAssertTrue(code.waitForExistence(timeout: 10), "the demo code shows")
        XCTAssertEqual(code.label, "Code D E M O")
        XCTAssertTrue(app.buttons["Open plex.tv/link"].exists)
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "add-plex"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(addPlex.waitForExistence(timeout: 10), "Cancel returns to Sources")
    }

    /// Sources offers Add WebDAV Server (an address form with an optional sign-in) and Add Folder (the Files picker).
    func testSourcesPageOffersWebDAVAndFolders() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        settings.tap()
        let sources = app.staticTexts["Media Servers"].firstMatch
        XCTAssertTrue(sources.waitForExistence(timeout: 10))
        sources.tap()
        let addFolder = app.buttons["Add Folder"]
        XCTAssertTrue(addFolder.waitForExistence(timeout: 10), "Add Folder is offered")
        let addServer = app.buttons["Add WebDAV Server"]
        XCTAssertTrue(addServer.waitForExistence(timeout: 10))
        addServer.tap()
        XCTAssertTrue(app.textFields["webdav-address"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.textFields["webdav-username"].exists)
        XCTAssertTrue(app.secureTextFields["webdav-password"].exists)
        XCTAssertTrue(app.buttons["webdav-save"].exists)
        // The demo can't add a real server: Save stays off whatever is typed, and the form says why.
        let address = app.textFields["webdav-address"]
        address.tap(); address.typeText("192.168.1.20:5005")
        XCTAssertFalse(app.buttons["webdav-save"].isEnabled, "Save is off in the demo")
        XCTAssertTrue(app.staticTexts["webdav-demo-note"].waitForExistence(timeout: 5), "the demo note shows")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); shot.name = "add-webdav"; shot.lifetime = .keepAlways; add(shot)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(addFolder.waitForExistence(timeout: 10), "Cancel returns to Sources")
        // Add Folder opens the system's folder picker (`.fileImporter`); Cancel closes it.
        addFolder.tap()
        let open = app.buttons["Open"]
        XCTAssertTrue(open.waitForExistence(timeout: 15), "the folder picker opens")
        let picker = XCTAttachment(screenshot: XCUIScreen.main.screenshot()); picker.name = "folder-picker"; picker.lifetime = .keepAlways; add(picker)
        app.buttons["Cancel"].firstMatch.tap()
        XCTAssertTrue(addFolder.waitForExistence(timeout: 10), "Cancel returns to Sources")
    }
}
