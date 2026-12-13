import UIKit

/// The system woke (or launched) the app for a background download session's events
/// (`application(_:handleEventsForBackgroundURLSession:completionHandler:)`): the downloader makes sure the session
/// exists so they're delivered, and the handler is called once they're all in (`urlSessionDidFinishEvents`), after the
/// downloads that finished are recorded.
@MainActor
enum BackgroundSessionEvents {
    private static var handlers: [String: () -> Void] = [:]
    /// Set at launch (`AMDBApp`).
    static weak var downloader: OfflineDownloader?

    static func received(_ identifier: String, completion: @escaping () -> Void) {
        handlers[identifier] = completion
        downloader?.wake(sessionIdentifier: identifier)
    }

    static func finish(_ identifier: String?) {
        guard let identifier, let handler = handlers.removeValue(forKey: identifier) else { return }
        handler()
    }
}

/// Only for the background download sessions' wake-up; everything else is SwiftUI's.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        BackgroundSessionEvents.received(identifier, completion: completionHandler)
    }
}
