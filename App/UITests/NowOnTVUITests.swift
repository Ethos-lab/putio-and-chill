import XCTest

/// Now on TV with an Apple TV simulator beside this one, launched with `-demoLinkPort 49500` (run by hand: `NOW_ON_TV=1`, with the TV's Connect a Phone
/// page open and Allow pressed there when it asks, then a video played on it). Skipped otherwise.
@MainActor
final class NowOnTVUITests: XCTestCase {
    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["NOW_ON_TV"] == "1", "needs an Apple TV simulator")
    }

    private func shot(_ name: String) {
        let image = XCUIScreen.main.screenshot()
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? image.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }

    func testPair() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "settings", "-demoLinkPort", "49500"]
        app.launch()
        let row = app.buttons["settings-apple-tv"].firstMatch
        for _ in 0..<5 where !row.isHittable { app.swipeUp() }
        row.tap()
        let tv = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Demo TV'")).firstMatch
        XCTAssertTrue(tv.waitForExistence(timeout: 15), "the TV is found on the network")
        shot("found")
        tv.tap()
        XCTAssertTrue(app.staticTexts["pair-code"].waitForExistence(timeout: 10))
        shot("code")
        let done = app.staticTexts.matching(NSPredicate(format: "label ENDSWITH 'is connected'")).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 90), "Allow was pressed on the TV")
        shot("connected")
    }

    func testFollowAndControl() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoLinkPort", "49500"]
        app.launch()
        let bar = app.buttons["now-on-tv"].firstMatch
        XCTAssertTrue(bar.waitForExistence(timeout: 30), "the TV plays something")
        sleep(1)
        shot("bar")
        bar.tap()
        sleep(4)
        shot("script")
        app.buttons["Pause"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 3))
        sleep(7)
        XCTAssertTrue(app.buttons["Play"].firstMatch.exists, "still paused after the TV's next word")
        shot("paused")
        app.buttons["Play"].firstMatch.tap()
        app.buttons["Forward 10 seconds"].firstMatch.tap()
        sleep(3)
        shot("forward")
        // A line of the demo's script: the TV goes there.
        let line = try XCTUnwrap((1...30).lazy.map { app.buttons["put.io line \($0)"].firstMatch }.first { $0.exists && $0.isHittable })
        let tapped = line.label
        line.tap()
        sleep(2)
        shot("line \(tapped.split(separator: " ").last ?? "")")
        app.buttons["Cast"].firstMatch.tap()
        sleep(3)
        shot("cast")
    }
}
