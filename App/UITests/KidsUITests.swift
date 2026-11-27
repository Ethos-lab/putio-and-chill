import XCTest

/// Kids profiles (iPhone, iPad, Mac). `-demoKids`: the demo's "Kids" profile is 13 and the parent PIN is 1234. Dune:
/// Part Two is PG-13 (shown); Heat is R and Everything Everywhere All at Once has no rating (both hidden).
@MainActor
final class KidsUITests: XCTestCase {
    override func setUp() async throws { continueAfterFailure = false }

    /// The profile avatars and the switch button aren't plain buttons to XCUITest (their button style): by identifier.
    func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: id).firstMatch
    }

    func launchAsKids(reset: Bool = true) -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoKids"] + (reset ? ["-demoResetSettings"] : [])
        app.launch()
        let kids = element(app, "profile-Kids")
        XCTAssertTrue(kids.waitForExistence(timeout: 20), "Who's watching?")
        kids.tap()
        XCTAssertTrue(element(app, "profile-switch").waitForExistence(timeout: 20), "in, with no PIN going in")
        return app
    }

    private func search(_ text: String, in app: XCUIApplication) -> XCUIElement {
        let field = app.textFields["Movies, shows, people"]
        if !field.exists { app.buttons["Search"].firstMatch.tap() }
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.tap()
        if let current = field.value as? String, !current.isEmpty, current != "Movies, shows, people" {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        field.typeText(text)
        return field
    }

    /// A result poster (its label starts with the title; "Search releases for “Heat”" doesn't).
    private func result(_ title: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", title)).firstMatch
    }

    /// The search has settled with nothing to show: "No titles match." shows only once the search is done and every
    /// result's rating is in (typing hides it again until then).
    private func waitForNoMatch(in app: XCUIApplication, _ message: String) {
        XCTAssertTrue(app.staticTexts["No titles match."].waitForExistence(timeout: 20), message)
    }

    func testOnlyAgeAppropriateTitlesShow() {
        let app = launchAsKids()
        _ = search("Heat", in: app)
        waitForNoMatch(in: app, "the search for Heat settled")
        XCTAssertFalse(result("Heat", in: app).exists, "R is hidden at 13")
        _ = search("Everything", in: app)
        waitForNoMatch(in: app, "the search for Everything settled")
        XCTAssertFalse(result("Everything Everywhere", in: app).exists, "unrated is hidden")
        _ = search("Dune", in: app)
        let dune = result("Dune: Part Two", in: app)
        XCTAssertTrue(dune.waitForExistence(timeout: 15), "PG-13 shows at 13")
        dune.tap()
        let badge = app.staticTexts["age-rating"]
        XCTAssertTrue(badge.waitForExistence(timeout: 15), "the age rating on the title page")
        XCTAssertEqual(badge.label, "PG-13")
        XCTAssertFalse(app.buttons["Get & Watch"].exists, "no Get in a Kids profile")
        shot("kids-1-title")
    }

    func testALinkToAHiddenTitleSaysSo() {
        let app = launchAsKids()
        XCUIDevice.shared.system.open(URL(string: "amdb://title/movie/107")!)   // Heat
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.buttons["Open"].waitForExistence(timeout: 5) { springboard.buttons["Open"].tap() }
        XCTAssertTrue(app.staticTexts["Not available in this profile"].waitForExistence(timeout: 20))
        shot("kids-2-not-available")
    }

    func testAnOrdinaryProfileSeesEverythingAndTheBadge() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoKids", "-demoResetSettings"]
        app.launch()
        let alex = element(app, "profile-Alex")
        XCTAssertTrue(alex.waitForExistence(timeout: 20))
        alex.tap()
        XCTAssertTrue(element(app, "profile-switch").waitForExistence(timeout: 20), "in")
        _ = search("Heat", in: app)
        let heat = result("Heat", in: app)
        XCTAssertTrue(heat.waitForExistence(timeout: 15))
        heat.tap()
        let badge = app.staticTexts["age-rating"]
        XCTAssertTrue(badge.waitForExistence(timeout: 15))
        XCTAssertEqual(badge.label, "R")
    }

    func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}
