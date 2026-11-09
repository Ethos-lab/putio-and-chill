import UIKit

/// Work that must finish even when the app is leaving the screen (saving where playback stopped to put.io): the
/// system is asked for time to finish it, so a TV or Home button press doesn't suspend the app halfway through.
@MainActor
enum BackgroundSave {
    /// The returned task can be waited for (a profile switch waits for the player's last save).
    @discardableResult
    static func run(_ name: String, _ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let assertion = Assertion()
        assertion.id = UIApplication.shared.beginBackgroundTask(withName: name) { assertion.end() }
        return Task {
            await work()
            assertion.end()
        }
    }

    @MainActor private final class Assertion {
        var id = UIBackgroundTaskIdentifier.invalid

        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }
}
