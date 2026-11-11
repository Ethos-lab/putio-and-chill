import Foundation

/// One play's credits state, for both players (iPhone, iPad and Mac; Apple TV): what's known about where the credits
/// start (the server's marker once it answers, this show's learned timing), the short hold while the server is asked,
/// and the one lesson the play may teach. Each player keeps only where it is, the video's chapters and the show id.
@MainActor
public final class CreditsTracker {
    /// The longest the Next Episode offer waits for the server's marker.
    static let markerWait = Duration.seconds(5)

    private let now: @MainActor () -> ContinuousClock.Instant
    private var hints = CreditsHints()
    /// The server's marker is being asked for: until it answers (5 s at most, from the first tick with a running time)
    /// a guess offers nothing, so resuming near the end doesn't show the next episode at the estimate first.
    private var asking = false
    /// When the hold ends: set at the first tick with a running time (a slow transcode may take longer than 5 s to be
    /// ready, and the hold mustn't run out before playback has started).
    private var askedUntil: ContinuousClock.Instant?
    private var markerTask: Task<Void, Never>?
    private var cancelled = false
    /// Watch Credits was chosen during this play: it teaches nothing about where the credits start.
    private var choseWatchCredits = false
    /// This play's lesson is done (Next Episode was pressed, or the player closed).
    private var learned = false
    private var last: (duration: Double, hints: CreditsHints, start: CreditsStart?)?
    /// How often the start was worked out (not taken from `last`), for tests.
    private(set) var resolutions = 0

    public init(now: @escaping @MainActor () -> ContinuousClock.Instant = { ContinuousClock.now }) {
        self.now = now
    }

    /// The learned timing at once; the server's marker when it answers (playback doesn't wait for it). Only a source
    /// that can have a marker (Plex, Jellyfin) is asked, and only then is the offer held; put.io never is.
    /// `demoStart` (`-demoCreditsAt`) stands in for the marker.
    public func start(source: (any MediaSource)?, entry: LibraryEntry, learned: Double?, isEpisode: Bool, demoStart: Double?) {
        hints = CreditsHints(learnedLength: isEpisode ? learned : nil, isEpisode: isEpisode)
        if let demoStart {
            hints.serverStart = demoStart
            return
        }
        guard let source, source.canHaveCreditsMarker else { return }
        asking = true
        markerTask = Task { [weak self] in
            let start = await source.creditsStart(for: entry)
            guard let self, !self.cancelled, !Task.isCancelled else { return }
            self.hints.serverStart = start
            self.asking = false
        }
    }

    /// Still waiting for the server's marker: until playback has a running time, then 5 s at most.
    public var isHolding: Bool {
        guard asking else { return false }
        guard let askedUntil else { return true }
        return now() < askedUntil
    }

    /// Whether the credits have started at `position`: at the start, unless the server is still being asked.
    public func inCredits(position: Double, start: CreditsStart) -> Bool {
        position >= start.seconds && !isHolding
    }

    /// Where the credits start now: the server's marker, the video's chapters, learned timing or an estimate. Worked out
    /// again only when the running time, the chapters or the marker change.
    public func resolve(duration: Double, chapters: [ChapterMark]) -> CreditsStart? {
        // The first tick with a running time: the 5 s hold starts now.
        if asking, askedUntil == nil, duration.isFinite, duration > 0 { askedUntil = now() + Self.markerWait }
        var hints = hints
        hints.chapters = chapters
        if let last, last.duration == duration, last.hints == hints { return last.start }
        let start = Credits.start(duration: duration, hints: hints)
        resolutions += 1
        last = (duration, hints, start)
        return start
    }

    public func watchCreditsChosen() { choseWatchCredits = true }

    /// The position to record as "this show's credits start here" (`CreditsLearning.sample`), or nil. Once per play: a
    /// Next press, then the close, records one sample at most, and a press in the credits (Next Episode, or Apple TV's
    /// Get Next Episode, whose download may finish well into them) makes the close teach nothing.
    public func learn(position: Double, duration: Double, chapters: [ChapterMark], playStartedAt: Double,
                      pressedNext: Bool) -> Double? {
        guard !learned else { return nil }
        learned = true
        return CreditsLearning.sample(position: position, duration: duration, playStartedAt: playStartedAt,
                                      credits: resolve(duration: duration, chapters: chapters), pressedNext: pressedNext,
                                      choseWatchCredits: choseWatchCredits, isEpisode: hints.isEpisode)
    }

    /// The player closed: a marker answering later changes nothing.
    public func cancel() {
        cancelled = true
        markerTask?.cancel()
        asking = false
    }

    /// Waits for the marker request to finish (tests).
    func markerSettled() async { await markerTask?.value }
}
