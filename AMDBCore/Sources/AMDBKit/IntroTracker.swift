import AMDBCore
import Foundation
import Observation

/// One play's intro state, for every player (iPhone, iPad and Mac; Apple TV, both players): where the episode's intro
/// is (the server's marker, the video's chapters, then TheIntroDB, cached on this device), when Skip Intro shows, and
/// the once-per-play automatic skip. Only TV episodes matched to a show (TMDB id, season, episode) are looked up;
/// movies never are. Each player keeps only where it is and the video's chapters.
@Observable @MainActor
public final class IntroTracker {
    /// The intro, once found (nothing shows until then).
    public private(set) var range: IntroRange?

    /// Skip Intro shows until this close to the intro's end.
    static let offerEndMargin = 2.0
    /// The automatic skip happens only until this close to the intro's end.
    static let autoSkipEndMargin = 5.0

    @ObservationIgnored private let introTimes: any IntroTimesService
    @ObservationIgnored private let cache: IntroCache
    @ObservationIgnored private let now: @MainActor () -> Date

    @ObservationIgnored private var episode: (show: Int, season: Int, episode: Int)?
    @ObservationIgnored private var duration: Double?
    @ObservationIgnored private var chapters: [ChapterMark] = []
    @ObservationIgnored private var server: ClosedRange<Double>?
    @ObservationIgnored private var database: ClosedRange<Double>?
    /// The server has answered (or there was none to ask): only then is TheIntroDB asked, if nothing better is known.
    @ObservationIgnored private var serverSettled = false
    @ObservationIgnored private var askedDatabase = false
    @ObservationIgnored private var serverTask: Task<Void, Never>?
    @ObservationIgnored private var databaseTask: Task<Void, Never>?
    @ObservationIgnored private var cancelled = false
    @ObservationIgnored private var resolved: (duration: Double, chapters: [ChapterMark])?
    /// The automatic skip happened (or the chance for it passed): once per play.
    @ObservationIgnored private var autoSkipDone = false
    /// Skipped (by the viewer or automatically): nothing is offered until playback has left the intro, so the button
    /// doesn't flash while the seek lands. Going back into the intro afterwards offers it again.
    @ObservationIgnored private var holding = false
    /// How often the range was worked out (not taken from the last time), for tests.
    @ObservationIgnored private(set) var resolutions = 0

    public init(introTimes: any IntroTimesService, cache: IntroCache, now: @escaping @MainActor () -> Date = { Date() }) {
        self.introTimes = introTimes
        self.cache = cache
        self.now = now
    }

    /// With the app's TheIntroDB client and cache.
    public convenience init(app: AppModel) {
        self.init(introTimes: app.introTimes, cache: app.introCache)
    }

    /// Starts looking up the episode's intro: the server's marker (`source`), then the chapters (given later through
    /// `resolve`), then TheIntroDB. A movie, or an episode without its show's TMDB id, season and episode, is never
    /// looked up. `demo` (`-demoIntro`) stands in for the server's marker.
    public func start(source: (any MediaSource)?, entry: LibraryEntry, showTMDBID: Int?, season: Int?, episode: Int?,
                      duration: Double?, demo: ClosedRange<Double>? = nil) {
        guard let showTMDBID, let season, let episode else { return }
        self.episode = (showTMDBID, season, episode)
        if let duration, duration.isFinite, duration > 0 { self.duration = duration }
        if let demo {
            server = demo
            serverSettled = true
            recompute()
            return
        }
        guard let source else {
            serverSettled = true
            recompute()
            return
        }
        serverTask = Task { [weak self] in
            let range = await source.introRange(for: entry)
            guard let self, !self.cancelled, !Task.isCancelled else { return }
            self.server = range
            self.serverSettled = true
            self.recompute()
        }
    }

    /// The running time and the video's chapters (call on each tick): worked out again only when they change.
    public func resolve(duration: Double, chapters: [ChapterMark]) {
        guard episode != nil else { return }
        if let resolved, resolved.duration == duration, resolved.chapters == chapters { return }
        resolved = (duration, chapters)
        if duration.isFinite, duration > 0 { self.duration = duration }
        self.chapters = chapters
        recompute()
    }

    /// What the player should do at this position (call every tick): Skip Intro shows from the intro's start until 2 s
    /// before its end; with `autoSkip`, the first time playback is inside the intro (until 5 s before its end) it skips
    /// once per play, and going back into the intro afterwards offers the button instead.
    public func update(position: Double, autoSkip: Bool) -> IntroAction {
        guard let range, position.isFinite else { return .none }
        guard position >= range.start, position < range.end - Self.offerEndMargin else {
            holding = false
            return .none
        }
        if holding { return .none }
        if autoSkip, !autoSkipDone {
            autoSkipDone = true
            if position < range.end - Self.autoSkipEndMargin {
                holding = true
                return .autoSkip(to: range.end)
            }
        }
        return .offer
    }

    /// The viewer pressed Skip Intro (the player seeks to `range.end`).
    public func skipped() {
        holding = true
    }

    /// The player closed: an answer arriving later changes nothing.
    public func cancel() {
        cancelled = true
        serverTask?.cancel()
        databaseTask?.cancel()
    }

    private func recompute() {
        resolutions += 1
        let found = Intro.range(server: server, chapters: chapters, database: database, duration: duration ?? 0)
        if found != range { range = found }
        if found == nil, serverSettled { askDatabase() }
    }

    /// TheIntroDB, once per play: the cache first; a found range or "none" is kept, a failure isn't.
    private func askDatabase() {
        guard !askedDatabase, !cancelled, let episode else { return }
        askedDatabase = true
        let key = IntroCache.key(showTMDBID: episode.show, season: episode.season, episode: episode.episode)
        let durationMs = duration.map { Int(($0 * 1000).rounded()) }
        let (introTimes, cache, now) = (introTimes, cache, now)
        databaseTask = Task { [weak self] in
            let range: ClosedRange<Double>?
            if let cached = await cache.fresh(key, now: now()) {
                range = cached.range
            } else {
                do {
                    range = try await introTimes.introRange(showTMDBID: episode.show, season: episode.season,
                                                            episode: episode.episode, durationMs: durationMs)
                } catch {
                    return
                }
                await cache.store(range.map { .found(start: $0.lowerBound, end: $0.upperBound) } ?? .none, for: key, now: now())
            }
            guard let self, !self.cancelled, !Task.isCancelled else { return }
            self.database = range
            self.recompute()
        }
    }

    /// Waits for the lookups to finish (tests).
    func settled() async {
        await serverTask?.value
        await databaseTask?.value
    }
}
