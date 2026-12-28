import XCTest

/// Real data: "star wars" should keep loading more results as you scroll (TMDB pages beyond the first 20).
@MainActor
final class SearchUITests: XCTestCase {
    func testSearchLoadsMorePagesOnScroll() throws {
        let app = XCUIApplication()
        app.launch()
        guard app.buttons["Search"].waitForExistence(timeout: 25) else { throw XCTSkip("not signed in on this simulator") }
        app.buttons["Search"].tap()
        let field = app.textFields["Movies, shows, people"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        field.typeText("star wars")
        sleep(3)
        // The grid only keeps what's on screen: count the different titles seen on the way down. A TMDB page has 20.
        var seen = Set<String>()
        func look() {
            for label in app.buttons.allElementsBoundByIndex.map(\.label)
            where label.localizedCaseInsensitiveContains("star wars") || label.localizedCaseInsensitiveContains("mandalorian") { seen.insert(label) }
        }
        look()
        for _ in 0..<16 where seen.count <= 20 {
            // On the results: the middle of the screen is the keyboard.
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)))
            sleep(1)
            look()
        }
        print("=== star wars titles seen: \(seen.count)")
        XCTAssertGreaterThan(seen.count, 20, "scrolling should load more results")
    }
}
