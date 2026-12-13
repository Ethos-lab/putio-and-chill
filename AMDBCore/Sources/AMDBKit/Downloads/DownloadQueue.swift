import Foundation

/// The order downloads run in: at most `limit` at once, the rest wait first come first served. Pure state; the
/// downloader asks `toStart()`, starts those, and reports back with `started` / `finished`.
public struct DownloadQueue: Codable, Equatable, Sendable {
    public static let limit = 3

    public enum Status: String, Codable, Sendable { case waiting, running, paused, waitingForConnection, done }

    public struct Item: Codable, Equatable, Sendable {
        public let key: DownloadKey
        public var fileID: Int64
        public var status: Status
    }

    public private(set) var items: [Item] = []
    public private(set) var online = true

    public init() {}

    public func status(of key: DownloadKey) -> Status? { items.first { $0.key == key }?.status }
    public func fileID(of key: DownloadKey) -> Int64? { items.first { $0.key == key }?.fileID }

    /// False when the title is already queued, running, paused or done: nothing new starts.
    @discardableResult
    public mutating func enqueue(_ key: DownloadKey, fileID: Int64) -> Bool {
        guard status(of: key) == nil else { return false }
        items.append(Item(key: key, fileID: fileID, status: .waiting))
        return true
    }

    /// The downloader began this one.
    public mutating func started(_ key: DownloadKey) { set(key, .running, from: [.waiting]) }

    /// Keeps its place in line.
    public mutating func pause(_ key: DownloadKey) { set(key, .paused, from: [.waiting, .running, .waitingForConnection]) }
    public mutating func resume(_ key: DownloadKey) { set(key, .waiting, from: [.paused]) }

    public mutating func pauseAll() {
        for i in items.indices where [.waiting, .running, .waitingForConnection].contains(items[i].status) {
            items[i].status = .paused
        }
    }

    public mutating func resumeAll() {
        for i in items.indices where items[i].status == .paused { items[i].status = .waiting }
    }

    /// After decoding a saved queue: nothing is running any more, so running and waiting-for-connection items go back
    /// in line (or wait for the connection when offline). Paused and done items stay as they are.
    public mutating func restore(online: Bool) {
        self.online = online
        for i in items.indices where items[i].status == .running || items[i].status == .waitingForConnection {
            items[i].status = online ? .waiting : .waitingForConnection
        }
    }

    /// The caller must report connectivity (`NWPathMonitor`): `finished(_, .waitingForConnection)` while the queue
    /// thinks it is online leaves the item waiting until `connectionChanged(online: true)` is called again.
    /// Running downloads wait for the connection and go back in line (in their old places) when it returns.
    public mutating func connectionChanged(online: Bool) {
        self.online = online
        for i in items.indices {
            if !online, items[i].status == .running { items[i].status = .waitingForConnection }
            if online, items[i].status == .waitingForConnection { items[i].status = .waiting }
        }
    }

    /// A download ended. Done stays (the title is on the device); anything else leaves the queue so it can be tried again.
    public mutating func finished(_ key: DownloadKey, phase: DownloadPhase) {
        switch phase {
        case .done: set(key, .done, from: [.waiting, .running, .paused, .waitingForConnection])
        case .waitingForConnection: set(key, .waitingForConnection, from: [.running, .waiting])
        case .paused: set(key, .paused, from: [.running, .waiting])
        // A late failure or cancel for a paused (or finished) item must not drop it: pause keeps its place.
        case .failed, .removed:
            if let status = status(of: key), [.waiting, .running, .waitingForConnection].contains(status) { remove(key) }
        default: break
        }
    }

    /// Cancelled or deleted.
    public mutating func remove(_ key: DownloadKey) { items.removeAll { $0.key == key } }

    /// First come first served, never more running than `limit`; nothing while offline.
    public func toStart() -> [DownloadKey] {
        guard online else { return [] }
        let running = items.filter { $0.status == .running }.count
        let room = max(0, Self.limit - running)
        return items.filter { $0.status == .waiting }.prefix(room).map(\.key)
    }

    private mutating func set(_ key: DownloadKey, _ status: Status, from allowed: Set<Status>) {
        guard let i = items.firstIndex(where: { $0.key == key }), allowed.contains(items[i].status) else { return }
        items[i].status = status
    }
}
