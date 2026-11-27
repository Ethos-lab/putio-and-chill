import XCTest

/// Apple TV Surprise Me: Shuffle right after Watch, then Seen it.
@MainActor
final class TVSurpriseUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    func testShuffleSitsRightAfterWatch() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "surprise"]
        app.launch()
        let shuffle = app.buttons["Shuffle"]
        let seen = app.buttons["Seen it"]
        XCTAssertTrue(shuffle.waitForExistence(timeout: 20))
        XCTAssertTrue(seen.exists)
        // The pick's row of buttons (the collapsed sidebar's items, also at the left edge, are shorter).
        let row = app.buttons.allElementsBoundByIndex
            .filter { abs($0.frame.midY - shuffle.frame.midY) < 20 && abs($0.frame.height - shuffle.frame.height) < 4 }
            .sorted { $0.frame.minX < $1.frame.minX }
        let index = row.firstIndex { $0.label == "Shuffle" }
        XCTAssertEqual(index, 1, "Shuffle is the second button, right after the Watch button")
        XCTAssertEqual(row.firstIndex { $0.label == "Seen it" }, 2)
        // Out of the sidebar (where launch leaves the focus), onto the pick's buttons.
        XCUIRemote.shared.press(.right)
        sleep(2)
        attach("surprise-tv")
    }

    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
