import AMDBCore
import Foundation
import Observation
import OSLog

public struct TransferTarget: Sendable, Hashable {
    public let tmdbID: Int
    public let kind: MediaKind
    public let title: String
    public let posterPath: String?
    public let backdropPath: String?
    public let season: Int?
    public let episode: Int?

    public init(tmdbID: Int, kind: MediaKind, title: String, posterPath: String?, backdropPath: String?,
                season: Int?, episode: Int?) {
        self.tmdbID = tmdbID; self.kind = kind; self.title = title; self.posterPath = posterPath
        self.backdropPath = backdropPath; self.season = season; self.episode = episode
    }

    /// The same movie, season or episode (by name when the title isn't known).
    func isSame(as other: TransferTarget) -> Bool {
        kind == other.kind && season == other.season && episode == other.episode
            && (tmdbID > 0 ? tmdbID == other.tmdbID : other.tmdbID <= 0 && title == other.title)
    }

    /// What a followed download is getting.
    public init(_ pending: PendingTransfer) {
        self.init(tmdbID: pending.tmdbID, kind: pending.kind, title: pending.title, posterPath: pending.posterPath,
                  backdropPath: pending.backdropPath, season: pending.season, episode: pending.episode)
    }
}

public struct TrackedTransfer: Identifiable, Sendable, Equatable {
    public let pending: PendingTransfer
    public var transfer: PutioTransfer?
    public var phase: TransferPhase
    public var isStalled = false
    public var playableFile: PutioFile?
    public var notified = false
    /// Getting this very release again would end the same way (a fake, or a season without the episode): only another
    /// version helps.
    public var needsAnotherVersion = false

    public var isFailed: Bool { if case .failed = phase { true } else { false } }
    /// Failed, and trying it again may work.
    public var canRetry: Bool { isFailed && !needsAnotherVersion }

    public var id: Int64 { pending.transferID }
    public var percent: Int { transfer?.percentDone ?? 0 }
    /// Bytes a second, as put.io last said.
    public var speed: Int64? { transfer?.downSpeed }
    /// "42% · 5.1 MB/s" (no speed when put.io doesn't say or it's 0), or "Stalled: no peers".
    public var statusText: String {
        if isStalled { return "Stalled: no peers" }
        guard let speed, speed > 0 else { return "\(percent)%" }
        return "\(percent)% · \(ByteCountFormatter.string(fromByteCount: speed, countStyle: .decimal))/s"
    }
}

public extension Error {
    /// A sentence for people, never Swift's description of the error ("http(service: …)").
    var userMessage: String {
        switch self {
        case let error as AlreadyAdded: error.userMessage
        case let error as AppError: error.getMessage
        case let error as NotEnoughSpace: error.errorDescription ?? "Not enough space on put.io."
        default: localizedDescription
        }
    }
}

/// Thrown by `TransferMonitor.send` instead of sending a release put.io already has.
public enum AlreadyAdded: Error, LocalizedError, Sendable, Equatable {
    /// Downloading now (followed here from now on, if it wasn't).
    case downloading(transferID: Int64, percent: Int)
    /// Finished: it's in put.io.
    case inPutio

    public var userMessage: String {
        switch self {
        case let .downloading(_, percent): "Already downloading: \(percent)%."
        case .inPutio: "Already in your put.io."
        }
    }

    public var errorDescription: String? { userMessage }
}

public enum TransferEvent: Sendable, Equatable {
    case ready(TrackedTransfer)
    case failed(TrackedTransfer)
    /// A new version replaced `count` old copies (they're in put.io's Trash).
    case replaced(count: Int)
    /// A download didn't fit and room was made without asking (Settings → Smart Get).
    case madeRoom(MadeRoom)
}

@Observable @MainActor
public final class TransferMonitor {
    public private(set) var tracked: [TrackedTransfer] = []
    @ObservationIgnored public var onEvent: (@MainActor (TransferEvent) -> Void)?

    private let store: LocalStore
    private let pollInterval: Duration
    private let now: @Sendable () -> Date
    private var putio: (any PutioService)?
    /// Where transfers are saved (from Settings).
    @ObservationIgnored public var layout = FolderLayout.standard
    @ObservationIgnored private weak var library: LibraryIndex?
    private var detectors: [Int64: StallDetector] = [:]
    private var loop: Task<Void, Never>?
    /// Which polling loop is the current one: a loop that `stop()` ended must not clear the one started after it.
    private var loopGeneration = 0
    /// Polls in a row that put.io didn't answer, per transfer (a transient error is tried again; `maxFailures` isn't).
    private var failures: [Int64: Int] = [:]
    /// Consecutive failed polls after which a transfer is reported as failed instead of being asked about forever.
    static let maxFailures = 30
    /// One version per title (Settings → Smart Get): a Get cancels the downloads of the same thing still running, and
    /// once the new one is ready the old copies go to put.io's Trash (`VersionReplacer`).
    @ObservationIgnored public var keepOneVersion = true
    /// Makes room on put.io when a download doesn't fit (`RoomKeeper`).
    @ObservationIgnored public let room: RoomKeeper

    public init(store: LocalStore, pollInterval: Duration = .seconds(2), now: @escaping @Sendable () -> Date = { Date() }) {
        self.store = store
        self.pollInterval = pollInterval
        self.now = now
        room = RoomKeeper(store: store, now: now)
        room.busyFolders = { [weak self] in self?.busyFolders ?? [] }
        room.perform = { [weak self] action in
            guard let self else { return }
            switch action {
            case let .send(release, target): try await self.send(release, target: target, checkingSpace: false)
            case let .retry(ids):
                // Some of several failing is reported by what stays on the list; all of them is an error.
                let failures = await self.retryEach(ids)
                if failures.count == ids.count, let error = failures.first { throw error }
            }
        }
        room.onMadeRoom = { [weak self] in self?.onEvent?(.madeRoom($0)) }
    }

    public func configure(putio: (any PutioService)?, library: LibraryIndex?) {
        self.library = library
        room.configure(putio: putio, library: library)
        if putio == nil {
            let signedOut = self.putio != nil
            stop()
            tracked = []
            detectors = [:]
            failures = [:]
            // Signing out forgets the saved transfers too, so another account's launch never restores them.
            if signedOut { Task { [store] in await store.update { $0.pending = [] } } }
        }
        self.putio = putio
    }

    /// Picks up transfers that were in flight when the app last quit.
    public func restore() async {
        for pending in await store.snapshot.pending where !tracked.contains(where: { $0.id == pending.transferID }) {
            tracked.append(TrackedTransfer(pending: pending, transfer: nil, phase: .queued))
        }
        await pollOnce()
        startIfNeeded()
    }

    /// Sends a release to put.io. First checks it fits (`checkingSpace`): when it doesn't, throws `NotEnoughSpace`
    /// with what could be deleted to make room, and nothing is sent (or makes the room itself, when Settings says so).
    @discardableResult
    public func send(_ release: Release, target: TransferTarget, checkingSpace: Bool = true) async throws -> TrackedTransfer {
        guard let putio else { throw AppError.unauthorized(service: "putio") }
        // Before the space: nothing is deleted for something put.io already has.
        try await checkNotAdded(release, target: target, putio: putio, list: nil)
        if checkingSpace { try await room.ensureRoom(for: release, target: target) }
        if keepOneVersion { await cancelSuperseded(by: target, putio: putio) }
        let transfer = try await inFolder(for: target, putio: putio) { folder in
            try await self.add(release, to: folder, target: target, putio: putio)
        }
        // A failed download of the same thing is done with: Retry All must not get it as well.
        tracked.removeAll { $0.isFailed && TransferTarget($0.pending).isSame(as: target) }
        let pending = PendingTransfer(transferID: transfer.id, tmdbID: target.tmdbID, kind: target.kind, title: target.title,
                                      posterPath: target.posterPath, backdropPath: target.backdropPath,
                                      season: target.season, episode: target.episode, createdAt: now(), link: release.link)
        await store.update { $0.pending.append(pending) }
        tracked.append(TrackedTransfer(pending: pending, transfer: transfer, phase: TransferPhase(transfer)))
        await settle(transfer.id)
        startIfNeeded()
        return tracked.first { $0.id == transfer.id } ?? TrackedTransfer(pending: pending, transfer: transfer, phase: TransferPhase(transfer))
    }

    /// Runs `add` with the folder `target` is saved to.
    private func inFolder(for target: TransferTarget, putio: any PutioService,
                          _ add: (Int64) async throws -> PutioTransfer) async throws -> PutioTransfer {
        do {
            return try await add(try await layout.destinationID(kind: target.kind, title: target.title, season: target.season,
                                                                putio: putio, store: store))
        } catch let AppError.http(_, status) where status == 404 || status == 410 {
            // A cached folder may have been deleted in put.io; resolve again once.
            await FolderResolver.forgetAll(store: store)
            return try await add(try await layout.destinationID(kind: target.kind, title: target.title, season: target.season,
                                                                putio: putio, store: store))
        }
    }

    /// Cancels the downloads still running that a Get for `target` replaces, with anything they saved so far.
    private func cancelSuperseded(by target: TransferTarget, putio: any PutioService) async {
        for item in VersionReplacer.superseded(by: target, running: tracked) {
            try? await putio.cancelTransfers(ids: [item.id])
            if let partial = item.transfer?.fileId { try? await putio.deleteFiles(ids: [partial]) }
            await forget(item.id)
        }
    }

    /// Deletes the other copies of what `newIDs` are (to put.io's Trash), carrying their watch state over first. A copy
    /// playing now is kept. Returns how many went.
    private func replaceOldCopies(newIDs: [Int64]) async -> Int {
        guard let library, let putio else { return 0 }
        let ids = Set(newIDs)
        let newEntries = library.entries.filter { ids.contains($0.id) }
        guard !newEntries.isEmpty else { return 0 }
        let now = now()
        let removals = VersionReplacer.removals(newEntries: newEntries, library: library.entries,
                                                folders: Array(library.folderTree.folders.values))
            .filter { removal in !removal.oldFileIDs.contains { library.isPlayingNow(fileID: $0, now: now) } }
        var count = 0
        for removal in removals {
            for carry in removal.carries { library.carryWatchState(from: carry.from, to: carry.to, now: now) }
            do {
                try await putio.deleteFiles(ids: [removal.deleteID])
                await library.forget(Set(removal.oldFileIDs))
                count += 1
            } catch {
                Self.log.error("Couldn't delete the old version \(removal.deleteID): \(error.localizedDescription, privacy: .public)")
            }
        }
        if count > 0 { await library.sendPending() }
        return count
    }

    /// Adds the transfer. A 400 is put.io refusing it: already there (`AlreadyAdded`), or not taken at all.
    private func add(_ release: Release, to folder: Int64, target: TransferTarget, putio: any PutioService) async throws -> PutioTransfer {
        do {
            return try await putio.addTransfer(url: release.link, saveParentID: folder)
        } catch AppError.http(_, status: 400) {
            try await checkNotAdded(release, target: target, putio: putio, list: try? await putio.transfers())
            throw AppError.refused(service: "putio")
        }
    }

    /// Throws `AlreadyAdded` when put.io has this release's torrent: running (followed here from now on) or finished.
    /// `list` is put.io's transfers when already read; nil reads them (a failed read checks only what's followed here).
    private func checkNotAdded(_ release: Release, target: TransferTarget, putio: any PutioService, list: [PutioTransfer]?) async throws {
        guard let hash = release.infoHash else { return }
        func same(_ transfer: PutioTransfer?) -> Bool { transfer?.hash.flatMap(Magnet.normalize) == hash }
        if let mine = tracked.last(where: { !$0.notified && same($0.transfer) }) {
            throw AlreadyAdded.downloading(transferID: mine.id, percent: mine.percent)
        }
        let transfers: [PutioTransfer]
        if let list { transfers = list } else { transfers = (try? await putio.transfers()) ?? [] }
        guard let found = transfers.last(where: same) else { return }
        switch TransferPhase(found) {
        case .completed: throw AlreadyAdded.inPutio
        case .failed: return
        default:
            if !tracked.contains(where: { $0.id == found.id }) {
                let pending = PendingTransfer(transferID: found.id, tmdbID: target.tmdbID, kind: target.kind, title: target.title,
                                              posterPath: target.posterPath, backdropPath: target.backdropPath,
                                              season: target.season, episode: target.episode, createdAt: now(), link: release.link)
                await store.update { $0.pending.append(pending) }
                tracked.append(TrackedTransfer(pending: pending, transfer: found, phase: TransferPhase(found)))
                startIfNeeded()
            }
            throw AlreadyAdded.downloading(transferID: found.id, percent: found.percentDone ?? 0)
        }
    }

    public func pollOnce() async {
        guard let putio else { return }
        for id in tracked.filter({ !$0.notified }).map(\.id) {
            let transfer: PutioTransfer
            do {
                transfer = try await putio.transfer(id: id)
                failures[id] = nil
            } catch AppError.http(_, status: 404) {
                // Removed on put.io's site: there's nothing left to follow, now or at the next launch.
                await forget(id)
                continue
            } catch {
                failures[id, default: 0] += 1
                if failures[id, default: 0] >= Self.maxFailures {
                    failures[id] = nil
                    await report(failed: id, "put.io stopped answering about this download. Check it on put.io.")
                }
                continue
            }
            guard let index = tracked.firstIndex(where: { $0.id == id }) else { continue }
            var detector = detectors[id] ?? StallDetector()
            tracked[index].transfer = transfer
            tracked[index].phase = TransferPhase(transfer)
            tracked[index].isStalled = detector.isStalled(transfer, now: now())
            detectors[id] = detector
            await settle(id)
        }
    }

    /// The failed downloads that may work when tried again (Retry All).
    public var retryable: [TrackedTransfer] { tracked.filter(\.canRetry) }

    /// What became of a Retry, or of Retry All.
    public enum RetryOutcome: Sendable, Equatable {
        /// What to tell the user ("Trying Heat again").
        case message(String)
        /// Not enough space: the make-room question is up (`room.offer`); it says the rest.
        case asking
    }

    /// Tries failed downloads again: `ids`, or every one that can be. Those put.io had no space for are checked
    /// together, so there's one question at most (none when Settings makes room without asking).
    @discardableResult
    public func retryFailed(_ ids: [Int64]? = nil) async -> RetryOutcome {
        let items = retryable.filter { ids?.contains($0.id) ?? true }
        guard !items.isEmpty else { return .message("Nothing to try again.") }
        let short = items.filter(OutOfSpace.matches)
        let others = items.filter { !OutOfSpace.matches($0) }
        let failed = await retryEach(others.map(\.id)).count
        var retried = others.count - failed
        var problem: String?
        if !short.isEmpty {
            switch await room.prepareRetry(short) {
            case let .offer(offer):
                room.offer = offer
                return .asking
            case .retried: retried += short.count
            case let .failed(message): problem = message
            }
        }
        if let problem { return .message(problem) }
        if items.count == 1 {
            let title = RoomOffer.title(for: TransferTarget(items[0].pending))
            return .message(retried == 1 ? "Trying \(title) again" : "Couldn't reach put.io to try \(title) again.")
        }
        if retried == 0 { return .message("Couldn't reach put.io to try them again.") }
        return .message("Trying \(retried) download\(retried == 1 ? "" : "s") again" + (failed > 0 ? ". \(failed) couldn't be." : ""))
    }

    /// Retries each, carrying on past the ones that can't be. Returns why those couldn't.
    private func retryEach(_ ids: [Int64]) async -> [any Error] {
        var errors: [any Error] = []
        for id in ids {
            do { try await retry(id) } catch { errors.append(error) }
        }
        return errors
    }

    /// The transfer to follow for a failed download tried again: the same one when put.io has it running or finished
    /// after all (it had only stopped answering, or the file hadn't shown up), retried when put.io says it failed, or
    /// sent again when put.io no longer has it.
    private func revive(_ item: TrackedTransfer, putio: any PutioService) async throws -> PutioTransfer {
        do {
            let current = try await putio.transfer(id: item.id)
            guard case .failed = TransferPhase(current) else { return current }
            return try await putio.retryTransfer(id: item.id)
        } catch AppError.http(_, status: 404) {
            guard let link = item.pending.link else { throw AppError.http(service: "putio", status: 404) }
            return try await inFolder(for: TransferTarget(item.pending), putio: putio) { folder in
                try await putio.addTransfer(url: link, saveParentID: folder)
            }
        }
    }

    /// Tries a failed transfer again and follows it.
    public func retry(_ id: Int64) async throws {
        guard let putio else { throw AppError.unauthorized(service: "putio") }
        guard let item = tracked.first(where: { $0.id == id }) else {
            _ = try await putio.retryTransfer(id: id)
            return
        }
        // Tapped twice, or already on its way.
        guard item.isFailed else { return }
        let transfer = try await revive(item, putio: putio)
        guard tracked.contains(where: { $0.id == id && $0.isFailed }) else { return }
        let old = item.pending
        let pending = PendingTransfer(transferID: transfer.id, tmdbID: old.tmdbID, kind: old.kind, title: old.title,
                                      posterPath: old.posterPath, backdropPath: old.backdropPath, season: old.season,
                                      episode: old.episode, createdAt: now(), link: old.link)
        // put.io may still report the old error for a moment: it's queued again either way.
        var phase = TransferPhase(transfer)
        if case .failed = phase { phase = .queued }
        tracked.removeAll { $0.id == id || $0.id == transfer.id }
        tracked.append(TrackedTransfer(pending: pending, transfer: transfer, phase: phase))
        detectors[id] = nil
        completedSince[id] = nil
        await store.update { state in
            state.pending.removeAll { $0.transferID == id || $0.transferID == pending.transferID }
            state.pending.append(pending)
        }
        await settle(pending.transferID)
        startIfNeeded()
    }

    /// Folders running downloads save into (making room never deletes them).
    var busyFolders: Set<Int64> {
        Set(tracked.filter { !$0.notified }.compactMap { $0.transfer?.saveParentId })
    }

    public func cancel(_ id: Int64) async throws {
        try await putio?.cancelTransfers(ids: [id])
        tracked.removeAll { $0.id == id }
        await store.update { $0.pending.removeAll { $0.transferID == id } }
    }

    /// Takes a finished or failed transfer off the list, for good: it's not saved for the next launch either.
    public func dismiss(_ id: Int64) {
        tracked.removeAll { $0.id == id }
        Task { [store] in await store.update { $0.pending.removeAll { $0.transferID == id } } }
    }

    /// Drops a transfer put.io no longer has, here and from what's saved for the next launch.
    private func forget(_ id: Int64) async {
        tracked.removeAll { $0.id == id }
        detectors[id] = nil
        failures[id] = nil
        completedSince[id] = nil
        await store.update { $0.pending.removeAll { $0.transferID == id } }
    }

    /// The latest download of exactly this; for an episode with none of its own, the season download running for it.
    public func latest(tmdbID: Int, season: Int? = nil, episode: Int? = nil) -> TrackedTransfer? {
        if let own = tracked.last(where: { $0.pending.tmdbID == tmdbID && $0.pending.season == season && $0.pending.episode == episode }) {
            return own
        }
        guard episode != nil, let season else { return nil }
        return self.season(tmdbID: tmdbID, season: season)
    }

    /// The running download of `release` followed here (same torrent), for its mark in Versions.
    public func following(_ release: Release) -> TrackedTransfer? {
        guard let hash = release.infoHash else { return nil }
        return tracked.last { !$0.notified && $0.transfer?.hash.flatMap(Magnet.normalize) == hash }
    }

    /// The download of a whole `season` that is still running (a finished or failed one doesn't count: an episode the
    /// pack lacked is simply not in put.io).
    public func season(tmdbID: Int, season: Int) -> TrackedTransfer? {
        tracked.last { $0.pending.tmdbID == tmdbID && $0.pending.season == season && $0.pending.episode == nil && !$0.notified }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    private func startIfNeeded() {
        guard loop == nil, tracked.contains(where: { !$0.notified }) else { return }
        loopGeneration += 1
        let mine = loopGeneration
        loop = Task { [weak self] in
            while let self, !Task.isCancelled, self.tracked.contains(where: { !$0.notified }) {
                try? await Task.sleep(for: self.pollInterval)
                await self.pollOnce()
            }
            if let self, self.loopGeneration == mine { self.loop = nil }
        }
    }

    /// When each finished transfer was first seen finished (to stop waiting for a file that never shows up).
    private var completedSince: [Int64: Date] = [:]
    /// How long a finished transfer may take to show its file before it's reported as a problem.
    static let fileGrace: TimeInterval = 180

    /// Waits a little (put.io can take a moment to list a finished transfer's files), then reports the transfer as
    /// failed with `message` instead of showing it as downloading forever.
    private func giveUpIfStuck(_ id: Int64, _ message: String) async {
        let since = completedSince[id] ?? now()
        completedSince[id] = since
        guard now().timeIntervalSince(since) >= Self.fileGrace else { return }
        completedSince[id] = nil
        await report(failed: id, message)
    }

    /// Shows the transfer as failed with `message`, stops following it, and tells the app once.
    private func report(failed id: Int64, _ message: String, needsAnotherVersion: Bool = false) async {
        guard let index = tracked.firstIndex(where: { $0.id == id }) else { return }
        tracked[index].phase = .failed(message: message)
        tracked[index].notified = true
        tracked[index].needsAnotherVersion = needsAnotherVersion
        let failed = tracked[index]
        await store.update { $0.pending.removeAll { $0.transferID == id } }
        onEvent?(.failed(failed))
    }

    static let log = Logger(subsystem: "app.amdb", category: "release-safety")

    /// A finished download that holds a program or no video: deleted from put.io (to its trash), its release
    /// remembered so it's never offered again, and reported as failed so the title offers another version.
    private func discardFake(_ id: Int64, fileID: Int64, reason: String) async {
        guard let item = tracked.first(where: { $0.id == id }) else { return }
        try? await putio?.deleteFiles(ids: [fileID])
        let keys = DownloadCheck.badReleaseKeys(hash: item.transfer?.hash, link: item.pending.link)
        #if DEBUG
        Self.log.debug("Removed fake download \(item.transfer?.name ?? item.pending.title, privacy: .public): \(reason, privacy: .public)")
        #endif
        await store.update { state in
            state.pending.removeAll { $0.transferID == id }
            state.badReleases.formUnion(keys)
        }
        completedSince[id] = nil
        guard let index = tracked.firstIndex(where: { $0.id == id }) else { return }
        tracked[index].phase = .failed(message: DownloadCheck.fakeMessage)
        tracked[index].notified = true
        tracked[index].needsAnotherVersion = true
        onEvent?(.failed(tracked[index]))
    }

    /// The saved file or folder of a finished transfer, by its name in the folder it was saved to.
    static func findSaved(_ transfer: PutioTransfer, putio: any PutioService) async -> Int64? {
        guard let name = transfer.name, !name.isEmpty,
              let files = try? await putio.listFiles(parentID: transfer.saveParentId ?? 0).files else { return nil }
        return files.first { $0.name == name }?.id
            ?? files.first { ($0.name as NSString).deletingPathExtension == (name as NSString).deletingPathExtension }?.id
    }

    /// Resolves a finished transfer to its playable file, records it in the library, and emits one event.
    private func settle(_ id: Int64) async {
        guard let putio, let item = tracked.first(where: { $0.id == id }), !item.notified else { return }
        switch item.phase {
        case let .completed(reported):
            let pending = item.pending
            // put.io sometimes reports a finished transfer without its file: look for it by name where it was saved.
            var found = reported
            if found == nil, let transfer = item.transfer { found = await Self.findSaved(transfer, putio: putio) }
            guard let fileID = found else {
                await giveUpIfStuck(id, "Finished on put.io, but its file wasn't found. Look for it in Library → Files.")
                return
            }
            switch await DownloadCheck.inspect(fileID, putio: putio) {
            case let .program(name):
                await discardFake(id, fileID: fileID, reason: "contains a program (\(name))")
                return
            case .noVideo:
                let since = completedSince[id] ?? now()
                completedSince[id] = since
                if now().timeIntervalSince(since) >= Self.fileGrace { await discardFake(id, fileID: fileID, reason: "no video inside") }
                return
            case .video, .unknown:
                break
            }
            // A whole season: every episode in it goes into the library, and Play starts at the first one, or at the
            // episode asked for when the pack was sent for one.
            var episodes: [(file: PutioFile, match: LibraryMatch)] = []
            if pending.tmdbID > 0, pending.kind == .tv, pending.season != nil,
               let videos = try? await PlaybackResolver.videos(in: fileID, putio: putio) {
                episodes = EpisodeNumbering.packEpisodes(videos, target: pending)
            }
            var start = episodes.first?.file
            if let wanted = pending.episode {
                if episodes.count > 1 {
                    start = episodes.first { $0.match.episode == wanted && $0.match.season == pending.season }?.file
                    if start == nil {
                        completedSince[id] = nil
                        await library?.record(episodes)
                        await report(failed: id, "Season \(pending.season ?? 0) finished, but episode \(wanted) wasn't in it. "
                            + "The other episodes are in your library.", needsAnotherVersion: true)
                        return
                    }
                } else {
                    // One episode's own download: matched as before.
                    episodes = []
                }
            }
            let resolved = episodes.isEmpty ? try? await PlaybackResolver.playableFile(fileID, putio: putio) : start
            guard let file = resolved, let index = tracked.firstIndex(where: { $0.id == id }) else {
                await giveUpIfStuck(id, "Finished on put.io, but there's no video in it. Look for it in Library → Files.")
                return
            }
            tracked[index].playableFile = file
            tracked[index].notified = true
            completedSince[id] = nil
            if !episodes.isEmpty {
                await library?.record(episodes)
            } else if pending.tmdbID > 0 {
                let match = LibraryMatch(
                    tmdbID: pending.tmdbID, mediaType: pending.kind, season: pending.season, episode: pending.episode,
                    confidence: 1, title: pending.title, posterPath: pending.posterPath, backdropPath: pending.backdropPath)
                await library?.record(file: file, match: EpisodeNumbering.repaired(match, fileName: file.name) ?? match)
            }
            let replaced = keepOneVersion ? await replaceOldCopies(newIDs: episodes.isEmpty ? [file.id] : episodes.map(\.file.id)) : 0
            await store.update { $0.pending.removeAll { $0.transferID == id } }
            if let done = tracked.first(where: { $0.id == id }) { onEvent?(.ready(done)) }
            if replaced > 0 { onEvent?(.replaced(count: replaced)) }
        case .failed:
            guard let index = tracked.firstIndex(where: { $0.id == id }) else { return }
            tracked[index].notified = true
            await store.update { $0.pending.removeAll { $0.transferID == id } }
            if let failed = tracked.first(where: { $0.id == id }) { onEvent?(.failed(failed)) }
        default:
            break
        }
    }
}
