import XCTest

/// Hold Select on a matched title's poster offers "Go to Movie" / "Go to Show" first; choosing it opens the title page.
@MainActor
final class TVGoToTitleUITests: XCTestCase {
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

    /// Hold Select on the focused card, choose "Go to …" (the menu's first item, so the focus is already on it).
    private func holdAndGoTo(_ app: XCUIApplication, _ label: String) {
        XCUIRemote.shared.press(.select, forDuration: 1.6)
        sleep(1)
        shot("tv-go-to-menu")
        let item = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5), "hold Select offers \(label)")
        XCUIRemote.shared.press(.select)
    }

    func testLibraryCardOffersGoTo() {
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
        holdAndGoTo(app, "Go to Movie")
        XCTAssertTrue(app.staticTexts["Continue Watching"].waitForNonExistence(timeout: 5))
        shot("tv-go-to-title")
    }

    func testSearchPosterOffersGoTo() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "search"]
        app.launch()
        sleep(5)
        XCTAssertTrue(app.staticTexts["Popular Searches"].waitForExistence(timeout: 10))
        let remote = XCUIRemote.shared
        remote.press(.select)
        sleep(2)
        // Down from the keyboard to the first popular poster: a card whose label is a catalog title.
        let titles = ["Furiosa", "Dune", "Interstellar", "Past Lives", "Oppenheimer", "Blade Runner", "Arrival", "Heat",
                      "Parasite", "Everything Everywhere", "Severance", "Shōgun", "The Bear", "Andor", "Slow Horses", "The Last of Us"]
        func onPoster() -> Bool { titles.contains { focused(app).label.contains($0) } }
        for _ in 0..<12 where !onPoster() {
            remote.press(.down)
            sleep(1)
        }
        XCTAssertTrue(onPoster(), "focus is on a poster, not \(focused(app).label)")
        shot("tv-search-focus")
        holdAndGoTo(app, "Go to")
        XCTAssertTrue(app.staticTexts["Popular Searches"].waitForNonExistence(timeout: 5), "the title page replaced Search")
    }

    /// A transfer card: one menu holds Go to and Cancel Download (the inner Go to menu must not hide Cancel).
    func testTransferCardMenuHoldsGoToAndCancel() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoSeasonGet", "-demoScreen", "library"]
        app.launch()
        sleep(5)
        app.enterContent()
        let remote = XCUIRemote.shared
        for step in 0..<14 where !focused(app).label.contains("Severance") {
            remote.press(step % 3 == 2 ? .right : .down)
            sleep(1)
        }
        XCTAssertTrue(app.staticTexts["Downloading to put.io"].exists, "the transfers shelf is there")
        XCTAssertTrue(focused(app).label.contains("Severance"), "focus on the transfer card, not \(focused(app).label)")
        XCUIRemote.shared.press(.select, forDuration: 1.6)
        sleep(1)
        shot("tv-transfer-menu")
        let any = app.descendants(matching: .any)
        XCTAssertTrue(any.matching(NSPredicate(format: "label BEGINSWITH 'Go to Show'")).firstMatch.waitForExistence(timeout: 5))
        XCTAssertTrue(any.matching(NSPredicate(format: "label == 'Cancel Download'")).firstMatch.exists, "Cancel Download is in the same menu")
    }
}
