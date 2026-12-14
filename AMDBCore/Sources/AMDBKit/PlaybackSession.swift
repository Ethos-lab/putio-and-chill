import AMDBCore
import Foundation

/// Bridges the player to the entry's source: periodic saves, and watched once the video is (`Watched`). Each save is
/// noted in the library first (stamped, so the newest position wins everywhere), then reported to the source. For
/// put.io that's its `start_from` (a reset once watched); a save put.io didn't get stays pending in the library and is
/// sent at the next chance. Another source (Jellyfin) hears the whole playback: started, progress every `saveEvery`
/// seconds and at every pause or resume, played once past the watched point, stopped when the player closes.
@MainActor
public final class PlaybackSession {
    public let fileID: Int64
    public let resumeFrom: Int
    /// Where positions go.
    public let source: any MediaSource
    /// put.io, when that's the source: positions are sent with retries and kept pending until put.io has them.
    private let putio: PutioSource?
    private weak var library: LibraryIndex?
    private let store: LocalStore?
    private let saveEvery: Int
    private var lastSaved: Int
    /// What's playing, so a file the library doesn't have yet shows in Continue Watching as soon as it's started.
    private let entry: LibraryEntry?
    /// The list of recent plays shared with the user's other Apple devices.
    private weak var watchLog: WatchLogSync?
    /// Wait before the one retry of a save put.io didn't take.
    private let retryDelay: Duration
    /// The source was already told the video is played (once per playback, however many saves follow).
    private var reportedPlayed = false
    /// The source (not put.io) was told playback started; and that it stopped.
    private var reportedStarted = false
    private var reportedStopped = false
    /// The end was already told to the other devices (a tick past 95% does it once).
    private var loggedEnd = false
    /// When the newest save happened: an older one doesn't retry over it.
    private var latestSave: Date?
    /// Where the credits start, when the server, the video's chapters or learned timing say (never the estimate):
    /// reaching it counts as watched. Set by the player once known.
    public var creditsStart: Double?
    /// The user moved on (Next Episode, its countdown): watched wherever playback stopped.
    private var markedWatched = false
    /// A save in this play found the video watched (`RatingAsk.reachedWatched`): seeking back afterwards doesn't undo it.
    public private(set) var reachedWatched = false
    /// This play already took the file off the finished list (done once, not at every save).
    private var unfinished = false
    /// The active profile is the main one: positions go to put.io or the source. Another profile's stay here.
    private let sharesWatchState: Bool
    /// The built-in Guest is watching: the position is noted in the library for this session only (Resume), and
    /// nothing else is kept or sent (no play log, no finished list for auto-clean, nothing to put.io or a server).
    private let recordsNothing: Bool

    /// A put.io file.
    public convenience init(fileID: Int64, resumeFrom: Int, putio: any PutioService, library: LibraryIndex?,
                            store: LocalStore? = nil, saveEvery: Int = 10, entry: LibraryEntry? = nil,
                            watchLog: WatchLogSync? = nil, retryDelay: Duration = .seconds(1), sharesWatchState: Bool = true,
                            recordsNothing: Bool = false) {
        self.init(fileID: fileID, resumeFrom: resumeFrom, source: PutioSource(putio: putio), optionalEntry: entry, library: library, store: store,
                  saveEvery: saveEvery, watchLog: watchLog, retryDelay: retryDelay, sharesWatchState: sharesWatchState,
                  recordsNothing: recordsNothing)
    }

    /// An entry of any source (`entry` is what's reported to a source other than put.io).
    public convenience init(fileID: Int64, resumeFrom: Int, source: any MediaSource, entry: LibraryEntry,
                            library: LibraryIndex?, store: LocalStore? = nil, saveEvery: Int = 10,
                            watchLog: WatchLogSync? = nil, retryDelay: Duration = .seconds(1), sharesWatchState: Bool = true,
                            recordsNothing: Bool = false) {
        self.init(fileID: fileID, resumeFrom: resumeFrom, source: source, optionalEntry: entry, library: library,
                  store: store, saveEvery: saveEvery, watchLog: watchLog, retryDelay: retryDelay,
                  sharesWatchState: sharesWatchState, recordsNothing: recordsNothing)
    }

    private init(fileID: Int64, resumeFrom: Int, source: any MediaSource, optionalEntry entry: LibraryEntry?,
                 library: LibraryIndex?, store: LocalStore?, saveEvery: Int, watchLog: WatchLogSync?,
                 retryDelay: Duration, sharesWatchState: Bool, recordsNothing: Bool) {
        self.entry = entry
        self.fileID = fileID
        self.resumeFrom = resumeFrom
        self.source = source
        self.putio = source as? PutioSource
        self.library = library
        self.store = store
        self.saveEvery = saveEvery
        self.lastSaved = resumeFrom
        self.watchLog = watchLog
        self.retryDelay = retryDelay
        // Guest's plays are never the shared watch state's.
        self.sharesWatchState = sharesWatchState && !recordsNothing
        self.recordsNothing = recordsNothing
    }

    /// Playback actually starts here (a position carried from another copy, or put.io's newer one): saves are
    /// measured from it, not from the request's.
    public func startedAt(_ seconds: Int) { lastSaved = seconds }

    public var shouldOfferResume: Bool { resumeFrom > 30 }
    /// Streams without put.io's subtitle tracks: the app shows put.io and OpenSubtitles subtitles itself,
    /// so Apple's player has no second subtitles menu. put.io sessions only (other sources: `source.playback`).
    public var streamURL: URL {
        guard let putio else { preconditionFailure("streamURL is put.io only: other sources play through source.playback") }
        return putio.putio.hlsURL(fileID: fileID, subtitles: false)
    }

    public func tick(seconds: Double, duration: Double) async {
        let position = Int(seconds)
        guard abs(position - lastSaved) >= saveEvery else { return }
        await save(position, duration: duration, checkpoint: false)
    }

    /// Saves the position now, however recently it was saved: playback paused or the player is closing, or the app is
    /// leaving the screen. Also tells the user's other devices (not every tick: that's what put.io is for).
    public func finish(seconds: Double, duration: Double) async {
        await save(Int(seconds), duration: duration, checkpoint: true)
    }

    /// Marks the video watched and saves it: the next episode was asked for (its button, or the countdown ran out).
    public func markWatched(seconds: Double, duration: Double) async {
        markedWatched = true
        await save(Int(seconds.isFinite ? seconds : 0), duration: duration, checkpoint: true)
    }

    /// The video started playing at `seconds`. A source other than put.io hears of it (put.io needs nothing).
    public func begin(seconds: Double) async {
        guard sharesWatchState, putio == nil, let entry, !reportedStarted, !reportedStopped else { return }
        reportedStarted = true
        await source.report(.started(seconds: Int(seconds.isFinite ? max(seconds, 0) : 0)), for: entry)
    }

    /// Playing again after a pause: a source other than put.io hears it isn't paused anymore (saved like a tick).
    public func resumed(seconds: Double, duration: Double) async {
        // put.io: the next tick saves it, as before. Another profile: nothing to tell the source.
        guard sharesWatchState, putio == nil, seconds.isFinite, seconds > 0 else { return }
        await save(Int(seconds), duration: duration, checkpoint: false)
    }

    /// The player is closing: the position is saved as at a pause, and a source other than put.io hears playback
    /// stopped (put.io: the same as `finish`).
    public func close(seconds: Double, duration: Double) async {
        await save(Int(seconds.isFinite ? max(seconds, 0) : 0), duration: duration, checkpoint: true, closing: true)
    }

    private func save(_ position: Int, duration: Double, checkpoint: Bool, closing: Bool = false) async {
        lastSaved = position
        let watchedToEnd = markedWatched || Watched.isReached(position: Double(position), duration: duration, creditsStart: creditsStart)
        if watchedToEnd { reachedWatched = true }
        // Opening a watched video for a few seconds doesn't un-mark it (`Watched.rewatchSeconds`), here or in put.io.
        if !watchedToEnd, position < Watched.rewatchSeconds, library?.isWatched(fileID: fileID) == true {
            // Another source still hears playback ended (without a position: it stays watched there too).
            if closing, putio == nil, let entry { await stop(at: 0, entry: entry) }
            return
        }
        let value = watchedToEnd ? 0 : position
        let at = Date()
        latestSave = at
        if duration.isFinite, duration > 0 { library?.noteDuration(fileID: fileID, seconds: Int(duration)) }
        if let entry, value >= 30 || watchedToEnd { library?.notePlayed(entry) }
        library?.noteProgress(fileID: fileID, seconds: value, now: at, watched: watchedToEnd)
        // Guest: Resume for this session (above), nothing more.
        guard !recordsNothing else { return }
        if let store {
            let id = fileID
            if watchedToEnd {
                await store.update { state in
                    if !state.finished.contains(where: { $0.fileID == id }) { state.finished.append(FinishedFile(fileID: id, at: Date())) }
                }
            } else if value >= Watched.rewatchSeconds, !unfinished {
                // Being watched again: no longer a finished movie that auto-clean may delete from under the user.
                unfinished = true
                await store.update { state in state.finished.removeAll { $0.fileID == id } }
            }
        }
        // The shared play log is put.io's (its ids are the same on every device); another source (a Jellyfin server)
        // keeps every client's watch state itself, and its items' ids mean nothing to a device without that server.
        if putio != nil, checkpoint || (watchedToEnd && !loggedEnd) {
            loggedEnd = watchedToEnd
            watchLog?.record(logEntry(seconds: value, duration: duration, at: at, watched: watchedToEnd))
        }
        // put.io and the other servers keep one watch state per account, the main profile's: another profile's
        // position stays here (nothing is sent, retried or left pending).
        guard sharesWatchState else { return }
        guard putio != nil else {
            // Another source takes the report itself (it never fails playback); nothing waits to be sent.
            guard let entry, !reportedStopped else { return }
            // Started first, whatever happens first (a pause before the player said it was ready, say).
            if !reportedStarted {
                reportedStarted = true
                await source.report(.started(seconds: resumeFrom), for: entry)
            }
            if watchedToEnd, !reportedPlayed {
                reportedPlayed = true
                await source.report(.played, for: entry)
            }
            if closing {
                await stop(at: value, entry: entry)
            } else if !watchedToEnd, !reportedStopped {
                await source.report(.progress(seconds: value, paused: checkpoint), for: entry)
            }
            return
        }
        if await send(value, savedAt: at) {
            library?.markSent(fileID: fileID, at: at)
            // put.io is reachable again: anything an earlier save couldn't send goes now.
            if let library, !library.pendingPositions.isEmpty { await library.sendPending() }
        }
    }

    /// Tells another source playback stopped at `seconds` (0 once watched: the source keeps it watched), once.
    private func stop(at seconds: Int, entry: LibraryEntry) async {
        guard reportedStarted, !reportedStopped else { return }
        reportedStopped = true
        await source.report(.stopped(seconds: seconds), for: entry)
    }

    /// Sends the position to put.io, once more after `retryDelay` if that fails (unless a newer save came meanwhile:
    /// it would be overwritten with this older one). Returns whether put.io has it.
    private func send(_ value: Int, savedAt: Date) async -> Bool {
        guard let putio else { return false }
        for attempt in 0..<2 {
            if attempt > 0, latestSave != savedAt { return false }
            do {
                try await putio.send(value, fileID: fileID)
                return true
            } catch {
                if attempt == 0 { try? await Task.sleep(for: retryDelay) }
            }
        }
        return false
    }

    private func logEntry(seconds: Int, duration: Double, at: Date, watched: Bool) -> WatchLogEntry {
        let match = entry?.match
        return WatchLogEntry(fileID: fileID, name: entry?.file.name, tmdbID: match?.tmdbID, kind: match?.mediaType,
                             season: match?.season, episode: match?.episode, title: match?.title,
                             posterPath: match?.posterPath, seconds: seconds,
                             duration: duration.isFinite && duration > 0 ? Int(duration) : nil, at: at,
                             watched: watched ? true : nil)
    }
}
