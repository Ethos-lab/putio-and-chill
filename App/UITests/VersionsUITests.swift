import XCTest

@MainActor
final class VersionsUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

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

    private func open(_ more: [String] = []) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoResetSettings", "-demoScreen", "versions", "-demoManyVersions"] + more
        app.launch()
        XCTAssertTrue(app.staticTexts["Choose a version"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Recommended"].waitForExistence(timeout: 15), "one version is recommended once the search is done")
        return app
    }

    /// Pulls the half-height sheet to full height by its title. A swipe that starts there may only tug it otherwise, and
    /// it springs back.
    private func pullUp(_ app: XCUIApplication) {
        let title = app.staticTexts["Choose a version"].firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        title.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05)))
        sleep(1)
    }

    /// The recommended version on top, then a few of each resolution in plain words; file names and sources only on
    /// request.
    func testListIsShortAndPlain() {
        let app = open()
        sleep(1)
        shot("versions-1-opened")
        XCTAssertTrue(app.buttons["versions.getRecommended"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'WEBRip'")).firstMatch.exists, "no file names in the list")
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Found on'")).firstMatch.exists)

        pullUp(app)
        shot("versions-2-large")
        let more = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Show ' AND label ENDSWITH '1080p'")).firstMatch
        for _ in 0..<4 where !(more.exists && more.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(more.isHittable, "the long 1080p list starts short")
        shot("versions-3-more")
        more.tap()
        XCTAssertTrue(more.waitForNonExistence(timeout: 5))
    }

    /// A tap on a version sends nothing: it opens it, with the file's name, where it was found and Get.
    func testTapOpensAVersion() {
        let app = open()
        app.buttons["4K"].tap()
        let row = app.buttons.matching(identifier: "versions.row").firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        if !row.isHittable { app.swipeUp() }
        row.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '2160p'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Found on'")).firstMatch.exists)
        sleep(1)
        shot("versions-4-open")
        let get = app.buttons.matching(NSPredicate(format: "label == 'Get This Version' AND identifier != 'versions.getRecommended'")).firstMatch
        XCTAssertTrue(get.isHittable, "an opened version's Get is on screen without scrolling")
        get.tap()
        XCTAssertTrue(app.staticTexts["Choose a version"].waitForNonExistence(timeout: 10), "Get sends it and closes the sheet")
    }

    /// A cinema recording is marked, listed apart from the real 1080p versions, and says what's wrong when opened. It has
    /// the most seeders here and still isn't recommended.
    func testCinemaRecordingIsMarked() {
        let app = open()
        pullUp(app)
        let cam = app.buttons.matching(NSPredicate(format: "identifier == 'versions.row' AND label CONTAINS 'CAM'")).firstMatch
        for _ in 0..<8 where !(cam.exists && cam.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(cam.isHittable)
        XCTAssertTrue(app.staticTexts["CAM & Low Quality"].exists)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Low Quality Sound'")).firstMatch.exists)
        shot("versions-6-cam")
        cam.tap()
        XCTAssertTrue(app.staticTexts["Filmed in a cinema: poor picture and sound."].waitForExistence(timeout: 5))
        sleep(1)
        shot("versions-7-cam-open")
    }

    func testLargestText() {
        let app = open(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityL"])
        app.swipeUp()
        sleep(1)
        shot("versions-5-large-text")
        XCTAssertTrue(app.buttons.matching(identifier: "versions.row").firstMatch.exists)
    }
}
