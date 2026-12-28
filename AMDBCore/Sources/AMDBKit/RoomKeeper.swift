import AMDBCore
import Foundation
import Observation

/// What happens once there's room.
public enum RoomAction: Sendable, Hashable {
    /// Send this release to put.io (Get & Watch, Versions).
    case send(Release, TransferTarget)
    /// Retry the put.io transfers that failed for lack of space.
    case retry(transferIDs: [Int64])
}

/// What went to make room without asking, for the note that says so.
public struct MadeRoom: Sendable, Equatable {
    public let titles: [String]
    public let freed: Int64

    /// "Deleted Arrival and Heat to make room (6.5 GB)".
    public var message: String {
        let list: String = switch titles.count {
        case 0...1: titles.first ?? "a download"
        case 2: "\(titles[0]) and \(titles[1])"
        default: "\(titles[0]) and \(titles.count - 1) more"
        }
        return "Deleted \(list) to make room (\(RoomFormat.bytes(freed)))"
    }
}

/// A download that doesn't fit, with what could be deleted to make room for it.
public struct RoomOffer: Identifiable, Sendable, Hashable {
    public let id = UUID()
    /// What's being got: "Dune: Part Two", "Severance · Season 2".
    public let title: String
    public let size: Int64
    /// put.io's free space when it was checked.
    public let avail: Int64
    /// nil when making room is turned off in Settings.
    public let plan: RoomPlan?
    public let action: RoomAction
    public let target: TransferTarget?
    /// Making room without asking went wrong: what happened, shown instead of the question.
    public var failure: String?

    public init(title: String, size: Int64, avail: Int64, plan: RoomPlan?, action: RoomAction, target: TransferTarget?) {
        self.title = title; self.size = size; self.avail = avail; self.plan = plan; self.action = action; self.target = target
    }

    /// The free space it needs (its size plus `SpaceCheck.marginPercent`).
    public var required: Int64 { SpaceCheck.required(size: size) }
    /// Bytes to free.
    public var needed: Int64 { max(required - avail, 0) }
    public var canMakeRoom: Bool { plan?.isEnough == true }

    /// "3 downloads" rather than one title.
    private var isSeveral: Bool {
        if case let .retry(ids) = action { return ids.count > 1 }
        return false
    }

    public var headline: String { "Not enough space on put.io" }
    public var message: String { "\(title) \(isSeveral ? "need" : "needs") \(RoomFormat.bytes(size)), you have \(RoomFormat.bytes(avail)) free." }

    /// Why nothing is offered for deleting, when nothing is.
    public var explanation: String? {
        guard let plan else { return "Free up space in put.io, or let Arcana make room (Settings → Smart Get)." }
        guard !plan.isEnough else { return nil }
        if plan.candidates.isEmpty {
            return "Nothing in Movies or TV Series can go: what's left is being watched, on My List, or what you're getting."
        }
        return "Deleting everything that can go in Movies and TV Series would free only \(RoomFormat.bytes(plan.available)). "
            + "Nothing was deleted."
    }

    static func title(for target: TransferTarget) -> String {
        switch (target.season, target.episode) {
        case let (season?, episode?): "\(target.title) · S\(season) E\(episode)"
        case let (season?, nil) where target.kind == .tv: "\(target.title) · Season \(season)"
        default: target.title
        }
    }
}

/// Thrown by `TransferMonitor.send` when the release doesn't fit; its `offer` is what the confirmation shows.
public struct NotEnoughSpace: Error, LocalizedError, CustomStringConvertible, Sendable {
    public let offer: RoomOffer
    public var errorDescription: String? { "\(offer.headline). \(offer.message)" }
    public var description: String { errorDescription ?? "" }
}

public enum RoomFormat {
    public static func bytes(_ count: Int64) -> String { ByteCountFormatter.string(fromByteCount: max(count, 0), countStyle: .file) }
}

/// Makes room on put.io for a download that doesn't fit: checks before sending, plans what could go, and runs the
/// plan (`RoomSession`) once the user confirmed the exact list. Only with `mode` on automatic, which the user turns on,
/// does the suggestion go without asking; `onMadeRoom` then says what went.
@Observable @MainActor
public final class RoomKeeper {
    /// The confirmation on screen (set by `presentRefusal` or a retry), cleared when it closes.
    public var offer: RoomOffer?
    /// What happens when a download doesn't fit (Settings).
    @ObservationIgnored public var mode = MakeRoomMode.ask
    /// Told what went when room was made without asking (from `TransferMonitor`).
    @ObservationIgnored var onMadeRoom: @MainActor (MadeRoom) -> Void = { _ in }
    /// `RoomSession.settleDelay` for its sessions.
    @ObservationIgnored var settleDelay: Duration = .seconds(2)
    /// Room being made without asking, one download at a time (two would plan to delete the same thing).
    @ObservationIgnored private var making: Task<Void, any Error>?

    /// The plays shared with the user's other devices (when each file was last watched there).
    @ObservationIgnored public var watchLog: (@MainActor () -> [WatchLogEntry])?
    @ObservationIgnored private var putio: (any PutioService)?
    @ObservationIgnored private weak var library: LibraryIndex?
    @ObservationIgnored private let store: LocalStore
    @ObservationIgnored private let now: @Sendable () -> Date
    /// The last refusal, so screens that got a plain failure back (Smart Get) can show it.
    @ObservationIgnored private var lastRefusal: (offer: RoomOffer, at: Date)?
    /// Folders downloads are saving into (from `TransferMonitor`).
    @ObservationIgnored var busyFolders: @MainActor () -> Set<Int64> = { [] }
    /// Sends or retries once there's room (from `TransferMonitor`).
    @ObservationIgnored var perform: @MainActor (RoomAction) async throws -> Void = { _ in }

    init(store: LocalStore, now: @escaping @Sendable () -> Date) {
        self.store = store
        self.now = now
    }

    func configure(putio: (any PutioService)?, library: LibraryIndex?) {
        self.putio = putio
        self.library = library
        if putio == nil { offer = nil; lastRefusal = nil }
    }

    /// Before a release is sent: throws `NotEnoughSpace` when put.io's free space (read fresh) is short of its size
    /// plus the margin. An unknown size, or put.io not answering, lets it through.
    func check(_ release: Release, target: TransferTarget) async throws {
        guard let putio, let size = release.sizeBytes, size > 0,
              let avail = try? await putio.accountInfo().disk?.avail,
              let shortfall = SpaceCheck.shortfall(size: size, avail: avail) else { return }
        let plan = mode == .off ? nil : await plan(needed: shortfall, target: target)
        let offer = RoomOffer(title: RoomOffer.title(for: target), size: size, avail: avail, plan: plan,
                              action: .send(release, target), target: target)
        lastRefusal = (offer, now())
        throw NotEnoughSpace(offer: offer)
    }

    /// `check`, making the room itself when that's allowed and possible.
    func ensureRoom(for release: Release, target: TransferTarget) async throws {
        do {
            try await check(release, target: target)
        } catch let refusal as NotEnoughSpace where mode == .automatic && refusal.offer.canMakeRoom {
            try await oneAtATime { [weak self] in
                guard let self else { return }
                // Asked again: the download before this one may have made (or used) room meanwhile.
                do {
                    try await self.check(release, target: target)
                } catch let refusal as NotEnoughSpace where refusal.offer.canMakeRoom {
                    self.lastRefusal = nil
                    if let failed = await self.makeRoom(for: refusal.offer) {
                        self.lastRefusal = (failed, self.now())
                        throw NotEnoughSpace(offer: failed)
                    }
                }
            }
        }
    }

    private func oneAtATime(_ work: @escaping @MainActor () async throws -> Void) async throws {
        let before = making
        let mine = Task { @MainActor in
            _ = await before?.result
            try await work()
        }
        making = mine
        try await mine.value
    }

    /// Deletes the offer's suggestion without asking, and tells the app what went. Returns the offer with what went
    /// wrong when there's still no room.
    private func makeRoom(for offer: RoomOffer) async -> RoomOffer? {
        let session = RoomSession(offer: offer, putio: putio, library: library, store: store, perform: { _ in })
        session.settleDelay = settleDelay
        await session.confirm()
        if !session.deleted.isEmpty {
            onMadeRoom(MadeRoom(titles: session.deleted.map(\.title), freed: session.deleted.reduce(0) { $0 + $1.size }))
            Task { [library] in await library?.refresh(afterChanges: true) }
        }
        guard case let .failed(message) = session.phase else { return nil }
        var failed = offer
        failed.failure = message
        return failed
    }

    /// Shows the confirmation for `target` when the last send for it was refused in the past two minutes (Smart Get
    /// reports only a failure). Returns whether it did.
    @discardableResult
    public func presentRefusal(for target: TransferTarget) -> Bool {
        guard let last = lastRefusal, last.offer.target == target, now().timeIntervalSince(last.at) < 120 else { return false }
        lastRefusal = nil
        offer = last.offer
        return true
    }

    enum RetryPrep: Sendable, Equatable {
        case offer(RoomOffer)
        /// They fit: retried straight away.
        case retried
        case failed(String)
    }

    /// For transfers that failed for lack of space: one offer to make room for all of them and retry, or a retry
    /// straight away when they fit now (or the room could be made without asking). A size put.io never said isn't
    /// counted: put.io decides.
    func prepareRetry(_ items: [TrackedTransfer]) async -> RetryPrep {
        guard let putio, let first = items.first else { return .failed("Sign in to put.io first.") }
        let action = RoomAction.retry(transferIDs: items.map(\.id))
        let size = items.compactMap { $0.transfer?.size }.filter { $0 > 0 }.reduce(0, +)
        guard let disk = try? await putio.accountInfo().disk else { return .failed("Couldn't reach put.io. Try again.") }
        let avail = disk.avail
        guard let shortfall = SpaceCheck.shortfall(size: size, avail: avail) else {
            return await retryNow(action)
        }
        let targets = items.map { TransferTarget($0.pending) }
        let plan = mode == .off ? nil : await plan(needed: shortfall, target: targets.first, others: Array(targets.dropFirst()))
        let offer = RoomOffer(title: items.count == 1 ? RoomOffer.title(for: TransferTarget(first.pending)) : "\(items.count) downloads",
                              size: size, avail: avail, plan: plan, action: action, target: targets.first)
        guard mode == .automatic, offer.canMakeRoom else { return .offer(offer) }
        var failed: RoomOffer?
        try? await oneAtATime { [weak self] in failed = await self?.makeRoom(for: offer) }
        if let failed { return .offer(failed) }
        return await retryNow(action)
    }

    private func retryNow(_ action: RoomAction) async -> RetryPrep {
        do {
            try await perform(action)
            return .retried
        } catch {
            return .failed("Couldn't retry it on put.io. Try again.")
        }
    }

    /// What could go to free `needed` bytes, from the library as last read (read first if it never was).
    func plan(needed: Int64, target: TransferTarget?, others: [TransferTarget] = []) async -> RoomPlan {
        guard let library else { return RoomPlan(needed: needed, candidates: []) }
        if library.folderTree.isEmpty { await library.refresh() }
        let state = await store.snapshot
        let entries = library.entries
        var positions: [Int64: Int] = [:]
        for entry in entries { positions[entry.id] = library.resumeSeconds(for: entry) }
        var rules = RoomPlanner.Rules(watched: Set(entries.filter { library.isWatched($0) }.map(\.id)),
                                      positions: positions, myList: Set(state.myList.map(\.id)), target: target,
                                      busyFolders: busyFolders(),
                                      lastSeen: library.lastSeen(fileIDs: entries.map(\.id), log: watchLog?() ?? []))
        rules.otherTargets = others
        return RoomPlanner.plan(needed: needed, entries: entries, folders: Array(library.folderTree.folders.values), rules: rules)
    }

    /// The confirmation's working state for `offer`.
    public func session(for offer: RoomOffer) -> RoomSession {
        let session = RoomSession(offer: offer, putio: putio, library: library, store: store, perform: perform)
        session.settleDelay = settleDelay
        return session
    }
}
