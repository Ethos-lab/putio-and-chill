import XCTest

/// The Subtitles sheet is a lazy list and short in landscape: small drags keep a row from jumping past the visible part.
extension XCTestCase {
    /// One small drag in the sheet's list: `up` moves the content up (reveals what's below).
    func dragSheet(_ app: XCUIApplication, up: Bool) {
        let list = app.collectionViews.firstMatch
        let from = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.8 : 0.6))
        let to = list.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.6 : 0.8))
        from.press(forDuration: 0.05, thenDragTo: to)
    }

    /// Scrolls the sheet until `element` is hittable: down first, then back up if it was above.
    func scroll(_ app: XCUIApplication, to element: XCUIElement) {
        _ = element.waitForExistence(timeout: 8)
        for step in 0..<40 where !(element.exists && element.isHittable) {
            dragSheet(app, up: step < 15)
        }
    }
}

extension XCUIElement {
    /// Polls until the element exists and is hittable (a push animation still running makes the first tap miss).
    func waitForHittable(timeout: TimeInterval = 10) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if exists, isHittable { return true }
            usleep(200_000)
        }
        return false
    }
}
