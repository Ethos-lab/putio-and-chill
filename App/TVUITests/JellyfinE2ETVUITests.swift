import XCTest

/// End to end on Apple TV against a real local Jellyfin server (see ~/JellyfinTest). Opt in with
/// `CHILL_JELLYFIN_E2E=1`; the login comes from `JELLYFIN_USER` / `JELLYFIN_PASSWORD` (pass them as
/// `TEST_RUNNER_JELLYFIN_...` to xcodebuild). Start from a fresh install (`xcrun simctl uninstall <sim> app.amdb.player.tv`).
/// The server is added with Quick Connect (approved through the API), which is what a TV user would do.
@MainActor
final class JellyfinE2ETVUITests: XCTestCase {
    private let env = ProcessInfo.processInfo.environment
    private let remote = XCUIRemote.shared
    private var base: String { env["JELLYFIN_BASE"] ?? "http://localhost:8096" }
    private let bigBuckBunny = "4216013f95730304f9d9979a8c67a36f"

    override func setUp() async throws {
        continueAfterFailure = false
        try XCTSkipUnless(env["CHILL_JELLYFIN_E2E"] == "1", "set CHILL_JELLYFIN_E2E=1 to run against a local Jellyfin server")
    }

    func testJellyfinEndToEndOnTV() async throws {
        let api = try await JellyfinTestAPI.login(base: base, user: try XCTUnwrap(env["JELLYFIN_USER"]), password: try XCTUnwrap(env["JELLYFIN_PASSWORD"]))

        var app = XCUIApplication()
        app.launchArguments = ["-demoScreen", "settings"]
        app.launch()
        NSLog("E2E STEP add the server with Quick Connect")
        try await addServer(app, api: api)

        // A fresh launch lands on the Library, which now holds the server's titles.
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-demoScreen", "library"]
        app.launch()
        NSLog("E2E STEP library shows the titles")
        for title in ["Big Buck Bunny", "Sintel", "Elephants Dream", "Flash Gordon"] {
            XCTAssertTrue(label(app, title).waitForExistence(timeout: 40), "Library shows \(title)")
        }
        shot("tv-2-library")

        NSLog("E2E STEP play Big Buck Bunny")
        try await playBigBuckBunny(app, api: api)

        NSLog("E2E STEP Flash Gordon title page")
        app.terminate()
        app = XCUIApplication()
        app.launchArguments = ["-demoScreen", "library"]
        app.launch()
        openTitle(app, "Flash Gordon")
        XCTAssertTrue(app.staticTexts["Where to Watch"].waitForExistence(timeout: 30), "Where to Watch renders")
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS 'Planet of Death'")).firstMatch.waitForExistence(timeout: 20), "episode rows render")
        shot("tv-5-show-page")
    }

    // MARK: Steps

    private func addServer(_ app: XCUIApplication, api: JellyfinTestAPI) async throws {
        sleep(6)
        remote.press(.right); sleep(1)
        remote.press(.right); sleep(1)
        focus(app, "Media Servers", direction: .up)
        focus(app, "Media Servers")
        remote.press(.select); sleep(2)
        let add = app.descendants(matching: .any).matching(identifier: "add-jellyfin-server").firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        focus(app, "Add Jellyfin Server")
        remote.press(.select); sleep(2)
        let field = app.descendants(matching: .any).matching(identifier: "jellyfin-address").firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        remote.press(.select); sleep(2)
        app.typeText(base)
        sleep(1)
        shot("tv-1-address-typed")
        remote.press(.menu); sleep(1)
        let cont = app.descendants(matching: .any).matching(identifier: "jellyfin-continue").firstMatch
        focus(app, "Continue")
        remote.press(.select)
        let code = app.descendants(matching: .any).matching(identifier: "jellyfin-code").firstMatch
        XCTAssertTrue(code.waitForExistence(timeout: 20), "Quick Connect code shows")
        XCTAssertTrue(cont.exists)
        shot("tv-1-quick-connect-code")
        let digits = code.label.filter(\.isNumber)
        XCTAssertEqual(digits.count, 6, "a six digit code")
        try await api.authorizeQuickConnect(digits)
        XCTAssertTrue(add.waitForExistence(timeout: 30), "signed in, back on Sources")
        let row = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH 'source-'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the server row shows")
        shot("tv-1-sources-with-server")
    }

    private func playBigBuckBunny(_ app: XCUIApplication, api: JellyfinTestAPI) async throws {
        openTitle(app, "Big Buck Bunny")
        shot("tv-3-title-page")
        let play = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Play' OR label BEGINSWITH 'Resume'")).firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        focus(app, "Play", max: 3)
        remote.press(.select)
        sleep(3)
        if app.buttons["Start over"].exists { remote.press(.down); remote.press(.select) }
        sleep(70)
        shot("tv-3-playing")
        remote.press(.menu)
        sleep(4)
        let seconds = try await api.positionSeconds(bigBuckBunny)
        NSLog("E2E server position for Big Buck Bunny: %d s", Int(seconds))
        XCTAssertGreaterThanOrEqual(seconds, 50, "Jellyfin has the playback position")
    }

    // MARK: Helpers

    private func label(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
    }

    private func focused(_ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true AND label != ''")).firstMatch
    }

    private func focus(_ app: XCUIApplication, _ prefix: String, direction: XCUIRemote.Button = .down, max: Int = 8) {
        let focus = focused(app)
        for _ in 0..<max where !(focus.exists && focus.label.hasPrefix(prefix)) {
            remote.press(direction)
            sleep(1)
        }
    }

    /// Opens a title from the Library grid: focus starts on the sidebar; right leaves it, then down reaches the
    /// posters (past Update Now and the filter chips) and right walks along them.
    private func openTitle(_ app: XCUIApplication, _ title: String) {
        XCTAssertTrue(label(app, title).waitForExistence(timeout: 30), "\(title) is on screen")
        let focus = focused(app)
        let onTitle = { focus.exists && focus.label.contains(title) }
        remote.press(.right); sleep(1)
        for _ in 0..<4 where !onTitle() { remote.press(.down); sleep(1) }
        for _ in 0..<4 where !onTitle() { remote.press(.right); sleep(1) }
        XCTAssertTrue(onTitle(), "focus is on \(title)")
        shot("tv-focus-\(title.replacingOccurrences(of: " ", with: "-"))")
        remote.press(.select)
        sleep(3)
    }

    private func shot(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
        if let dir = env["SHOTS_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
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
