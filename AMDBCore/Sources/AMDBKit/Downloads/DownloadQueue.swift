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
        /// Times the connection was lost while the device was online (put.io refused or timed out) since it last
        /// really came back: retried a few times, then the download gives up.
        public var connectionTries = 0

        init(key: DownloadKey, fileID: Int64, status: Status) {
            self.key = key; self.fileID = fileID; self.status = status
        }

        public init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.decode(DownloadKey.self, forKey: .key)
            fileID = try c.decode(Int64.self, forKey: .fileID)
            status = try c.decode(Status.self, forKey: .status)
            connectionTries = try c.decodeIfPresent(Int.self, forKey: .connectionTries) ?? 0
        }
    }

    /// Seconds to wait before trying again after a lost connection while the device is online (put.io refused or
    /// timed out); after the last one the download gives up.
    public static let connectionRetryDelays: [Double] = [10, 30, 90]

    /// What a lost connection means for a download (`connectionLost(_:)`).
    public enum AfterConnectionLoss: Equatable, Sendable {
        /// Offline: it carries on when the connection is back (`connectionChanged(online: true)`).
        case waitForConnection
        /// Online all along: call `retry(_:)` after this many seconds.
        case retry(after: Double)
        /// Tried enough: it left the queue; say it couldn't download.
        case giveUp
    }

    public private(set) var items: [Item] = []
    public private(set) var online = true

    public init() {}

    public func status(of key: DownloadKey) -> Status? { items.first { $0.key == key }?.status }
    public func fileID(of key: DownloadKey) -> Int64? { items.first { $0.key == key }?.fileID }
    public func key(of fileID: Int64) -> DownloadKey? { items.first { $0.fileID == fileID }?.key }
    public func status(fileID: Int64) -> Status? { items.first { $0.fileID == fileID }?.status }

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
            // It really came back: earlier refusals don't count against it any more.
            if online { items[i].connectionTries = 0 }
        }
    }

    /// A running (or about to run) download lost its connection. Offline, it waits for the connection. Online, the
    /// device has a connection but put.io refused or timed out: it waits a little and is tried again (`retry`), a few
    /// times (`connectionRetryDelays`), then gives up and leaves the queue.
    public mutating func connectionLost(_ key: DownloadKey) -> AfterConnectionLoss {
        guard let i = items.firstIndex(where: { $0.key == key }),
              [.running, .waiting, .waitingForConnection].contains(items[i].status) else { return .waitForConnection }
        guard online else {
            items[i].status = .waitingForConnection
            return .waitForConnection
        }
        items[i].connectionTries += 1
        guard items[i].connectionTries <= Self.connectionRetryDelays.count else {
            items.remove(at: i)
            return .giveUp
        }
        items[i].status = .waitingForConnection
        return .retry(after: Self.connectionRetryDelays[items[i].connectionTries - 1])
    }

    /// The download made progress: refusals before it no longer count (a long download may be refused now and then).
    /// True when that changed anything (worth saving).
    @discardableResult
    public mutating func madeProgress(fileID: Int64) -> Bool {
        guard let i = items.firstIndex(where: { $0.fileID == fileID }), items[i].connectionTries > 0 else { return false }
        items[i].connectionTries = 0
        return true
    }

    /// After a `connectionLost` wait: back in line (in its place), if it's still waiting and the device is online.
    public mutating func retry(_ key: DownloadKey) {
        guard online else { return }
        set(key, .waiting, from: [.waitingForConnection])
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
    public mutating func remove(fileID: Int64) { items.removeAll { $0.fileID == fileID } }

    /// A saved queue against the downloads list: items whose download went, finished, failed or was removed leave;
    /// downloads on their way the queue doesn't have (saved before there was a queue) join it, oldest first
    /// (`records` is newest first); a paused download is paused here too.
    public mutating func reconcile(with records: [DownloadRecord]) {
        let byFile = Dictionary(records.map { ($0.fileID, $0) }, uniquingKeysWith: { first, _ in first })
        items.removeAll { item in byFile[item.fileID].map { !$0.state.isActive } ?? true }
        for i in items.indices {
            if case .paused = byFile[items[i].fileID]?.state { items[i].status = .paused }
        }
        for record in records.reversed() where record.state.isActive && !items.contains(where: { $0.fileID == record.fileID }) {
            let status: Status = if case .paused = record.state { .paused } else { .waiting }
            items.append(Item(key: record.key, fileID: record.fileID, status: status))
        }
    }

    /// At launch (after `restore`), downloads the system carried on with while the app was closed (`fileIDs`): they
    /// keep running, first in line first, while there's room and a connection. Returns the ones that must stop:
    /// paused, past the limit, offline, or not in the queue at all.
    public mutating func adoptRunning(_ fileIDs: Set<Int64>) -> Set<Int64> {
        var stop = fileIDs.subtracting(items.map(\.fileID))
        for i in items.indices where fileIDs.contains(items[i].fileID) {
            let running = items.filter { $0.status == .running }.count
            if online, items[i].status == .waiting, running < Self.limit {
                items[i].status = .running
            } else {
                stop.insert(items[i].fileID)
            }
        }
        return stop
    }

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
