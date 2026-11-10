import AMDBCore
import Foundation

/// Resume positions across devices. put.io holds the value every device shares (read with `startFrom`, written with
/// `setStartFrom` / `resetStartFrom`); each one is kept with when it was true, and the newest wins (`WatchProgress`).
extension LibraryIndex {
    /// How long a position check may wait for put.io before the app goes on without it.
    public static let positionTimeout: Duration = .seconds(4)

    /// When the file was last watched anywhere, if known.
    public func watchedAt(fileID: Int64) -> Date? { positions[fileID]?.watchedAt }

    /// Being played on this device right now, as far as can be told: the player saved its position here in the last
    /// two minutes (it saves every few seconds while playing).
    public func isPlayingNow(fileID: Int64, now: Date = Date()) -> Bool {
        guard let progress = positions[fileID], progress.source == .device else { return false }
        return now.timeIntervalSince(progress.at) < 120
    }

    /// Something is being played on this device, as far as can be told: the player saved a position in the last two
    /// minutes.
    public func isPlayingNow(now: Date = Date()) -> Bool {
        guard let last = lastProgressAt else { return false }
        return now.timeIntervalSince(last) < 120
    }

    /// The player closed after its last save: nothing plays here now.
    func notePlaybackEnded() {
        lastProgressAt = nil
    }

    /// Gives `to` (a new version) where `from` (the copy it replaces) was: its position and whether it was watched,
    /// when `from` was watched more recently. Saved for put.io like a position played here (the main profile's only).
    public func carryWatchState(from: Int64, to: Int64, now: Date = Date()) {
        guard let old = positions[from], old.seconds > 0 || old.isWatched else { return }
        if let current = positions[to], (current.watchedAt ?? .distantPast) >= (old.watchedAt ?? .distantPast) { return }
        positions[to] = WatchProgress(seconds: old.seconds, at: now, source: .device, watchedAt: old.watchedAt ?? now,
                                      pending: followsSharedWatchState, finishedAt: old.finishedAt)
        Task { await persist() }
    }

    /// When each file was last watched, as far as anything here knows: positions, watched marks and the plays shared
    /// with the user's other devices. Files never watched aren't in it.
    public func lastSeen(fileIDs: [Int64], log: [WatchLogEntry]) -> [Int64: Date] {
        var seen: [Int64: Date] = [:]
        func note(_ id: Int64, _ date: Date?) { if let date, date > (seen[id] ?? .distantPast) { seen[id] = date } }
        for id in fileIDs { note(id, positions[id]?.watchedAt); note(id, positions[id]?.finishedAt) }
        let wanted = Set(fileIDs)
        for entry in log where wanted.contains(entry.fileID) { note(entry.fileID, entry.at) }
        return seen
    }

    /// Watched to the end (`Watched`) on any device, and not rewatched since. A position saved elsewhere (another
    /// device, put.io's site) that's already in the last minutes (`Watched.threshold`) counts too, when the video's
    /// real length is known (the player's, or put.io's). Both forms answer the same for a file the library has:
    /// an episode stopped in its credits on another device is watched whichever way the player asks, so a short
    /// peek at it here can't un-mark it.
    public func isWatched(fileID: Int64) -> Bool {
        let entry = entries.first { $0.id == fileID }
        return isWatched(fileID: fileID, seconds: resumeSeconds(fileID: fileID), length: durations[fileID] ?? entry?.file.duration)
    }

    public func isWatched(_ entry: LibraryEntry) -> Bool {
        isWatched(fileID: entry.id, seconds: resumeSeconds(for: entry), length: durations[entry.id] ?? entry.file.duration)
    }

    /// Where playing `entry` starts: its position, or the beginning once it's watched (put.io's position from another
    /// device may still sit in the credits).
    public func startSeconds(for entry: LibraryEntry) -> Int { isWatched(entry) ? 0 : resumeSeconds(for: entry) }

    private func isWatched(fileID: Int64, seconds: Int, length: Int?) -> Bool {
        if positions[fileID]?.isWatched == true { return true }
        // Played on another source's server, and nothing about it here.
        if playedOnlyOnServer(fileID) { return true }
        guard seconds >= Watched.rewatchSeconds, let length else { return false }
        return Watched.isReached(position: Double(seconds), duration: Double(length))
    }

    /// Positions in put.io's file list. That field isn't documented, so only a started position counts: a missing or
    /// zero value never removes one (the file's own start-from, read by `checkPositions`, does that).
    func notePutioList(_ files: [PutioFile], readAt: Date, firstRead: Bool) {
        // put.io's positions are the main profile's.
        guard followsSharedWatchState else { return }
        for file in files {
            guard let seconds = file.startFrom, seconds > 0 else { continue }
            // On the very first read there's nothing to compare with, so it says nothing about when it was watched.
            let incoming = WatchProgress(seconds: seconds, at: readAt, source: .putio, watchedAt: firstRead ? nil : readAt)
            let merged = WatchProgress.merged(positions[file.id], incoming)
            if merged != positions[file.id] { positions[file.id] = merged }
        }
    }

    /// Watch state a source other than put.io keeps itself (a Jellyfin server: every client of it shares it), read at
    /// `readAt`. Against what's known here, the newer wins (`WatchProgress`):
    /// - a started position is as of the server's last play of the video when it says (its clock), else of the read;
    ///   it counts like put.io's (a rewatch elsewhere un-marks a watched video, a peek doesn't);
    /// - played with no position: watched elsewhere (marking it played doesn't date it: as of the read). A video
    ///   started here becomes watched (its resume card goes, a show's next episode is up next); one never seen here
    ///   just shows as watched (`sourcePlayed`), without an Up Next card for every show ever watched on the server;
    /// - neither, after a position here: reset elsewhere, but only when the server played it after that position was
    ///   saved here (a report the server never got doesn't wipe it).
    func noteSourceProgress(_ values: [Int64: SourceProgress], readAt: Date, firstRead: Bool) {
        // The server keeps one watch state for the account: the main profile's.
        guard followsSharedWatchState else { return }
        for (id, progress) in values {
            if progress.played, progress.seconds == 0 { sourcePlayed.insert(id) } else { sourcePlayed.remove(id) }
            let current = positions[id]
            if progress.seconds > 0 {
                let watchedAt = progress.lastPlayedAt ?? (firstRead ? nil : readAt)
                let incoming = WatchProgress(seconds: progress.seconds, at: progress.lastPlayedAt ?? readAt, source: .putio,
                                             watchedAt: watchedAt)
                let merged = WatchProgress.merged(current, incoming)
                if merged != current { positions[id] = merged }
            } else if progress.played {
                // A position saved here after the read began is newer.
                guard let current, !current.isWatched, current.at < readAt else { continue }
                positions[id] = WatchProgress(seconds: 0, at: readAt, source: .putio,
                                              watchedAt: WatchProgress.latest(current.watchedAt, progress.lastPlayedAt),
                                              finishedAt: readAt)
            } else {
                guard let current, !current.isWatched, current.seconds > 0, let played = progress.lastPlayedAt,
                      current.at < played else { continue }
                positions[id] = WatchProgress(seconds: 0, at: played, source: .putio, watchedAt: current.watchedAt)
            }
        }
    }

    /// Watched only by what another source's server says (`sourcePlayed`), nothing known here.
    func playedOnlyOnServer(_ fileID: Int64) -> Bool {
        followsSharedWatchState && positions[fileID] == nil && sourcePlayed.contains(fileID)
    }

    /// Positions read from put.io's start-from (as of `readAt`, when the reads began). A changed value means the file
    /// was watched since, somewhere; 0 means it was reset (watched to the end elsewhere).
    public func notePutioPositions(_ values: [Int64: Int], readAt: Date) {
        guard followsSharedWatchState, !values.isEmpty else { return }
        for (id, seconds) in values {
            let incoming = WatchProgress(seconds: seconds, at: readAt, source: .putio, watchedAt: seconds > 0 ? readAt : nil)
            let merged = WatchProgress.merged(positions[id], incoming)
            if merged != positions[id] { positions[id] = merged }
        }
        Task { await persist() }
    }

    /// Plays from the user's other Apple devices (`WatchLog`): newer positions win, and a file this library doesn't
    /// have shows from what the log knows about it until the next update.
    public func noteOtherDevices(_ log: [WatchLogEntry]) {
        guard !log.isEmpty else { return }
        for item in log {
            let incoming = WatchProgress(seconds: item.seconds, at: item.at, source: .otherDevice, watchedAt: item.at,
                                         finishedAt: item.isWatched ? item.at : nil)
            let merged = WatchProgress.merged(positions[item.fileID], incoming)
            if merged != positions[item.fileID] { positions[item.fileID] = merged }
            if let duration = item.duration, duration > 0, durations[item.fileID] == nil { durations[item.fileID] = duration }
            // A watched episode too: its show's next one is up next. Only put.io's files: another source's item (from
            // an older build's log) can't be played from the log, so it's never added as a card of its own.
            if SourceID.isPutio(item.fileID), merged.seconds >= 30 || merged.isWatched, !goneFiles.contains(item.fileID),
               !entries.contains(where: { $0.id == item.fileID }) {
                notePlayed(item.entry)
            }
        }
        Task { await persist() }
    }

    /// Positions and removed cards the applied profile's file brought from another device (`AppModel.refreshProfiles`):
    /// per file the newer position wins (one played here just now is newer), as for another device's plays.
    public func noteProfileCopy(positions incoming: [Int64: WatchProgress], hiddenCards cards: [Int64: Int]) {
        for (id, position) in incoming {
            var position = position
            position.source = .otherDevice
            position.pending = false
            let merged = WatchProgress.merged(positions[id], position)
            if merged != positions[id] { positions[id] = merged }
        }
        for (id, mark) in cards where hiddenCards[id] != mark { hiddenCards[id] = mark }
        if !incoming.isEmpty || !cards.isEmpty { Task { await persist() } }
    }

    /// put.io has the position saved at `at` (nothing newer was saved meanwhile).
    public func markSent(fileID: Int64, at: Date) {
        guard var record = positions[fileID], record.pending, record.at == at else { return }
        record.pending = false
        positions[fileID] = record
        Task { await persist() }
    }

    /// Positions saved here that put.io doesn't have yet (only put.io's files ever wait for put.io, and only the main
    /// profile's positions go there).
    public var pendingPositions: [(fileID: Int64, seconds: Int, at: Date)] {
        guard followsSharedWatchState else { return [] }
        return positions.filter { $0.value.pending && SourceID.isPutio($0.key) }.map { ($0.key, $0.value.seconds, $0.value.at) }.sorted { $0.at < $1.at }
    }

    /// Sends positions put.io didn't get when they were saved (offline, an error). A file put.io no longer has is
    /// given up on.
    public func sendPending() async {
        guard followsSharedWatchState, let putio = putioService else { return }
        for item in pendingPositions {
            do {
                try await Self.send(item.seconds, fileID: item.fileID, to: putio)
                markSent(fileID: item.fileID, at: item.at)
            } catch AppError.http(_, status: 404) {
                markSent(fileID: item.fileID, at: item.at)
            } catch {
                continue
            }
        }
    }

    /// Saves a position in put.io (0 forgets it: watched to the end).
    nonisolated static func send(_ seconds: Int, fileID: Int64, to putio: any PutioService) async throws {
        if seconds == 0 {
            try await putio.resetStartFrom(fileID: fileID)
        } else {
            try await putio.setStartFrom(fileID: fileID, seconds: seconds)
        }
    }

    /// Reads put.io's current position for each file, `parallelism` at a time, each given up on after `timeout`
    /// (it's then left as it was). Returns the positions read. Other sources' files are skipped (their positions come
    /// with their library).
    @discardableResult
    public func checkPositions(_ fileIDs: [Int64], timeout: Duration = positionTimeout, parallelism: Int = 6,
                               now: Date = Date()) async -> [Int64: Int] {
        let fileIDs = fileIDs.filter(SourceID.isPutio)
        // put.io's positions are the main profile's: another profile doesn't ask.
        guard followsSharedWatchState, let putio = putioService, !fileIDs.isEmpty else { return [:] }
        let account = generation
        enum Outcome: Sendable { case position(Int), gone, unknown }
        var read: [Int64: Int] = [:]
        var gone: [Int64] = []
        await withTaskGroup(of: (Int64, Outcome).self) { group in
            var next = 0
            func add() {
                let id = fileIDs[next]
                next += 1
                group.addTask {
                    do {
                        return (id, .position(try await Self.withTimeout(timeout) { try await putio.startFrom(fileID: id) }))
                    } catch AppError.http(_, status: 404) {
                        return (id, .gone)
                    } catch {
                        return (id, .unknown)
                    }
                }
            }
            while next < min(max(parallelism, 1), fileIDs.count) { add() }
            while let (id, outcome) = await group.next() {
                switch outcome {
                case let .position(seconds): read[id] = seconds
                case .gone: gone.append(id)
                case .unknown: break
                }
                if next < fileIDs.count { add() }
            }
        }
        // The account was signed out (or changed) while put.io was answering: these positions aren't its.
        guard account == generation else { return [:] }
        for id in gone {
            goneFiles.insert(id)
            dropPlayedOutside(id)
        }
        // A file put.io no longer has stays forgotten across launches, not just until the app quits.
        if !gone.isEmpty { await persist() }
        notePutioPositions(read, readAt: now)
        return read
    }

    /// The position to resume `fileID` from: its source's current one when it answers within `timeout` (it may have
    /// been watched on another device since this one last looked), merged with what's known here; newest wins. put.io's
    /// start-from for put.io's files; another source's own watch state (`MediaSource.position`) for its entries. No
    /// answer in time: what's known here. Another profile: what's known here, without asking.
    public func freshResumeSeconds(fileID: Int64, timeout: Duration = .seconds(2)) async -> Int {
        // Another profile's positions are only ever here.
        guard followsSharedWatchState else { return resumeSeconds(fileID: fileID) }
        if SourceID.isPutio(fileID) {
            await checkPositions([fileID], timeout: timeout)
        } else if let entry = entries.first(where: { $0.id == fileID }), let source = source(for: entry) {
            let account = generation
            let readAt = Date()
            if let progress = try? await Self.withTimeout(timeout, service: "source", { try await source.position(for: entry) }),
               account == generation {
                noteSourceProgress([fileID: progress], readAt: readAt, firstRead: false)
                Task { await persist() }
            }
        }
        return resumeSeconds(fileID: fileID)
    }

    /// Files whose position is worth asking put.io about, newest first: what any device played lately (`log`), files
    /// with a position or watched (most recently watched first: a rewatch elsewhere brings one back), then put.io's
    /// most recently changed videos. `recentSlots` are kept for those last ones, so a long list of started files can't
    /// crowd out one started elsewhere just now.
    public func positionCandidates(log: [WatchLogEntry], limit: Int = 30, recentSlots: Int = 10) -> [Int64] {
        var ids: [Int64] = []
        var seen: Set<Int64> = []
        func add(_ id: Int64, upTo cap: Int) { if ids.count < cap, seen.insert(id).inserted { ids.append(id) } }
        let known = max(limit - recentSlots, 0)
        for item in log.sorted(by: { $0.at > $1.at }) where item.seconds >= 30 || item.isWatched { add(item.fileID, upTo: known) }
        let started = entries.filter { resumeSeconds(for: $0) >= 30 || isWatched($0) }.sorted { a, b in
            let wa = positions[a.id]?.watchedAt ?? .distantPast, wb = positions[b.id]?.watchedAt ?? .distantPast
            return wa != wb ? wa > wb : (a.file.updatedAt ?? "") > (b.file.updatedAt ?? "")
        }
        for entry in started { add(entry.id, upTo: known) }
        for entry in entries.sorted(by: { ($0.file.updatedAt ?? "") > ($1.file.updatedAt ?? "") }) { add(entry.id, upTo: limit) }
        return ids
    }

    /// Forgets put.io's and other devices' positions for files that left the library long ago (never this device's
    /// unsent ones, nor anything the library still has).
    func prunePositions(now: Date, olderThan age: TimeInterval = 60 * 86_400) {
        let ids = Set(entries.map(\.id))
        positions = positions.filter { id, record in
            ids.contains(id) || record.pending || now.timeIntervalSince(record.at) < age
        }
    }

    nonisolated static func withTimeout<T: Sendable>(_ timeout: Duration, service: String = "putio",
                                                     _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw AppError.timeout(service: service)
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw AppError.timeout(service: service) }
            return first
        }
    }
}
