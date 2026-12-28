import XCTest

/// The remote's way through the size bar, and Retry All on downloads put.io couldn't get.
@MainActor
final class TVDownloadsRetryUITests: XCTestCase {
    private let remote = XCUIRemote.shared

    private func shot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func focus(_ app: XCUIApplication, _ prefix: String, _ button: XCUIRemote.Button = .down, max: Int = 10) {
        let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true AND label != ''")).firstMatch
        for _ in 0..<max where !(focused.exists && focused.label.hasPrefix(prefix)) {
            remote.press(button)
            sleep(1)
        }
        XCTAssertTrue(focused.exists && focused.label.hasPrefix(prefix), "focus reaches \(prefix)")
    }

    func testSizeBarMovesOneAtATimeAndJumps() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "settings", "-demoResetSettings"]
        app.launch()
        sleep(6)
        remote.press(.right); sleep(1)
        remote.press(.right); sleep(1)
        focus(app, "Smart Get")
        remote.press(.select); sleep(2)
        shot("tv-smart-get")
        focus(app, "Max size")
        remote.press(.select); sleep(2)
        let value = app.staticTexts["size-limit-value"]
        XCTAssertTrue(value.waitForExistence(timeout: 5))
        XCTAssertEqual(value.label, "10 GB")
        focus(app, "Bigger", .right, max: 4)
        remote.press(.select); sleep(1)
        remote.press(.select); sleep(1)
        XCTAssertEqual(value.label, "12 GB")
        shot("tv-size-bar")
        remote.press(.down); sleep(1)
        focus(app, "No limit", .right, max: 6)
        remote.press(.select); sleep(1)
        XCTAssertEqual(value.label, "No limit")
        remote.press(.menu); sleep(2)
        focus(app, "When put.io is full")
        remote.press(.select); sleep(2)
        XCTAssertTrue(app.buttons["Delete automatically"].waitForExistence(timeout: 5))
        shot("tv-make-room-choices")
    }

    func testRetryAllAsksAboutSpaceOnce() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoResetSettings", "-demoFailed", "-demoFull", "-demoScreen", "downloads"]
        app.launch()
        let all = app.buttons["downloads.retryAll"]
        XCTAssertTrue(all.waitForExistence(timeout: 40))
        let failed = app.buttons.matching(NSPredicate(format: "label CONTAINS 'select to retry'"))
        let three = expectation(for: NSPredicate(format: "count >= 3"), evaluatedWith: failed)
        wait(for: [three], timeout: 30)
        for _ in 0..<4 where !all.hasFocus { remote.press(.right); sleep(1); if !all.hasFocus { remote.press(.up); sleep(1) } }
        XCTAssertTrue(all.hasFocus)
        shot("tv-failed-downloads")
        remote.press(.select)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '2 downloads need 4 GB'")).firstMatch.waitForExistence(timeout: 20))
        sleep(2)
        shot("tv-make-room")
        focus(app, "Delete & Retry", .up, max: 4)
        remote.press(.select)
        let notice = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Freed 4 GB'")).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 20))
        shot("tv-retried")
    }
}
