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
        setPosition(to, WatchProgress(seconds: old.seconds, at: now, source: .device, watchedAt: old.watchedAt ?? now,
                                      pending: followsSharedWatchState, finishedAt: old.finishedAt))
        Task { await persist() }
    }

    /// When each file was last watched, as far as anything here knows: positions, watched marks and the plays shared
    /// with the user's other devices. Files never watched aren't in it.
    public func lastSeen(fileIDs: [Int64], log: [WatchLogEntry]) -> [Int64: Date] {
        var seen: [Int64: Date] = [:]
        func note(_ id: Int64, _ date: Date?) { if let date, date > (seen[id] ?? .distantPast) { seen[id] = date } }
        for id in fileIDs { note(id, positions[id]?.watchedAt); note(id, positions[id]?.finishedAt) }
        let wanted = Set(fileIDs)
        // A "Mark as Unwatched" isn't a time it was watched.
        for entry in log where wanted.contains(entry.fileID) && !entry.isMarkedUnwatched { note(entry.fileID, entry.at) }
        return seen
    }

    /// Watched to the end (`Watched`) on any device, and not rewatched since. A position saved elsewhere (another
    /// device, put.io's site) that's already in the last minutes (`Watched.threshold`) counts too, when the video's
    /// real length is known (the player's, or put.io's). Both forms answer the same for a file the library has:
    /// an episode stopped in its credits on another device is watched whichever way the player asks, so a short
    /// peek at it here can't un-mark it.
    ///
    /// Seen is the title's, not the file's (`TitleMarks`): a file of a movie or episode the profile watched on another
    /// copy (one deleted since, another version, a server's) is watched too, unless this file was played again
    /// (`Watched.rewatchSeconds` or more) after that (`isSeenOnAnotherCopy`). Positions stay per file.
    public func isWatched(fileID: Int64) -> Bool {
        let entry = entries.first { $0.id == fileID }
        if isWatched(fileID: fileID, seconds: resumeSeconds(fileID: fileID), length: durations[fileID] ?? entry?.file.duration) {
            return true
        }
        return entry.map(isSeenOnAnotherCopy) ?? false
    }

    public func isWatched(_ entry: LibraryEntry) -> Bool {
        isFileWatched(entry) || isSeenOnAnotherCopy(entry)
    }

    /// This file itself watched (its own position, put.io's or its server's state), whatever its title's mark says.
    /// For what's about the file's position (where to resume, which copy was watched last, what to ask put.io about).
    public func isFileWatched(_ entry: LibraryEntry) -> Bool {
        isWatched(fileID: entry.id, seconds: resumeSeconds(for: entry), length: durations[entry.id] ?? entry.file.duration)
    }

    /// The title `entry` is was seen (its mark: on any copy, on any device of the profile), and this file wasn't
    /// played again since. A peek (under `Watched.rewatchSeconds`), or a position older than the mark, doesn't count;
    /// a position with no known date (put.io's first read) neither.
    func isSeenOnAnotherCopy(_ entry: LibraryEntry) -> Bool {
        guard let key = TitleMarks.key(entry.match), let mark = titleMarks[key], mark.watched else { return false }
        guard let own = positions[entry.id], !own.isWatched, own.seconds >= Watched.rewatchSeconds,
              let played = own.watchedAt else { return true }
        return played <= mark.at
    }

    /// The profile says it has seen a movie or a whole show (`TitleMarks.key` or `showKey`), with no file played.
    public func markTitleSeen(key: String, at: Date) {
        guard TitleMarks.parse(key) != nil,
              TitleMarks.note(TitleMark(watched: true, at: ProfileFile.rounded(at)), for: key, in: &titleMarks) else { return }
        Task { await persist() }
    }

    /// A watched mark for the movie or episode (whether or not the library has a file of it).
    public func hasWatchedMark(tmdbID: Int, kind: MediaKind, season: Int? = nil, episode: Int? = nil) -> Bool {
        guard let key = TitleMarks.key(tmdbID: tmdbID, kind: kind, season: season, episode: episode) else { return false }
        return titleMarks[key]?.watched == true
    }

    /// The episodes of a show's season the profile has seen: a copy here watched (`isWatched`), or, for an episode the
    /// library has no file of (deleted since), its mark.
    public func watchedEpisodes(tmdbID: Int, season: Int) -> Set<Int> {
        let files = matching(tmdbID: tmdbID, season: season)
        var watched = Set(files.filter(isWatched).compactMap { $0.match?.episode })
        let held = Set(files.compactMap { $0.match?.episode })
        for (key, mark) in titleMarks where mark.watched {
            guard let title = TitleMarks.parse(key), title.kind == .tv, title.tmdbID == tmdbID, title.season == season,
                  let episode = title.episode, !held.contains(episode) else { continue }
            watched.insert(episode)
        }
        return watched
    }

    /// Sets a file's position and marks its title (`TitleMarks`) when the file is a matched movie or episode: seen
    /// when it was watched to the end; started again (unwatched) on a rewatch, replacing a watched mark older than
    /// it: the file's own (it was watched, and played again past `Watched.rewatchSeconds`), or, when `play` (a play
    /// here or on another device, dated when it happened), a play of another copy of a title seen before. `title`: what
    /// the file is when the library doesn't have it (a watch log's play).
    func setPosition(_ id: Int64, _ new: WatchProgress, play: Bool = false, title: LibraryMatch? = nil) {
        let old = positions[id]
        positions[id] = new
        if let finished = new.finishedAt {
            guard finished != old?.finishedAt else { return }
            noteTitleMark(TitleMark(watched: true, at: ProfileFile.rounded(finished)), fileID: id, title: title)
        } else if new.seconds >= Watched.rewatchSeconds, old?.isWatched == true || play {
            noteTitleMark(TitleMark(watched: false, at: ProfileFile.rounded(new.at)), fileID: id, title: title)
        }
    }

    /// `mark` for the title of `fileID` (the library's match, else `title`), when it's newer than the one there; an
    /// unwatched mark only replaces a watched one (nothing to undo otherwise).
    private func noteTitleMark(_ mark: TitleMark, fileID: Int64, title: LibraryMatch? = nil) {
        guard let key = TitleMarks.key(entries.first(where: { $0.id == fileID })?.match ?? title) else { return }
        let current = titleMarks[key]
        guard mark.watched || current?.watched == true, TitleMarks.wins(mark, over: current) else { return }
        titleMarks[key] = mark
    }

    /// Marks titles seen from what's known of their files here: watched positions from before marks (a profile's file
    /// or the saved library of an older build), a file matched only now, put.io's or a server's watched state (the
    /// main profile's). A newer mark stays (a title started again since). A file watched with no date known (played on
    /// a server, a position in the credits) marks a title with no mark yet only, as of when it was played if known.
    func recordTitleMarks() {
        var marks = titleMarks
        for entry in entries {
            guard let key = TitleMarks.key(entry.match) else { continue }
            if let finished = positions[entry.id]?.finishedAt {
                let mark = TitleMark(watched: true, at: ProfileFile.rounded(finished))
                _ = TitleMarks.note(mark, for: key, in: &marks)
            } else if marks[key] == nil, isFileWatched(entry) {
                let at = positions[entry.id]?.watchedAt ?? Date(timeIntervalSince1970: 0)
                marks[key] = TitleMark(watched: true, at: ProfileFile.rounded(at))
            }
        }
        if marks != titleMarks { titleMarks = marks }
    }

    /// Marks titles seen from the watch log's plays watched to the end (each as of its play), whether or not the
    /// library has the file now: a play of a file deleted since still says what was seen (the log keeps each play's
    /// title). A newer mark stays.
    func recordTitleMarks(fromLog log: [WatchLogEntry]) {
        var marks = titleMarks
        for item in log where item.isWatched {
            guard let key = TitleMarks.key(item.entry.match) else { continue }
            _ = TitleMarks.note(TitleMark(watched: true, at: ProfileFile.rounded(item.at)), for: key, in: &marks)
        }
        if marks != titleMarks { titleMarks = marks }
    }

    // MARK: Files gone

    /// How long a file is gone from the library before its position and removed card leave the profile.
    public static let forgetMissingAfter: TimeInterval = 30 * 86_400
    /// put.io files asked about after an update, at most (`confirmGone`).
    static let goneChecksPerUpdate = 12

    /// After an update: files that left the library, or that the profile holds something of (a position, a removed
    /// card), start being missing (`missingSince`), once, only when they're known to be gone:
    /// - another source's video that a read of that source in full (`readInFull`: not stopped at a limit, no folder
    ///   passed over) didn't find. One that left in a read that wasn't in full waits for the next one that is
    ///   (`leftUnread`). Another source's file never seen here (a server another device of the profile has) is never
    ///   missing: this device can't tell;
    /// - put.io's files put.io said it no longer has (`goneFiles`: asked by `confirmGone` or `checkPositions`), or
    ///   deleted here (`forget`). put.io's walk says nothing either way: it reads only the library's folders (a file
    ///   played from Files, or moved out of them, is still there), and can stop at its folder cap or pass over a picked
    ///   folder put.io didn't list.
    /// A file in the library again isn't missing.
    func noteMissing(before: [Int64: SourceKey?], readInFull: Set<SourceKey>, now: Date) {
        let present = Set(entries.map(\.id))
        var missing = missingSince.filter { !present.contains($0.key) }
        func start(_ id: Int64) { if missing[id] == nil { missing[id] = now } }
        var unsure = leftUnread.filter { !present.contains($0.key) }
        for (id, key) in before where !present.contains(id) {
            guard let key, key != .putio else { continue }
            if readInFull.contains(key) { start(id) } else { unsure[id] = key }
        }
        for (id, key) in unsure where readInFull.contains(key) {
            start(id)
            unsure[id] = nil
        }
        for id in Set(positions.keys).union(hiddenCards.keys) where goneFiles.contains(id) && !present.contains(id) { start(id) }
        // Remembered while the profile holds something of the file, else a while past when it would have gone.
        missing = missing.filter { id, since in
            positions[id] != nil || hiddenCards[id] != nil || now.timeIntervalSince(since) < 3 * Self.forgetMissingAfter
        }
        if missing != missingSince { missingSince = missing }
        unsure = unsure.filter { positions[$0.key] != nil || hiddenCards[$0.key] != nil }
        if unsure != leftUnread { leftUnread = unsure }
    }

    /// put.io files the profile holds something of (a position, a removed card) that aren't in the library: put.io is
    /// asked about each (`file(id:)`), at most `goneChecksPerUpdate` an update and each once a day (this session),
    /// those with no clock yet first, then those closest to being dropped. Not there (404): gone (`goneFiles`), its
    /// clock starts. There (outside the library's folders, back from the trash): any clock stops. No answer in
    /// `timeout`, or another error: nothing changes. Returns whether anything did.
    func confirmGone(now: Date, timeout: Duration = positionTimeout) async -> Bool {
        guard let putio = putioService else { return false }
        let present = Set(entries.map(\.id))
        let due = Set(positions.keys).union(hiddenCards.keys).filter { id in
            guard SourceID.isPutio(id), !present.contains(id) else { return false }
            guard let checked = goneCheckedAt[id] else { return true }
            return abs(now.timeIntervalSince(checked)) >= 86_400
        }
        let asked = due.sorted { a, b in
            switch (missingSince[a], missingSince[b]) {
            case (nil, nil): return a < b
            case (nil, _): return true
            case (_, nil): return false
            case let (x?, y?): return x != y ? x < y : a < b
            }
        }.prefix(Self.goneChecksPerUpdate)
        guard !asked.isEmpty else { return false }
        let account = generation
        enum Answer: Sendable { case gone, there, unknown }
        let answers = await withTaskGroup(of: (Int64, Answer).self) { group -> [Int64: Answer] in
            for id in asked {
                group.addTask {
                    do {
                        _ = try await Self.withTimeout(timeout) { try await putio.file(id: id) }
                        return (id, .there)
                    } catch AppError.http(_, status: 404) {
                        return (id, .gone)
                    } catch {
                        return (id, .unknown)
                    }
                }
            }
            var answers: [Int64: Answer] = [:]
            for await (id, answer) in group { answers[id] = answer }
            return answers
        }
        // Signed out (or another account) meanwhile: these answers aren't about its files.
        guard account == generation else { return false }
        var missing = missingSince
        var gone = goneFiles
        for (id, answer) in answers {
            switch answer {
            case .gone:
                gone.insert(id)
                if missing[id] == nil { missing[id] = now }
            case .there:
                gone.remove(id)
                missing[id] = nil
            case .unknown:
                continue
            }
            goneCheckedAt[id] = now
        }
        guard missing != missingSince || gone != goneFiles else { return false }
        missingSince = missing
        goneFiles = gone
        return true
    }

    /// Files missing from the library for `forgetMissingAfter` or longer (and not back since).
    public func longGone(now: Date) -> Set<Int64> {
        guard !missingSince.isEmpty else { return [] }
        let present = Set(entries.map(\.id))
        return Set(missingSince.filter { now.timeIntervalSince($0.value) >= Self.forgetMissingAfter && !present.contains($0.key) }.keys)
    }

    /// Drops positions and removed cards of files long gone (`longGone`), never a position put.io wasn't sent yet;
    /// and unwatched title marks past `TitleMarks.keepUnwatched`. Watched marks stay.
    func pruneLongGone(now: Date) {
        let gone = longGone(now: now)
        if !gone.isEmpty {
            let keptPositions = positions.filter { !gone.contains($0.key) || $0.value.pending }
            if keptPositions.count != positions.count { positions = keptPositions }
            let keptCards = hiddenCards.filter { !gone.contains($0.key) }
            if keptCards.count != hiddenCards.count { hiddenCards = keptCards }
        }
        let marks = TitleMarks.pruned(titleMarks, now: now)
        if marks.count != titleMarks.count { titleMarks = marks }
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
            if merged != positions[file.id] { setPosition(file.id, merged) }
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
            // Watched only by the server's say-so until now, and no longer (un-marked there, or played again): the
            // title's mark goes too, as of the read (the server doesn't date it).
            if playedOnlyOnServer(id), !progress.played || progress.seconds > 0 {
                noteTitleMark(TitleMark(watched: false, at: ProfileFile.rounded(progress.lastPlayedAt ?? readAt)), fileID: id)
            }
            if progress.played, progress.seconds == 0 { sourcePlayed.insert(id) } else { sourcePlayed.remove(id) }
            let current = positions[id]
            if progress.seconds > 0 {
                let watchedAt = progress.lastPlayedAt ?? (firstRead ? nil : readAt)
                let incoming = WatchProgress(seconds: progress.seconds, at: progress.lastPlayedAt ?? readAt, source: .putio,
                                             watchedAt: watchedAt)
                let merged = WatchProgress.merged(current, incoming)
                if merged != current { setPosition(id, merged) }
            } else if progress.played {
                // A position saved here after the read began is newer.
                guard let current, !current.isWatched, current.at < readAt else { continue }
                setPosition(id, WatchProgress(seconds: 0, at: readAt, source: .putio,
                                              watchedAt: WatchProgress.latest(current.watchedAt, progress.lastPlayedAt),
                                              finishedAt: readAt))
            } else {
                guard let current, !current.isWatched, current.seconds > 0, let played = progress.lastPlayedAt,
                      current.at < played else { continue }
                setPosition(id, WatchProgress(seconds: 0, at: played, source: .putio, watchedAt: current.watchedAt))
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
            if merged != positions[id] { setPosition(id, merged) }
        }
        Task { await persist() }
    }

    /// Plays from the user's other Apple devices (`WatchLog`): newer positions win, and a file this library doesn't
    /// have shows from what the log knows about it until the next update. A file gone long ago (`longGone`) stays out:
    /// its position was dropped, and a play of it the log still keeps doesn't bring it back.
    public func noteOtherDevices(_ log: [WatchLogEntry], now: Date = Date()) {
        guard !log.isEmpty else { return }
        let gone = longGone(now: now)
        for item in log where !gone.contains(item.fileID) {
            // "Mark as Unwatched" on another device: its title's mark, and every copy here watched or started before.
            if item.isMarkedUnwatched {
                followUnwatched(key: TitleMarks.key(item.entry.match), fileID: item.fileID, at: item.at)
                continue
            }
            let incoming = WatchProgress(seconds: item.seconds, at: item.at, source: .otherDevice, watchedAt: item.at,
                                         finishedAt: item.isWatched ? item.at : nil)
            let merged = WatchProgress.merged(positions[item.fileID], incoming)
            // A watched episode too: its show's next one is up next. Only put.io's files: another source's item (from
            // an older build's log) can't be played from the log, so it's never added as a card of its own. Added
            // before the position is set, so the play marks its title.
            if SourceID.isPutio(item.fileID), merged.seconds >= 30 || merged.isWatched, !goneFiles.contains(item.fileID),
               !entries.contains(where: { $0.id == item.fileID }) {
                notePlayed(item.entry)
            }
            if merged != positions[item.fileID] { setPosition(item.fileID, merged, play: true, title: item.entry.match) }
            if let duration = item.duration, duration > 0, durations[item.fileID] == nil { durations[item.fileID] = duration }
        }
        // Plays from before marks, and of files gone since.
        recordTitleMarks(fromLog: log)
        Task { await persist() }
    }

    /// Positions, removed cards and title marks the applied profile's file brought from another device
    /// (`AppModel.refreshProfiles`): per file the newer position wins (one played here just now is newer), as for
    /// another device's plays; per title the newer mark. Files gone from here long ago (`longGone`) stay out.
    public func noteProfileCopy(positions incoming: [Int64: WatchProgress], hiddenCards cards: [Int64: Int],
                                titles: [String: TitleMark] = [:], now: Date = Date()) {
        let gone = longGone(now: now)
        for (id, position) in incoming where !gone.contains(id) {
            var position = position
            position.source = .otherDevice
            position.pending = false
            // "Mark as Unwatched" on another device: a cleared position with its title's unwatched mark of the same
            // moment (a plain 0, put.io's say, comes with no such mark and leaves a watched copy watched).
            if let key = TitleMarks.key(entries.first(where: { $0.id == id })?.match), position.seconds == 0,
               position.finishedAt == nil, let mark = titles[key] ?? titleMarks[key], !mark.watched, mark.at == position.at {
                followUnwatched(key: key, fileID: id, at: position.at)
                continue
            }
            let merged = WatchProgress.merged(positions[id], position)
            if merged != positions[id] { setPosition(id, merged) }
        }
        for (id, mark) in cards where hiddenCards[id] != mark && !gone.contains(id) { hiddenCards[id] = mark }
        let marks = titleMarks.merging(titles, uniquingKeysWith: TitleMarks.newer)
        if marks != titleMarks { titleMarks = marks }
        if !incoming.isEmpty || !cards.isEmpty || !titles.isEmpty { Task { await persist() } }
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
        // The file's own state: it's put.io's position for this file that's asked about.
        let started = entries.filter { resumeSeconds(for: $0) >= 30 || isFileWatched($0) }.sorted { a, b in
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
