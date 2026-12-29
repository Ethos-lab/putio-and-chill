import XCTest

/// "Mark as Watched" / "Mark as Unwatched" on the Apple TV: hold Select on an episode, on a season chip (both items
/// while the season is partly watched), the title page's ⋯ and a Library card.
@MainActor
final class TVWatchedMarksUITests: XCTestCase {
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

    private func focused(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true AND label != ''")).firstMatch
    }

    private func item(_ app: XCUIApplication, _ label: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
    }

    /// Moves the focus through an open menu to the item and selects it.
    private func choose(_ app: XCUIApplication, _ label: String) {
        // A context menu's focused row is an unlabelled cell over the item's label: move by where they sit.
        let target = item(app, label)
        XCTAssertTrue(target.waitForExistence(timeout: 5), label)
        let focus = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true")).firstMatch
        func onTarget() -> Bool { focus.exists && abs(focus.frame.midY - target.frame.midY) < 12 }
        for _ in 0..<8 where !onTarget() {
            XCUIRemote.shared.press(focus.frame.midY < target.frame.midY ? .down : .up)
            usleep(400_000)
        }
        XCTAssertTrue(onTarget(), "focus on \(label)")
        XCUIRemote.shared.press(.select)
        sleep(2)
    }

    private func hold() {
        XCUIRemote.shared.press(.select, forDuration: 1.6)
        sleep(1)
    }

    /// Closes an open menu without choosing anything.
    private func dismiss() {
        XCUIRemote.shared.press(.menu)
        sleep(1)
    }

    /// Severance, Season 2 with E4 watched to the end (-demoUpNextGet): the chip offers both; E4 offers Unwatched.
    func testSeasonChipAndEpisode() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoUpNextGet", "-demoScreen", "show"]
        app.launch()
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Get S2 E5'")).firstMatch.waitForExistence(timeout: 15))
        let remote = XCUIRemote.shared
        remote.press(.right)
        sleep(3)
        remote.press(.down); sleep(1)
        let chip = app.buttons.matching(identifier: "season-2").firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 5))
        for _ in 0..<6 where !chip.hasFocus {
            let now = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
            remote.press(now.frame.midX < chip.frame.midX ? .right : .left)
            usleep(500_000)
        }
        XCTAssertTrue(chip.hasFocus, "focus reaches Season 2")

        hold()
        XCTAssertTrue(item(app, "Mark Season as Watched").waitForExistence(timeout: 5))
        XCTAssertTrue(item(app, "Mark Season as Unwatched").exists, "partly watched: both")
        shot("tv-season-menu")
        dismiss()

        // Down to the episodes, Right to E4 (the shelf starts at E1).
        remote.press(.down); sleep(1)
        for _ in 0..<3 { remote.press(.right); usleep(600_000) }
        sleep(1)
        XCTAssertTrue(focused(app).label.contains("4. Episode 4"), "focus on E4, not \(focused(app).label)")
        hold()
        XCTAssertTrue(item(app, "Mark as Unwatched").waitForExistence(timeout: 5))
        XCTAssertFalse(item(app, "Mark as Watched").exists)
        shot("tv-episode-menu")
        choose(app, "Mark as Unwatched")
        hold()
        XCTAssertTrue(item(app, "Mark as Watched").waitForExistence(timeout: 5), "unwatched now")
        XCTAssertFalse(item(app, "Mark as Unwatched").exists)
        choose(app, "Mark as Watched")
        hold()
        XCTAssertTrue(item(app, "Mark as Unwatched").waitForExistence(timeout: 5), "watched again")
        dismiss()
    }

    /// A movie's title page: ⋯ → Mark as Watched, then Mark as Unwatched.
    func testTitlePageMore() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "title"]
        app.launch()
        let more = app.buttons.matching(identifier: "title-more").firstMatch
        XCTAssertTrue(more.waitForExistence(timeout: 20))
        sleep(2)
        app.enterContent()
        let remote = XCUIRemote.shared
        for _ in 0..<8 where !more.hasFocus {
            let now = app.buttons.matching(NSPredicate(format: "hasFocus == true")).firstMatch
            if abs(now.frame.midY - more.frame.midY) > 40 {
                remote.press(now.frame.midY < more.frame.midY ? .down : .up)
            } else {
                remote.press(now.frame.midX < more.frame.midX ? .right : .left)
            }
            usleep(500_000)
        }
        XCTAssertTrue(more.hasFocus, "focus reaches ⋯, not \(focused(app).label)")
        remote.press(.select)
        sleep(1)
        XCTAssertTrue(item(app, "Mark as Watched").waitForExistence(timeout: 5))
        XCTAssertFalse(item(app, "Mark as Unwatched").exists)
        shot("tv-title-menu")
        choose(app, "Mark as Watched")
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        for _ in 0..<3 where !more.hasFocus { remote.press(.right); usleep(400_000) }
        remote.press(.select)
        sleep(1)
        XCTAssertTrue(item(app, "Mark as Unwatched").waitForExistence(timeout: 5), "watched now")
        XCTAssertFalse(item(app, "Mark as Watched").exists)
        choose(app, "Mark as Unwatched")
    }

    /// A Library movie card: hold Select → Mark as Watched, then Mark as Unwatched.
    func testLibraryCard() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "library"]
        app.launch()
        sleep(5)
        app.enterContent()
        let remote = XCUIRemote.shared
        for step in 0..<14 where !focused(app).label.contains("Past Lives") {
            remote.press(step % 3 == 2 ? .right : .down)
            sleep(1)
        }
        XCTAssertTrue(focused(app).label.contains("Past Lives"), "focus on the Past Lives card, not \(focused(app).label)")
        hold()
        XCTAssertTrue(item(app, "Mark as Watched").waitForExistence(timeout: 5))
        XCTAssertFalse(item(app, "Mark as Unwatched").exists)
        shot("tv-library-menu")
        choose(app, "Mark as Watched")
        XCTAssertTrue(focused(app).label.contains("Past Lives"), "back on the card")
        hold()
        XCTAssertTrue(item(app, "Mark as Unwatched").waitForExistence(timeout: 5), "watched now")
        XCTAssertFalse(item(app, "Mark as Watched").exists)
        choose(app, "Mark as Unwatched")
    }

    /// Hold Select on any poster (here a collection's), also for a title that isn't in put.io; and back again.
    func testPosterMenu() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "collection"]
        app.launch()
        sleep(4)
        app.enterContent()
        hold()
        XCTAssertTrue(item(app, "Go to Movie").waitForExistence(timeout: 5), "a poster has the focus, not \(focused(app).label)")
        shot("tv-poster-menu")
        choose(app, "Mark as Watched")
        hold()
        XCTAssertTrue(item(app, "Mark as Unwatched").waitForExistence(timeout: 5))
        XCTAssertFalse(item(app, "Mark as Watched").exists)
        choose(app, "Mark as Unwatched")
    }
}
