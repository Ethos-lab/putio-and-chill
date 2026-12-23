import XCTest

/// Movie Night's page in Safari, as a guest: joins, likes and passes. Needs the Apple TV app running in a simulator on
/// this Mac with `-demo -demoScreen movie-night`; skipped unless `MOVIE_NIGHT` holds the page's address with the code
/// (`TEST_RUNNER_MOVIE_NIGHT='http://127.0.0.1:8080/#1234' xcodebuild test …`). Start is pressed on the TV.
@MainActor
final class MovieNightUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    func testJoinAndVote() throws {
        guard let link = ProcessInfo.processInfo.environment["MOVIE_NIGHT"], let url = URL(string: link) else {
            throw XCTSkip("needs the Apple TV app's Movie Night")
        }
        let safari = XCUIApplication(bundleIdentifier: "com.apple.mobilesafari")
        XCUIDevice.shared.system.open(url)
        XCTAssertTrue(safari.wait(for: .runningForeground, timeout: 20))
        let name = safari.textFields["Your name"].firstMatch
        XCTAssertTrue(name.waitForExistence(timeout: 20))
        shot("1-join")
        name.tap()
        name.typeText("Cam")
        safari.buttons["Join"].firstMatch.tap()
        XCTAssertTrue(safari.staticTexts["You're in, Cam"].waitForExistence(timeout: 10))
        shot("2-lobby")
        XCTAssertTrue(safari.staticTexts["1 of 3"].waitForExistence(timeout: 60), "Start wasn't pressed on the TV")
        sleep(2)
        shot("3-vote")
        safari.buttons["Pass"].firstMatch.tap()
        XCTAssertTrue(safari.staticTexts["2 of 3"].waitForExistence(timeout: 5))
        // The second one with a swipe to the right.
        sleep(1)
        let card = safari.webViews.firstMatch
        card.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.4))
            .press(forDuration: 0.05, thenDragTo: card.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.4)))
        XCTAssertTrue(safari.staticTexts["It's a match!"].waitForExistence(timeout: 10))
        sleep(1)
        shot("4-match")
        XCTAssertTrue(safari.staticTexts["Enjoy the movie"].waitForExistence(timeout: 20))
        shot("5-playing")
        // The TV has closed the page: that's no problem to report.
        sleep(12)
        XCTAssertFalse(safari.staticTexts.matching(NSPredicate(format: "label BEGINSWITH \"Can't reach the TV\"")).firstMatch.exists)
    }

    private func shot(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name; shot.lifetime = .keepAlways
        add(shot)
    }
}
