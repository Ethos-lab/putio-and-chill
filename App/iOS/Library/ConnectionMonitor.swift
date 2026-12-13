import Foundation
import Network

/// Whether the device has a connection (`NWPathMonitor`), for the download queue: running downloads wait for the
/// connection when it goes, and carry on by themselves when it's back.
@MainActor
final class ConnectionMonitor {
    /// Assumed online until the first answer (it comes at once).
    private(set) var isOnline = true
    var onChange: ((Bool) -> Void)?
    private var monitor: NWPathMonitor?

    func start() {
        guard monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in self?.update(online) }
        }
        monitor.start(queue: DispatchQueue(label: "app.amdb.connection"))
        self.monitor = monitor
    }

    private func update(_ online: Bool) {
        guard online != isOnline else { return }
        isOnline = online
        onChange?(online)
    }
}
