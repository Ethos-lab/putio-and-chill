import Foundation

/// Blocking file-system work for folders (resolving a bookmark, listing a folder on a server in Files) run on its own
/// queue and waited for with a time limit. A Files-app server that's off or asleep can hold a resolve or a listing
/// for minutes: here the caller stops waiting at the limit (`FolderAccessError.unreadable`) and moves on, while the
/// blocked work finishes in the background whenever the system lets it (its result is then thrown away, see
/// `abandoned`). Swift's cooperative threads are never blocked by it.
enum FolderIO {
    /// Concurrent: one folder stuck on a server doesn't hold up another folder's work.
    static let queue = DispatchQueue(label: "app.amdb.folder-io", qos: .utility, attributes: .concurrent)

    /// Runs `work` on `queue`. It must reach its first milestone within `reach` (the work calls `run.reached()` once,
    /// e.g. after the top listing; work that never calls it must finish within `reach`), and finish within `total`
    /// (nil: `reach` is the only limit). Past either, or when the calling task is cancelled, this throws
    /// (`FolderAccessError.unreadable`, or `CancellationError`) without waiting for the work; the work can see that
    /// with `run.isAbandoned` and stop early. A result the work produces after the caller gave up goes to `abandoned`
    /// (to give back access it took).
    ///
    /// `single` (one folder's work): while an earlier run for the same folder is past its limit and still blocked,
    /// this throws `FolderAccessError.unreadable` at once instead of starting another blocked run; while one is still
    /// finding the folder (before its first milestone), this waits for it (within its own `reach`) and then goes on or
    /// gives up the same way. So a folder on a server that stopped answering holds at most one blocked run however
    /// often it's refreshed or played.
    static func run<T: Sendable>(reach: Duration, total: Duration? = nil, single: FolderIOSingle? = nil,
                                 abandoned: @escaping @Sendable (T) -> Void = { _ in },
                                 _ work: @escaping @Sendable (FolderIORun) throws -> T) async throws -> T {
        let run = FolderIORun()
        var (reach, total) = (reach, total)
        if let single {
            let waited = try await single.claim(run, within: reach)
            reach -= waited
            total = total.map { $0 - waited }
        }
        let slot = FolderIOSlot<T>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, any Error>) in
                guard slot.install(continuation) else { single?.end(run); return }
                queue.async {
                    let result = Result { try work(run) }
                    run.finish()
                    single?.end(run)
                    if !slot.finish(result), case let .success(value) = result { abandoned(value) }
                }
                let timers = DispatchQueue.global(qos: .utility)
                timers.asyncAfter(deadline: .now() + reach.timeInterval) {
                    guard !run.hasReached else { return }
                    run.overrun()
                    if slot.finish(.failure(FolderAccessError.unreadable)) { run.abandon() }
                }
                if let total {
                    timers.asyncAfter(deadline: .now() + total.timeInterval) {
                        run.overrun()
                        if slot.finish(.failure(FolderAccessError.unreadable)) { run.abandon() }
                    }
                }
            }
        } onCancel: {
            if slot.finish(.failure(CancellationError())) { run.abandon() }
        }
    }
}

/// One folder's runs (`FolderIO.run(single:)`): `jobs` is shared by everything that reads that folder (a registry's
/// folders, or one source), `key` names the folder.
struct FolderIOSingle: Sendable {
    let jobs: FolderIOJobs
    let key: String

    /// Waits (polling, within `reach`) while an earlier run for this folder is still finding it, then registers `run`;
    /// throws `FolderAccessError.unreadable` when an earlier one is past its limit and still running, or `reach`
    /// passes first. Returns how long it waited.
    func claim(_ run: FolderIORun, within reach: Duration) async throws -> Duration {
        let clock = ContinuousClock()
        let start = clock.now
        while true {
            switch jobs.claim(key, run) {
            case .started: return clock.now - start
            case .stuck: throw FolderAccessError.unreadable
            case .finding:
                if clock.now - start >= reach { throw FolderAccessError.unreadable }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    func end(_ run: FolderIORun) { jobs.end(key, run) }
}

/// The folder runs still going, by folder (see `FolderIOSingle`).
final class FolderIOJobs: @unchecked Sendable {
    enum Claim { case started, stuck, finding }

    private let lock = NSLock()
    private var running: [String: [FolderIORun]] = [:]

    init() {}

    /// Registers `run` unless an earlier run for `key` is past its limit (`stuck`) or still finding the folder
    /// (`finding`).
    func claim(_ key: String, _ run: FolderIORun) -> Claim {
        lock.withLock {
            let others = running[key] ?? []
            if others.contains(where: \.isOverdue) { return .stuck }
            if others.contains(where: { !$0.hasReached }) { return .finding }
            running[key, default: []].append(run)
            return .started
        }
    }

    func end(_ key: String, _ run: FolderIORun) {
        lock.withLock {
            running[key]?.removeAll { $0 === run }
            if running[key]?.isEmpty == true { running[key] = nil }
        }
    }

    /// How many runs for `key` are still going (tests).
    func count(_ key: String) -> Int { lock.withLock { running[key]?.count ?? 0 } }
}

/// What the work sees of its run: the milestone it reports, and whether the caller stopped waiting.
final class FolderIORun: @unchecked Sendable {
    private let lock = NSLock()
    private var reachedFlag = false
    private var abandonedFlag = false

    /// The first milestone is passed (the folder answered): from now on only the total limit applies.
    func reached() { lock.withLock { reachedFlag = true } }

    /// The caller gave up (a limit passed, or it was cancelled): nobody uses what the work finds.
    var isAbandoned: Bool { lock.withLock { abandonedFlag } }
    func abandon() { lock.withLock { abandonedFlag = true } }

    private var overdueFlag = false
    private var finishedFlag = false
    /// A limit passed while the work was still running.
    func overrun() { lock.withLock { if !finishedFlag { overdueFlag = true } } }
    /// Past a limit and still running: the folder doesn't answer.
    var isOverdue: Bool { lock.withLock { overdueFlag && !finishedFlag } }
    func finish() { lock.withLock { finishedFlag = true } }
    /// Work with no milestone counts as having reached it once it's done.
    var hasReached: Bool { lock.withLock { reachedFlag || finishedFlag } }
}

/// Delivers exactly one outcome to the waiting caller: the work's result, a timeout or a cancellation, whichever
/// comes first (one may come before the continuation is installed).
private final class FolderIOSlot<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, any Error>?
    private var early: Result<T, any Error>?
    private var settled = false

    /// False when an outcome came first (the caller has been answered with it already).
    func install(_ continuation: CheckedContinuation<T, any Error>) -> Bool {
        lock.lock()
        if let early {
            self.early = nil
            lock.unlock()
            continuation.resume(with: early)
            return false
        }
        self.continuation = continuation
        lock.unlock()
        return true
    }

    /// Whether this outcome is the one the caller gets (false: another came first).
    @discardableResult
    func finish(_ result: Result<T, any Error>) -> Bool {
        lock.lock()
        guard !settled else { lock.unlock(); return false }
        settled = true
        guard let continuation else {
            early = result
            lock.unlock()
            return true
        }
        self.continuation = nil
        lock.unlock()
        continuation.resume(with: result)
        return true
    }
}

extension Duration {
    /// In seconds, for Dispatch.
    var timeInterval: TimeInterval {
        let parts = components
        return TimeInterval(parts.seconds) + TimeInterval(parts.attoseconds) / 1e18
    }
}
