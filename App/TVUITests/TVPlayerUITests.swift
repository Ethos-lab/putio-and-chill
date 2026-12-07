import XCTest

@MainActor
final class TVPlayerUITests: XCTestCase {
    /// Player transport bar: one Subtitles button, ours (Apple's own is hidden; its Audio button stays), with
    /// captions in the video, put.io's subtitles and OpenSubtitles; then the sleep timer.
    /// (This drives the remote and records screens; the bar's items are read only to find the sleep timer.)
    func testPlayerMenus() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-demoScreen", "player"]
        app.launch()
        sleep(8)
        let remote = XCUIRemote.shared
        remote.press(.playPause)
        sleep(2)
        attach("1-transport")
        remote.press(.up)
        sleep(1)
        attach("2-focus-up")
        remote.press(.select)
        sleep(3)
        attach("3-menu")
        remote.press(.menu)
        sleep(1)
        // To the sleep timer: Go to Time (and, with a subtitle on, Timing) sits between it and Subtitles, so the bar's
        // items are found by label and focus moves right until it's there.
        let sleepTimer = app.cells["Sleep Timer"]
        for _ in 0..<6 where !sleepTimer.hasFocus {
            remote.press(.right)
            usleep(500_000)
        }
        remote.press(.select)
        sleep(2)
        attach("4-next-menu")
    }

    private func attach(_ name: String) {
        let screenshot = XCUIScreen.main.screenshot()
        let shot = XCTAttachment(screenshot: screenshot); shot.name = name; shot.lifetime = .keepAlways; add(shot)
        if let dir = ProcessInfo.processInfo.environment["SHOTS_DIR"] {
            try? screenshot.pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".png"))
        }
    }
}
