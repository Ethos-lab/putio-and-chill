import XCTest

/// End to end against a real local Jellyfin server (see ~/JellyfinTest). Opt in with `CHILL_JELLYFIN_E2E=1`; the
/// login comes from `JELLYFIN_USER` / `JELLYFIN_PASSWORD` (pass them as `TEST_RUNNER_JELLYFIN_USER=...` to xcodebuild).
/// Start from a fresh install (`xcrun simctl uninstall <sim> app.amdb.player`).
@MainActor
final class JellyfinE2EUITests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private var base: String { env["JELLYFIN_BASE"] ?? "http://localhost:8096" }
    private let bigBuckBunny = "4216013f95730304f9d9979a8c67a36f"
    private let flashE01 = "7669b083efbc5850e68ca0fc4b9d6a14"

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(env["CHILL_JELLYFIN_E2E"] == "1", "set CHILL_JELLYFIN_E2E=1 to run against a local Jellyfin server")
    }

    func testJellyfinEndToEnd() async throws {
        let api = try await JellyfinTestAPI.login(base: base, user: try XCTUnwrap(env["JELLYFIN_USER"]), password: try XCTUnwrap(env["JELLYFIN_PASSWORD"]))
        // Leave nothing behind from an earlier run.
        try await api.setPlayed(flashE01, false)

        let app = XCUIApplication()
        app.launch()

        try await step("1 add the server with a password") { try addServerWithPassword(app) }
        try await step("2 library and home show the titles") { try checkTitles(app) }
        try await step("3 play Big Buck Bunny, position reaches the server") { try await playBigBuckBunny(app, api: api) }
        try await step("3c played on the server, it leaves Continue Watching") { try await playedOnServer(app, api: api) }
        try await step("4 Sintel (mkv) plays with English and French subtitles") { try playSintel(app) }
        try await step("5 watched on the server shows in the app") { try await watchedFromServer(app, api: api) }
        try await step("6 remove and add again with Quick Connect") { try await quickConnect(app, api: api) }
        try await step("7 remove the server, its titles go") { try removeServer(app) }
    }

    // MARK: Steps

    private func addServerWithPassword(_ app: XCUIApplication) throws {
        openSources(app)
        app.buttons["add-jellyfin-server"].tap()
        let address = app.textFields["jellyfin-address"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.tap()
        address.typeText(base)
        app.buttons["jellyfin-continue"].tap()
        let password = app.buttons["jellyfin-password"]
        XCTAssertTrue(password.waitForExistence(timeout: 15), "the server answers and offers password sign-in")
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] 'jellyfin' OR label CONTAINS[c] 'server'")).count > 0)
        shot("1-server-found")
        password.tap()
        let username = app.textFields["Username"]
        XCTAssertTrue(username.waitForExistence(timeout: 5))
        username.tap(); username.typeText(env["JELLYFIN_USER"] ?? "")
        let secure = app.secureTextFields["Password"]
        secure.tap(); secure.typeText(env["JELLYFIN_PASSWORD"] ?? "")
        shot("1-credentials-entered", redact: true)
        app.buttons["Sign In"].tap()
        XCTAssertTrue(app.buttons["add-jellyfin-server"].waitForExistence(timeout: 20), "back on Sources")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'source-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10), "the server row shows")
        shot("1-sources-with-server")
    }

    private func checkTitles(_ app: XCUIApplication) throws {
        goBackToTabs(app)
        app.buttons["Library"].tap()
        for title in ["Big Buck Bunny", "Sintel", "Elephants Dream", "Flash Gordon"] {
            let found = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch
            var seen = found.waitForExistence(timeout: 30)
            for _ in 0..<4 where !seen { app.swipeUp(); seen = found.exists }
            XCTAssertTrue(seen, "Library shows \(title)")
        }
        shot("2-library")
        app.buttons["Home"].tap()
        sleep(2)
        shot("2-home")
    }

    private func playBigBuckBunny(_ app: XCUIApplication, api: JellyfinTestAPI) async throws {
        // A movie card in the Library plays it (a started one asks whether to resume).
        openTitle(app, "Big Buck Bunny")
        let start = app.buttons["Start over"]
        if start.waitForExistence(timeout: 4) { shot("3-resume-prompt"); start.tap() }
        var opened = app.buttons["Close"].waitForExistence(timeout: 20)
        // The controls hide themselves once it plays; a tap brings them back.
        for _ in 0..<4 where !opened {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
            opened = app.buttons["Close"].waitForExistence(timeout: 4)
        }
        XCTAssertTrue(opened, "the player opens")
        sleep(30)
        shot("3-playing-30s")
        sleep(40)
        showControls(app)
        shot("3-playing-70s")
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["Home"].waitForExistence(timeout: 15))
        sleep(3)
        let seconds = try await api.positionSeconds(bigBuckBunny)
        NSLog("E2E server position for Big Buck Bunny: %d s", Int(seconds))
        XCTAssertGreaterThanOrEqual(seconds, 50, "Jellyfin has the playback position")
        app.buttons["Home"].tap()
        let row = app.descendants(matching: .any)["row.Continue Watching"]
        XCTAssertTrue(row.waitForExistence(timeout: 20), "Home has Continue Watching")
        XCTAssertTrue(row.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Big Buck Bunny'")).firstMatch.waitForExistence(timeout: 10))
        shot("3-continue-watching")
    }

    /// Big Buck Bunny is in Continue Watching: marked played on the server (another client), then the library
    /// updated in the app, its resume card goes. The server is left as it was found (unplayed, no position).
    private func playedOnServer(_ app: XCUIApplication, api: JellyfinTestAPI) async throws {
        try await api.setPlayed(bigBuckBunny, true)
        // Unmarked again even if a check below stops the test.
        let item = bigBuckBunny
        addTeardownBlock { try? await api.setPlayed(item, false) }
        goBackToTabs(app)
        app.buttons["Library"].tap()
        sleep(1)
        pullToRefresh(app)
        sleep(3)
        app.buttons["Home"].tap()
        let card = app.descendants(matching: .any)["row.Continue Watching"].descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS 'Big Buck Bunny'")).firstMatch
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: card)
        let result = await XCTWaiter.fulfillment(of: [gone], timeout: 30)
        shot("3c-continue-watching-after-played")
        XCTAssertEqual(result, .completed, "Big Buck Bunny left Continue Watching")
        try await api.setPlayed(bigBuckBunny, false)
        let left = try await api.positionSeconds(bigBuckBunny)
        XCTAssertEqual(left, 0, "the server is left clean")
    }

    private func playSintel(_ app: XCUIApplication) throws {
        openTitle(app, "Sintel")
        let start = app.buttons["Start over"]
        if start.waitForExistence(timeout: 3) { start.tap() }
        var opened = app.buttons["Close"].waitForExistence(timeout: 12)
        // The built-in player's controls hide themselves; a tap brings them back.
        for _ in 0..<4 where !opened {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap()
            opened = app.buttons["Close"].waitForExistence(timeout: 4)
        }
        if !opened { shot("4-sintel-player-did-not-open") }
        XCTAssertTrue(opened, "the player opens for Sintel")
        sleep(8)
        showControls(app)
        let before = clock(app)
        sleep(4)
        showControls(app)
        let after = clock(app)
        XCTAssertGreaterThan(after, before, "time moves (\(before) -> \(after))")
        shot("3b-sintel-controls")
        app.buttons["Subtitles"].tap()
        let english = app.buttons.matching(NSPredicate(format: "label CONTAINS 'English'")).firstMatch
        XCTAssertTrue(english.waitForExistence(timeout: 20), "English is offered")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'French' OR label CONTAINS 'Français' OR label CONTAINS 'fra'")).firstMatch.exists, "French is offered")
        shot("4-sintel-subtitle-menu")
        app.buttons["Done"].tap()
        showControls(app)
        XCTAssertTrue(app.buttons["Close"].waitForExistence(timeout: 5))
        app.buttons["Close"].tap()
        XCTAssertTrue(app.buttons["Home"].waitForExistence(timeout: 15))
    }

    private func watchedFromServer(_ app: XCUIApplication, api: JellyfinTestAPI) async throws {
        try await api.setPlayed(flashE01, true)
        defer { Task { try? await api.setPlayed(flashE01, false) } }
        openTitle(app, "Flash Gordon")
        // Pull to refresh on the title page's parent isn't needed when the library updates when opened; try both.
        pullToRefresh(app)
        let badge = app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Watched'")).firstMatch
        var seen = badge.waitForExistence(timeout: 15)
        for _ in 0..<3 where !seen { app.swipeUp(); seen = badge.waitForExistence(timeout: 3) }
        shot("5-watched-episode")
        XCTAssertTrue(seen, "episode 1 shows as watched")
        try await api.setPlayed(flashE01, false)
    }

    private func quickConnect(_ app: XCUIApplication, api: JellyfinTestAPI) async throws {
        goBackToTabs(app)
        try removeServer(app)
        app.buttons["add-jellyfin-server"].tap()
        let address = app.textFields["jellyfin-address"]
        XCTAssertTrue(address.waitForExistence(timeout: 10))
        address.tap(); address.typeText(base)
        app.buttons["jellyfin-continue"].tap()
        let quick = app.buttons["jellyfin-quick-connect"]
        XCTAssertTrue(quick.waitForExistence(timeout: 15))
        quick.tap()
        let codeLabel = app.staticTexts["jellyfin-code"]
        XCTAssertTrue(codeLabel.waitForExistence(timeout: 15), "a code shows")
        let code = codeLabel.label
        XCTAssertFalse(code.isEmpty)
        shot("6-quick-connect-code")
        try await api.authorizeQuickConnect(code)
        XCTAssertTrue(app.buttons["add-jellyfin-server"].waitForExistence(timeout: 30))
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'source-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "signed in with Quick Connect")
        shot("6-sources-after-quick-connect")
    }

    private func removeServer(_ app: XCUIApplication) throws {
        if !app.buttons["add-jellyfin-server"].exists { openSources(app) }
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'source-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.swipeLeft()
        let remove = app.buttons["Remove"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        remove.tap()
        let confirm = app.buttons["Remove"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        let gone = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: row)
        XCTAssertEqual(XCTWaiter.wait(for: [gone], timeout: 10), .completed, "the server row is gone")
        goBackToTabs(app)
        app.buttons["Library"].tap()
        sleep(2)
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Big Buck Bunny'")).firstMatch.exists, "its titles left the library")
        shot("7-library-after-remove")
    }

    // MARK: Helpers

    private func step(_ name: String, _ body: () async throws -> Void) async throws {
        NSLog("E2E STEP %@", name)
        try await body()
    }

    private func openSources(_ app: XCUIApplication) {
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 30))
        settings.tap()
        let sources = app.staticTexts["Media Servers"].firstMatch
        XCTAssertTrue(sources.waitForExistence(timeout: 10))
        sources.tap()
        XCTAssertTrue(app.buttons["add-jellyfin-server"].waitForExistence(timeout: 10))
    }

    private func goBackToTabs(_ app: XCUIApplication) {
        for _ in 0..<4 where !app.buttons["Library"].isHittable {
            if app.buttons["Back"].exists { app.buttons["Back"].tap() }
            else if app.navigationBars.buttons.firstMatch.exists { app.navigationBars.buttons.firstMatch.tap() }
            else { break }
            sleep(1)
        }
    }

    private func openTitle(_ app: XCUIApplication, _ title: String) {
        goBackToTabs(app)
        app.buttons["Library"].tap()
        let card = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", title)).firstMatch
        var seen = card.waitForExistence(timeout: 20)
        for _ in 0..<4 where !seen { app.swipeUp(); seen = card.exists }
        XCTAssertTrue(seen, "\(title) in the library")
        card.tap()
    }

    private func pullToRefresh(_ app: XCUIApplication) {
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
        start.press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)))
        sleep(3)
    }

    private func showControls(_ app: XCUIApplication) {
        if !app.buttons["Close"].isHittable { app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.35)).tap() }
        _ = app.buttons["Close"].waitForExistence(timeout: 3)
    }

    private func clock(_ app: XCUIApplication) -> Int {
        let element = app.staticTexts.matching(NSPredicate(format: "label CONTAINS ' / '")).firstMatch
        guard element.waitForExistence(timeout: 3) else { return -1 }
        let head = element.label.components(separatedBy: " / ").first ?? ""
        return head.split(separator: ":").reduce(0) { $0 * 60 + (Int($1) ?? 0) }
    }

    private func shot(_ name: String, redact: Bool = false) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = env["SHOTS_DIR"], !redact {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("iphone-" + name + ".png"))
        }
    }
}

/// Just enough of Jellyfin's API to read back what the app reported and to act as a second device.
struct JellyfinTestAPI {
    let base: String
    let token: String
    let userID: String

    static let authHeader = #"MediaBrowser Client="ChillE2E", Device="Test", DeviceId="chill-e2e", Version="1""#

    static func login(base: String, user: String, password: String) async throws -> JellyfinTestAPI {
        var request = URLRequest(url: URL(string: base + "/Users/AuthenticateByName")!)
        request.httpMethod = "POST"
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["Username": user, "Pw": password])
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = json["AccessToken"] as? String,
              let id = (json["User"] as? [String: Any])?["Id"] as? String else { throw URLError(.userAuthenticationRequired) }
        return JellyfinTestAPI(base: base, token: token, userID: id)
    }

    private func send(_ method: String, _ path: String) async throws -> Data {
        var request = URLRequest(url: URL(string: base + path)!)
        request.httpMethod = method
        request.setValue(Self.authHeader + #", Token=""# + token + "\"", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else { throw URLError(.badServerResponse) }
        return data
    }

    func positionSeconds(_ item: String) async throws -> Double {
        let data = try await send("GET", "/Items/\(item)?userId=\(userID)")
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let ticks = (json?["UserData"] as? [String: Any])?["PlaybackPositionTicks"] as? Double ?? 0
        return ticks / 10_000_000
    }

    func setPlayed(_ item: String, _ played: Bool) async throws {
        _ = try await send(played ? "POST" : "DELETE", "/UserPlayedItems/\(item)?userId=\(userID)")
    }

    func authorizeQuickConnect(_ code: String) async throws {
        _ = try await send("POST", "/QuickConnect/Authorize?code=\(code)&userId=\(userID)")
    }
}
