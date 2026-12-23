import AMDBCore
import AMDBKit
import AVKit
import SwiftUI

/// Apple's TV player with one Subtitles button of ours (like the iPhone app): put.io's subtitles and OpenSubtitles,
/// timing, and style, all drawn over the video in the chosen style. Apple's own Subtitles button is hidden (its Audio
/// button stays); captions inside the video stream, if any, are in our menu too. Progress syncs to put.io.
/// A video Apple's player can't play goes to the built-in player (TVBuiltInPlayerController) instead, with the same
/// menus, subtitles, Next Episode and progress sync.
struct TVPlayerView: UIViewControllerRepresentable {
    let request: TVPlayRequest
    @Environment(AppModel.self) private var app
    @Environment(TVRouter.self) private var router

    func makeCoordinator() -> TVPlaybackCoordinator {
        let coordinator = TVPlaybackCoordinator(request: request, app: app)
        coordinator.onNext = { [router] next in router.play(next, from: 0) }
        coordinator.onNextTransfer = { [router] transfer in router.playTransfer(transfer) }
        coordinator.onDetails = { [router] item in
            router.player = nil
            router.showTitle(item)
        }
        coordinator.onChooseVersion = { [router] request in
            router.player = nil
            router.open(.versions(request))
        }
        coordinator.onClose = { [router] in router.player = nil }
        // Another video replaced this one (a Top Shelf play while it was open): its close is the next one starting.
        coordinator.isReplaced = { [router, request] in router.player.map { $0.id != request.id } ?? false }
        // "How was it?": shown once the player's cover has gone (TVRootView).
        coordinator.onAskRating = { [router] prompt in router.ratingWaiting = prompt }
        return coordinator
    }

    func makeUIViewController(context: Context) -> TVPlayerHostController {
        context.coordinator.makeController()
    }

    func updateUIViewController(_ controller: TVPlayerHostController, context: Context) {}

    static func dismantleUIViewController(_ controller: TVPlayerHostController, coordinator: TVPlaybackCoordinator) {
        coordinator.finish()
    }
}

@Observable @MainActor
final class TVSubtitleLine {
    var text: String?
    var style = SubtitleStyle.standard
}

@MainActor
final class TVPlaybackCoordinator: TVLinkPlayer {
    private let request: TVPlayRequest
    private let app: AppModel
    private let session: PlaybackSession?
    private let finder: SubtitleFinder
    private let line = TVSubtitleLine()
    private let player: AVPlayer
    private let host = TVPlayerHostController()
    /// Apple's player, kept while the built-in player has the screen (the host drops it as a child then), so it can
    /// take the screen back with its picture and the "Converting…" card; released when the player closes.
    private var controller: AVPlayerViewController?
    /// The built-in player, while it plays this video (nil: Apple's player).
    private var builtIn: PlayerEngine?
    private let builtInChrome = TVBuiltInChrome()
    private var builtInTicker: Task<Void, Never>?
    /// Which player to try next when one fails (put.io's videos).
    private let plan: PlaybackPlan?
    /// Another source's video (a Jellyfin server's): where it streams from, and what plays it now.
    private let source: (any MediaSource)?
    private var sourceStep: SourceStep?
    /// The source heard playback started; paused since (the next play is a resume).
    private var begun = false
    private var paused = false
    private var routingTask: Task<Void, Never>?
    private var endHandled = false
    private var timeObserver: Any?
    private var finished = false
    /// Set once playback is at the starting point (after the seek to the resume position): before that the player
    /// reports 0, which must never be saved over where the user stopped last time.
    private var atStart = false
    private var endObserver: NSObjectProtocol?
    private var pauseObservation: NSKeyValueObservation?
    /// Where playback starts: the request's position, or put.io's newer one (looked up before playing).
    private var startSeconds = 0
    private var resignObserver: NSObjectProtocol?
    private var selectionObserver: NSObjectProtocol?
    private var sleepTimer: SleepTimer?
    private var lastSleepMinute = -1
    /// The sleep timer paused playback: the pause isn't the end of the episode, and the next episode waits for the
    /// user (Play Next by hand, no countdown) rather than starting by itself. Cleared once playback goes on.
    private var stoppedBySleepTimer = false
    /// The episode after this one (from TMDB, wherever playback started): offered when the credits start.
    private var nextUp: NextUp?
    private var creditsDismissed = false
    /// Where the credits start (the server's marker, learned timing; the video's chapters come from whichever player
    /// plays it, at each tick), the hold while the server is asked, and what this play teaches.
    private let creditsTracker = CreditsTracker()
    /// Apple's player's chapters (a file's; an HLS stream has none), and the task reading them.
    private var appleChapters: [ChapterMark] = []
    private var appleChaptersTask: Task<Void, Never>?
    /// Where the intro is (the server's marker, the video's chapters, TheIntroDB), when Skip Intro shows, and the
    /// once-per-play automatic skip. Looked up once a player is ready (`updateIntro`).
    private let introTracker: IntroTracker
    private var introLookedUp = false
    private var introNoticeTask: Task<Void, Never>?
    /// Skip Intro is up as Apple's player's contextual action (set only when it changes, not on every tick).
    private var appleSkipIntroShown = false
    /// Where this play started, for learning: a resume-and-close teaches nothing.
    private var playStartedAt = 0.0
    private var countdownStarted: Date?
    private var shownActions: [String] = []
    private var gettingStatus: String?
    /// How far the next episode's download is (0…1), while it's being fetched.
    private var gettingProgress: Double?
    private var gettingTask: Task<Void, Never>?
    private var gettingFailed = false
    /// Why getting the next episode failed, shown at the top of Choose Version.
    private var gettingNote: String?
    /// Captions inside the video stream itself (e.g. closed captions), offered in our menu; and the one picked there.
    private var streamGroup: AVMediaSelectionGroup?
    private var streamPick: AVMediaSelectionOption?
    var onNext: ((LibraryEntry) -> Void)?
    var onNextTransfer: ((TrackedTransfer) -> Void)?
    var onChooseVersion: ((TVVersionsRequest) -> Void)?
    var onDetails: ((CatalogItem) -> Void)?
    var onClose: (() -> Void)?
    /// "How was it?" about this title (or the one finished before it), once this player has closed.
    var onAskRating: ((TVRatingPrompt) -> Void)?
    /// Whether another video has taken this player's place (it closes because that one starts): nothing is asked then,
    /// as iOS's `end()`; a title finished here is held by the `RatingAsk.onClose` rules.
    var isReplaced: (() -> Bool)?

    /// A title watched to its end by a player that closed because the next episode was starting (autoplay, Next
    /// Episode, Get Next, a version of it): the next player's close asks about it if that player finishes nothing
    /// itself (`RatingAsk.onClose`). When the next one doesn't start after all, it's asked about then (`askHeld`).
    private static var heldForRating = RatingHold<TVRatingPrompt>()
    /// The file was watched before this play (`RatingAsk.reachedWatched`: closing it again in its credits asks nothing).
    private let watchedBefore: Bool
    /// The player closes because the next episode starts (Next Episode, its countdown, Get Next, Choose Version): no
    /// "How was it?" now; a title finished here is held for the next player's close.
    private var nextStarting = false
    /// Next Episode or Get Next from the panel (in the credits): this one is watched, wherever it stopped.
    private var movedOnFromCredits = false
    /// A title the player before finished (held while this one started): asked about if this play finishes none.
    private var heldFromBefore: TVRatingPrompt?

    init(request: TVPlayRequest, app: AppModel) {
        self.request = request
        self.app = app
        introTracker = IntroTracker(app: app)
        watchedBefore = app.library.isWatched(fileID: request.entry.id)
        if request.entry.isPutio, let putio = app.putio {
            // With the entry, a file the library doesn't have yet (played from Files, a new transfer) still shows in
            // Continue Watching as soon as it's been watched a little.
            session = PlaybackSession(fileID: request.entry.id, resumeFrom: request.resumeFrom, putio: putio,
                                      library: app.library, store: app.store, entry: request.entry, watchLog: app.watchLog,
                                      sharesWatchState: app.library.followsSharedWatchState, recordsNothing: app.isGuest)
            // Subtitles stay out of the stream: ours draws them, so style and timing apply to all of them.
            player = AVPlayer(url: putio.hlsURL(fileID: request.entry.id, subtitles: false))
            plan = BuiltInPlayer.plan(fileID: request.entry.id, app: app)
            source = nil
        } else if !request.entry.isPutio, let source = app.library.source(for: request.entry) {
            // Another source: its stream is asked for when playback starts (see startFromSource).
            session = PlaybackSession(fileID: request.entry.id, resumeFrom: request.resumeFrom, source: source,
                                      entry: request.entry, library: app.library, store: app.store, watchLog: app.watchLog,
                                      sharesWatchState: app.library.followsSharedWatchState, recordsNothing: app.isGuest)
            player = AVPlayer()
            plan = nil
            self.source = source
        } else {
            session = nil
            player = AVPlayer()
            plan = nil
            source = nil
        }
        finder = app.subtitleFinder(for: request.subtitleContext, fileSize: request.entry.file.size, entry: request.entry)
        line.style = app.settings.subtitleStyle
        if let match = request.entry.match, match.mediaType == .tv, let season = match.season, let episode = match.episode {
            Task { [weak self, app] in
                let next = await NextUpFinder.find(tmdbID: match.tmdbID, season: season, episode: episode, catalog: app.catalog,
                                                   library: app.library)
                self?.nextUp = next
            }
        }
    }

    func makeController() -> TVPlayerHostController {
        // Until it closes, the app's profile doesn't change under it (`finish` → `closeProgress`).
        app.playerOpened(ObjectIdentifier(self))
        // Autoplay: the episode just finished by the player before, if this plays the same show and that was moments
        // ago; any other held title is let go.
        heldFromBefore = Self.heldForRating.take(startingShow: showTMDBID, at: Date())
        let controller = AVPlayerViewController()
        controller.player = player
        // No languages allowed: Apple's Subtitles button goes away (the Audio one stays), so ours is the only one.
        controller.allowedSubtitleOptionLanguages = []
        self.controller = controller
        let overlay = UIHostingController(rootView: TVSubtitleOverlay(line: line))
        overlay.view.backgroundColor = .clear
        overlay.view.isUserInteractionEnabled = false
        if let content = controller.contentOverlayView {
            overlay.view.frame = content.bounds
            overlay.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            content.addSubview(overlay.view)
            controller.addChild(overlay)
            // "Intro skipped" after the automatic skip (Skip Intro itself is the player's contextual action).
            let notice = UIHostingController(rootView: TVIntroBadge(chrome: builtInChrome, showsPill: false)
                .padding(.trailing, 90).padding(.bottom, 80))
            notice.view.backgroundColor = .clear
            notice.view.isUserInteractionEnabled = false
            notice.view.frame = content.bounds
            notice.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            content.addSubview(notice.view)
            controller.addChild(notice)
        }
        let metadata = AVMutableMetadataItem()
        metadata.identifier = .commonIdentifierTitle
        metadata.value = request.title as NSString
        player.currentItem?.externalMetadata = [metadata]
        host.show(controller)
        HouseLights.shared.opened(self)
        TVLinkHost.shared.playing(self)

        builtInChrome.title = request.title
        if let match = request.entry.match, let season = match.season, let episode = match.episode {
            builtInChrome.subtitle = "Season \(season) · Episode \(episode)"
        }
        builtInChrome.onClose = { [weak self] in self?.close() }
        builtInChrome.onSkipIntro = { [weak self] in self?.skipIntro() }
        startCreditsHints()

        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] time in
            MainActor.assumeIsolated {
                guard let self, self.builtIn == nil else { return }
                self.tick(time.seconds)
            }
        }
        // Which player first (Apple's, or the built-in one when put.io's codec info says Apple's can't decode it),
        // and where to start: the request's position, or put.io's newer one (it may have been watched further on
        // another device).
        routingTask = Task { [weak self, app, entry = self.request.entry, exact = self.request.exactStart || self.session == nil] in
            // Another copy of the title watched more recently (switching versions): from where that one was left.
            let fresh = exact ? nil : await app.library.freshResumeSeconds(forTitleOf: entry)
            let id = entry.id
            guard let self, !self.finished else { return }
            let seconds = fresh ?? self.request.resumeFrom
            self.session?.startedAt(seconds)
            self.playStartedAt = Double(seconds)
            if let source = self.source {
                await self.startFromSource(source, at: seconds)
                return
            }
            if !self.request.entry.isPutio {
                // Its server isn't connected (or nothing is): nothing to play.
                self.cantPlay()
                return
            }
            let step = await self.plan?.firstStep() ?? .play(.apple)
            BuiltInPlayer.log.notice("file \(id): first \(String(describing: step)) (TV)")
            if step == .play(.builtIn), await self.switchToBuiltIn(at: Double(seconds)) {
                self.startSeconds = seconds
                self.atStart = true
            } else {
                self.start(at: seconds)
            }
            await self.watchApplesPlayer()
        }
        // Pausing (or reaching the end) saves the position, for put.io and the other devices. Playing again after
        // the sleep timer stopped it lets the next episode count down again.
        pauseObservation = player.observe(\.timeControlStatus, options: [.old, .new]) { [weak self] _, change in
            let paused = change.oldValue != .paused && change.newValue == .paused
            let playing = change.newValue == .playing
            guard paused || playing else { return }
            Task { @MainActor in
                if paused { self?.pausedNow() }
                if playing {
                    self?.resumedAfterSleepTimer()
                    self?.resumedNow()
                }
                if self?.builtIn == nil { self?.reportLights(isPlaying: playing) }
            }
        }
        // put.io's tracks, then the saved pick or the preferred language from Settings.
        Task {
            await finder.restore()
            await loadStreamCaptions()
            await ourSubtitleChanged()
        }
        // Only one subtitle at a time: captions the player turns on by itself are turned off again.
        // Any item (the stream is replaced once a conversion finishes), but only the one playing counts.
        selectionObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.mediaSelectionDidChangeNotification,
                                                                   object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, item === self.player.currentItem else { return }
                self.systemSelectionChanged()
            }
        }
        // Leaving the app (TV or Home button, the app switcher) doesn't close the player, so save the position now.
        // The next episode's countdown starts over when the app comes back: the time away mustn't count, or the
        // first tick back would start the next episode with no countdown seen.
        resignObserver = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.saveProgress()
                self?.resetCountdown()
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification,
                                                             object: nil, queue: .main) { [weak self] note in
            let item = note.object as? AVPlayerItem
            MainActor.assumeIsolated {
                guard let self, item === self.player.currentItem else { return }
                self.playbackEnded()
            }
        }
        rebuildMenus()
        // A video put.io has to convert first (the last resort): a card shows how far, then it plays.
        if let content = controller.contentOverlayView, request.entry.isPutio, app.putio != nil {
            let card = UIHostingController(rootView: TVConversionOverlay(conversions: app.conversions, fileID: request.entry.id))
            card.view.backgroundColor = .clear
            card.view.isUserInteractionEnabled = false
            card.view.frame = content.bounds
            card.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            content.addSubview(card.view)
            controller.addChild(card)
        }
        return host
    }

    // MARK: Which player

    /// Apple's player has up to 20 s to get going (60 s when put.io doesn't say the format needs converting). If it
    /// fails, the next player: the built-in one on the original file, then put.io's conversion, the last resort.
    /// Another source's video: its transcode next.
    private func watchApplesPlayer() async {
        guard plan != nil || source != nil, builtIn == nil else { return }
        for second in 1...60 {
            try? await Task.sleep(for: .seconds(1))
            guard !finished, builtIn == nil else { return }
            if player.currentItem?.status == .readyToPlay, await applesPlayerDecodes() {
                plan?.succeeded(.apple)
                BuiltInPlayer.log.notice("file \(self.request.entry.id): playing with apple (TV)")
                await beginSession()
                return
            }
            let failed = player.currentItem?.status == .failed || (player.currentItem?.status == .readyToPlay)
            let stuck = second == 20 && plan != nil ? await app.conversions.needsConversion(fileID: request.entry.id) : false
            if failed || stuck || second == 60 { break }
        }
        guard !finished else { return }
        if let sourceStep { await sourceFailed(sourceStep) } else { await moveOn(after: .apple) }
    }

    // MARK: Another source

    /// Another source's video: the original file in Apple's player or the built-in one, or the server's transcode
    /// where neither plays it (see `SourceRoute`); whichever the source gives a stream for first.
    private func startFromSource(_ source: any MediaSource, at seconds: Int) async {
        let builtInAvailable = BuiltInPlayer.isAvailable
        var step = SourceRoute.first(applePlays: SourceRoute.applePlays(request.entry.source), canTranscode: source.canTranscode,
                                     preference: app.settings.unsupportedVideoPlayer, builtInAvailable: builtInAvailable,
                                     appleNeedsCredentials: source.applePlayerNeedsCredentials)
        BuiltInPlayer.log.notice("file \(self.request.entry.id): first \(String(describing: step)) from \(source.displayName, privacy: .public) (TV)")
        while let preference = step.preference, !finished {
            if let playback = try? await source.playback(for: request.entry, prefer: preference), !finished {
                step = step.served(as: playback.kind)
                if step == .original(.builtIn) {
                    if showBuiltIn(url: playback.url, refreshURL: playback.refresh, headers: playback.builtInHeaders, at: Double(seconds)) {
                        sourceStep = step
                        startSeconds = seconds
                        atStart = true
                        return
                    }
                } else {
                    sourceStep = step
                    replaceItem(with: playback.url)
                    start(at: seconds)
                    await watchApplesPlayer()
                    return
                }
            }
            step = SourceRoute.after(failed: step, canTranscode: source.canTranscode, builtInAvailable: builtInAvailable)
        }
        if !finished { cantPlay() }
    }

    /// Nothing gives a stream (the server isn't connected, or won't play it): says so, then closes.
    private func cantPlay() {
        guard !finished else { return }
        BuiltInPlayer.log.notice("file \(self.request.entry.id): can't play (TV)")
        let alert = UIAlertController(title: nil, message: "Can't play this right now. Check the server in Settings → Media Servers.",
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in self?.close() })
        Task { [weak self] in
            guard let self else { return }
            // The player's screen may not be up yet.
            for _ in 0..<20 where self.host.viewIfLoaded?.window == nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard !self.finished else { return }
            if self.host.viewIfLoaded?.window != nil { self.host.present(alert, animated: true) } else { self.close() }
        }
    }

    /// The original file didn't play: once more as the server's transcode in Apple's player, or, for a source without
    /// one (WebDAV), Apple's player failing goes to the built-in one; then nothing.
    private func sourceFailed(_ failed: SourceStep) async {
        guard let source, !finished else { return }
        let builtInAvailable = BuiltInPlayer.isAvailable
        let next = SourceRoute.after(failed: failed, canTranscode: source.canTranscode, builtInAvailable: builtInAvailable)
        BuiltInPlayer.log.notice("file \(self.request.entry.id): \(String(describing: failed)) failed, next \(String(describing: next)) (TV)")
        let playback: SourcePlayback? = if let preference = next.preference {
            try? await source.playback(for: request.entry, prefer: preference)
        } else {
            nil
        }
        guard let playback, !finished else {
            sourceStep = .fail
            // The built-in player says so on its own screen; Apple's (its transcode failed too) gets the message.
            if builtIn != nil {
                builtInChrome.message = SourceRoute.failureMessage(canTranscode: source.canTranscode, builtInAvailable: builtInAvailable)
            } else {
                cantPlay()
            }
            return
        }
        let step = next.served(as: playback.kind)
        if step == .original(.builtIn) {
            if showBuiltIn(url: playback.url, refreshURL: playback.refresh, headers: playback.builtInHeaders, at: resumePoint) {
                sourceStep = step
            } else {
                sourceStep = .fail
                cantPlay()
            }
            return
        }
        sourceStep = step == .hls ? .hls : .original(.apple)
        switchToApple(url: playback.url)
        await watchApplesPlayer()
    }

    /// The source hears playback started (once, when a player is ready).
    private func beginSession() async {
        guard let session, !begun else { return }
        begun = true
        await session.begin(seconds: resumePoint)
    }

    /// "Ready to play" can also mean a video AVFoundation opens but can't decode (a black picture).
    private func applesPlayerDecodes() async -> Bool {
        guard let asset = player.currentItem?.asset else { return false }
        for track in (try? await asset.loadTracks(withMediaType: .video)) ?? [] where (try? await track.load(.isDecodable)) == false {
            return false
        }
        let audio = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        if audio.isEmpty { return true }
        for track in audio where (try? await track.load(.isDecodable)) != false { return true }
        return false
    }

    /// `failed` couldn't play it: the next step of the plan.
    private func moveOn(after failed: PlaybackEngineKind) async {
        guard let plan, !finished else { return }
        var step = await plan.step(afterFailureOf: failed)
        BuiltInPlayer.log.notice("file \(self.request.entry.id): \(failed.rawValue) failed, next \(String(describing: step)) (TV)")
        while !finished {
            switch step {
            case .play(.builtIn):
                if await switchToBuiltIn(at: resumePoint) { return }
                step = await plan.step(afterFailureOf: .builtIn)
            case .play(.apple):
                switchToApple(url: app.putio?.hlsURL(fileID: request.entry.id, subtitles: false))
                await watchApplesPlayer()
                return
            case .convert:
                switchToApple(url: nil)
                await convert()
                return
            case .fail:
                if builtIn != nil { builtInChrome.message = "This video couldn't be played. Try another version of it." }
                return
            }
        }
    }

    private var resumePoint: Double { max(currentSeconds, Double(startSeconds)) }

    /// The built-in player takes over the screen, on put.io's link to the original file.
    private func switchToBuiltIn(at seconds: Double) async -> Bool {
        guard let putio = app.putio else { return false }
        let fileID = request.entry.id
        guard let original = try? await putio.originalURL(fileID: fileID), !finished else { return false }
        return showBuiltIn(url: original, refreshURL: { try? await putio.originalURL(fileID: fileID) }, at: seconds)
    }

    /// The built-in player takes over the screen on `url` (an original file), from `seconds`.
    private func showBuiltIn(url: URL, refreshURL: (() async -> URL?)?, headers: [String: String] = [:], at seconds: Double) -> Bool {
        guard let backend = BuiltInPlayer.backend(url: url, audioLanguage: app.settings.audioLanguage,
                                                  refreshURL: refreshURL, headers: headers) else { return false }
        player.pause()
        player.replaceCurrentItem(with: nil)
        let engine = PlayerEngine(backend: backend)
        engine.onPause = { [weak self] in
            self?.pausedNow()
            self?.reportLights(isPlaying: false)
        }
        engine.onPlay = { [weak self] in
            self?.resumedNow()
            self?.reportLights(isPlaying: true)
        }
        engine.enableNowPlaying(title: request.title)
        builtIn = engine
        // Skip Intro moves to the built-in player's pill at the next tick.
        setSkipIntroOffered(false)
        menusRefreshes = 0
        builtInChrome.message = nil
        endHandled = false
        host.show(TVBuiltInPlayerController(engine: engine, chrome: builtInChrome, line: line))
        engine.start(at: seconds)
        rebuildMenus()
        builtInTicker = Task { [weak self] in await self?.watchBuiltIn(engine) }
        return true
    }

    /// Back to Apple's player (the built-in one failed, or put.io converted the video), going on from wherever the
    /// built-in player got to, not from where the video started.
    private func switchToApple(url: URL?) {
        // Read before the built-in player is torn down: its position is the furthest point reached.
        let resumeAt = Int(resumePoint)
        builtInTicker?.cancel()
        builtIn?.tearDown()
        builtIn = nil
        setSkipIntroOffered(false)
        // Kept for the conversion path too: Apple's player starts here once put.io's conversion is done.
        startSeconds = resumeAt
        host.setUpNext(nil)
        shownActions = []
        if let controller { host.show(controller) }
        if let url {
            replaceItem(with: url)
            start(at: resumeAt)
        }
        rebuildMenus()
    }

    /// Apple's player on `url` (with the title for its info panel), and the captions in that stream.
    private func replaceItem(with url: URL) {
        let item = AVPlayerItem(url: url)
        let metadata = AVMutableMetadataItem()
        metadata.identifier = .commonIdentifierTitle
        metadata.value = request.title as NSString
        item.externalMetadata = [metadata]
        player.replaceCurrentItem(with: item)
        Task { await loadStreamCaptions() }
        loadAppleChapters(url: url, asset: item.asset)
    }

    /// A file's chapters in Apple's player, for credits detection (not an HLS stream's: it has none).
    private func loadAppleChapters(url: URL, asset: AVAsset) {
        appleChaptersTask?.cancel()
        appleChapters = []
        guard AssetChapters.canHave(url: url) else { return }
        appleChaptersTask = Task { [weak self] in
            let chapters = await AssetChapters.load(from: asset)
            guard let self, !Task.isCancelled, !self.finished, self.player.currentItem?.asset === asset else { return }
            self.appleChapters = chapters
        }
    }

    /// The built-in player's clock drives subtitles, Next Episode, the sleep timer and saving; a failure moves on.
    private func watchBuiltIn(_ engine: PlayerEngine) async {
        var remembered = false
        var waited = 0
        var wasPlaying = false
        while !Task.isCancelled, !finished, builtIn === engine {
            try? await Task.sleep(for: .milliseconds(250))
            if engine.status == .ready {
                if !remembered {
                    remembered = true
                    plan?.succeeded(.builtIn)
                    BuiltInPlayer.log.notice("file \(self.request.entry.id): playing with builtIn (TV)")
                    await beginSession()
                }
                // Going from paused to playing (the engine reports the pause a moment after it's asked for, so only
                // the change counts): the user went on after the sleep timer stopped it.
                if engine.isPlaying, !wasPlaying { resumedAfterSleepTimer() }
                wasPlaying = engine.isPlaying
                tick(engine.position)
                // A pause by the sleep timer in the last second isn't the episode ending.
                if engine.duration > 0, engine.position >= engine.duration - 1, !engine.isPlaying, !endHandled, !stoppedBySleepTimer {
                    endHandled = true
                    playbackEnded()
                }
            } else {
                waited += 1
            }
            if engine.status.isFailed || waited >= 240 {
                // In a task of its own: this one is cancelled once the player switches, and the next player's watch
                // (which sleeps) would end at once inside it.
                routingTask = Task { [weak self] in
                    guard let self else { return }
                    if let sourceStep = self.sourceStep { await self.sourceFailed(sourceStep) } else { await self.moveOn(after: .builtIn) }
                }
                return
            }
        }
    }

    /// put.io converts it to MP4, then Apple's player plays the stream.
    private func convert() async {
        let fileID = request.entry.id
        guard let putio = app.putio, !finished else { return }
        player.pause()
        let ok = await app.conversions.makePlayable(fileID: fileID)
        guard ok, !finished else { return }
        switchToApple(url: putio.hlsURL(fileID: fileID, subtitles: false))
    }

    /// Where playback is, whichever player plays.
    private var currentSeconds: Double {
        if let builtIn { return builtIn.position }
        let seconds = player.currentTime().seconds
        return seconds.isFinite ? seconds : 0
    }

    private var currentDuration: Double {
        if let builtIn { return builtIn.duration }
        let seconds = player.currentItem?.duration.seconds ?? 0
        return seconds.isFinite ? seconds : 0
    }

    private func pausePlayback() { builtIn?.pause() ?? player.pause() }

    /// Play/Pause while the Timing panel has the remote.
    private func togglePlayback() {
        if let builtIn { builtIn.togglePlay() } else if player.rate == 0 { player.play() } else { player.pause() }
    }

    private func setVolume(_ volume: Float) {
        if let builtIn { builtIn.volume = volume } else { player.volume = volume }
    }

    private func close() {
        finish()
        onClose?()
    }

    private var lastSync = 0.0

    /// Seeks to the starting point and plays. Positions aren't saved until the seek is done (`atStart`): also when
    /// Apple's player takes over from the built-in one, so the 0 it reports before the seek isn't saved.
    private func start(at seconds: Int) {
        guard !finished else { return }
        startSeconds = seconds
        lastSync = Double(seconds)
        atStart = false
        if seconds > 0 {
            player.seek(to: CMTime(seconds: Double(seconds), preferredTimescale: 600)) { [weak self] _ in
                Task { @MainActor in self?.atStart = true }
            }
        } else {
            atStart = true
        }
        player.play()
    }

    private func tick(_ seconds: Double) {
        guard seconds.isFinite else { return }
        let text: String? = if case let .text(embedded)? = builtIn?.embeddedSubtitle { embedded }
            else if builtIn?.embeddedSubtitleID != nil { nil }
            else { finder.text(at: seconds) }
        if line.text != text { line.text = text }
        let duration = currentDuration
        let credits = creditsStart(duration: duration)
        // A found start (never the estimate) also counts as the watched point.
        if let session, session.creditsStart != credits?.watchedFrom { session.creditsStart = credits?.watchedFrom }
        updateNextOffer(at: seconds, duration: duration, credits: credits)
        updateIntro(position: seconds, duration: duration)
        applySleepTimer(position: seconds)
        if atStart { reportLights(isPlaying: builtIn?.isPlaying ?? (player.timeControlStatus != .paused)) }
        // Either way: after seeking back, the earlier position is saved without waiting to pass the old one.
        if atStart, abs(seconds - lastSync) >= 10, let session {
            lastSync = seconds
            Task { await session.tick(seconds: seconds, duration: duration) }
        }
    }

    /// The episode is over: play the next one now if it's in put.io (and auto-play is on), else offer it.
    private func playbackEnded() {
        guard let next = nextUp else { return }
        if autoplay, next.isInPutio { playNext() } else { creditsDismissed = false; refreshNextActions(atEnd: true) }
    }

    func finish() {
        guard !finished else { return }
        finished = true
        host.presentedViewController?.dismiss(animated: false)
        // Before the player's torn down: where it stopped.
        let finishedTitle = reachedWatchedInThisPlay ? ratingPrompt : nil
        routingTask?.cancel()
        builtInTicker?.cancel()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        gettingTask?.cancel()
        creditsTracker.cancel()
        introTracker.cancel()
        introNoticeTask?.cancel()
        appleChaptersTask?.cancel()
        if let selectionObserver { NotificationCenter.default.removeObserver(selectionObserver) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        pauseObservation?.invalidate()
        player.pause()
        builtIn?.onPause = nil
        builtIn?.onPlay = nil
        HouseLights.shared.director.closed(self)
        TVLinkHost.shared.stopped(self)
        // While the player still knows where it is.
        learnCredits(pressedNext: false)
        closeProgress()
        builtIn?.tearDown()
        controller = nil
        askHowItWas(finished: finishedTitle)
    }

    // MARK: How was it?

    /// The movie or episode this play is (nil: a file that isn't matched).
    private var ratingPrompt: TVRatingPrompt? {
        guard let item = app.library.entries.first(where: { $0.id == request.entry.id })?.titleItem ?? request.entry.titleItem
        else { return nil }
        let match = request.entry.match
        return TVRatingPrompt(item: item, season: match?.season, episode: match?.episode, profile: app.profiles.activeID)
    }

    /// This play took the title to its watched point (not just closed again in the credits of one watched before).
    private var reachedWatchedInThisPlay: Bool {
        RatingAsk.reachedWatched(sessionSawWatched: session?.reachedWatched == true || movedOnFromCredits,
                                        position: currentSeconds, duration: currentDuration,
                                        creditsStart: session?.creditsStart, startedAt: playStartedAt,
                                        watchedBefore: watchedBefore)
    }

    /// Asks "How was it?" about the last title finished, once the player is off the screen (`TVRootView` waits for its
    /// cover to go); while the next episode starts, holds it for that player's close instead. Once per title and
    /// profile on this TV, only with the setting on and no rating yet (`AppModel.shouldAskToRate`).
    private func askHowItWas(finished: TVRatingPrompt?) {
        let step = RatingAsk.onClose(finished: finished, held: heldFromBefore,
                                     nextStarting: nextStarting || isReplaced?() == true)
        heldFromBefore = nil
        if let hold = step.hold { Self.heldForRating.hold(hold, show: hold.season != nil ? hold.item.tmdbID : nil, at: Date()) }
        if let ask = step.ask, app.shouldAskToRate(key: ask.key) { onAskRating?(ask) }
    }

    /// The next episode isn't starting after all (its versions closed without playing one): the title held for it is
    /// asked about now.
    static func askHeld(app: AppModel, router: TVRouter) {
        guard router.player == nil, let held = heldForRating.release(at: Date()), app.shouldAskToRate(key: held.key) else { return }
        router.ratingWaiting = held
    }

    /// Saves where playback is now (in the library at once, then to put.io), finishing even if the app is leaving.
    private func saveProgress() {
        let position = currentSeconds
        let duration = currentDuration
        guard let session, atStart, position.isFinite, position > 0 else { return }
        lastSync = position
        BackgroundSave.run("Save playback position") {
            await session.finish(seconds: position, duration: duration)
        }
    }

    /// The last save as the player closes (another source also hears playback stopped), then the active profile's.
    private func closeProgress() {
        let position = currentSeconds
        let duration = currentDuration
        // Another source always hears playback stopped once it started (even right after a switch to the server's
        // transcode, or on the error screen); put.io only saves a position that's been reached.
        let sourceBegun = !request.entry.isPutio && begun
        let saves = position.isFinite && (sourceBegun || (atStart && position > 0))
        let closeAt = sourceBegun ? max(position, Double(startSeconds)) : position
        let session = session
        let app = app
        let player = ObjectIdentifier(self)
        Self.lastClose = BackgroundSave.run("Save playback position") {
            if saves, let session { await session.close(seconds: closeAt, duration: duration) }
            app.playerClosed(player)
            // The profile has where it was left (and the subtitles picked) now, not at the next 30-second check.
            await app.saveActiveProfileIfChanged()
        }
    }

    /// The last player's closing save, while it may still be under way.
    private static var lastClose: Task<Void, Never>?

    /// Waits for the last player's closing save before a profile switch: landing after it, its position would go
    /// into the next profile. Its local save is done at once; put.io's copy can wait on the network, so at most 3
    /// seconds (the save itself carries on).
    static func endBeforeProfileSwitch() async {
        // A title held for "How was it?" is the profile's before: the next one isn't asked about it.
        heldForRating.drop()
        guard let close = lastClose else { return }
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await close.value }
            group.addTask { try? await Task.sleep(for: .seconds(3)) }
            await group.next()
            group.cancelAll()
        }
    }

    // MARK: Now on TV (a paired phone)

    private let playID = UUID().uuidString

    var linkState: TVNowPlaying {
        let match = request.entry.match
        let playing = builtIn?.isPlaying ?? (player.timeControlStatus != .paused)
        return TVNowPlaying(playID: playID, title: request.title,
                            episodeLabel: match?.season.flatMap { season in match?.episode.map { "Season \(season) · Episode \($0)" } },
                            kind: match?.mediaType, tmdbID: match?.tmdbID, season: match?.season, episode: match?.episode,
                            posterPath: match?.posterPath, position: atStart ? currentSeconds : Double(startSeconds),
                            duration: currentDuration, isPlaying: playing)
    }

    var linkFinder: SubtitleFinder { finder }

    func obey(_ message: PhoneMessage) {
        guard !finished, atStart else { return }
        let end = currentDuration > 0 ? currentDuration - 1 : .greatestFiniteMagnitude
        switch message {
        case .playPause: togglePlayback()
        case let .skip(seconds): seek(to: min(max(0, currentSeconds + seconds), end))
        case let .seek(seconds): seek(to: min(max(0, seconds), end))
        case .wantScript: break
        }
    }

    /// House Lights follow what the player does.
    private func reportLights(isPlaying: Bool) {
        guard !finished, atStart else { return }
        let duration = currentDuration
        HouseLights.shared.director.report(HouseLightsDirector.phase(position: currentSeconds, duration: duration, isPlaying: isPlaying,
                                                                     credits: creditsStart(duration: duration)), by: self)
    }

    private func pausedNow() {
        paused = true
        saveProgress()
    }

    /// Playing again after a pause: another source hears it isn't paused anymore.
    private func resumedNow() {
        guard paused, begun, !finished, let session else { return }
        paused = false
        let position = currentSeconds, duration = currentDuration
        Task { await session.resumed(seconds: position, duration: duration) }
    }

    // MARK: Intro

    /// Each tick: once a player is ready (the length known by then, for TheIntroDB and the half-length check), the
    /// intro is looked up; then Skip Intro is offered inside it, or with Settings → Skip intros automatically, the first
    /// time playback is inside it, it's skipped once and "Intro skipped" shows for 3 s.
    private func updateIntro(position: Double, duration: Double) {
        if !introLookedUp {
            let ready = if let builtIn { builtIn.status == .ready } else { player.currentItem?.status == .readyToPlay }
            guard ready else { return }
            introLookedUp = true
            introTracker.start(source: source, entry: request.entry, showTMDBID: showTMDBID,
                               season: request.entry.match?.season, episode: request.entry.match?.episode,
                               duration: duration > 0 ? duration : nil, demo: DemoMode.introRange)
        }
        introTracker.resolve(duration: duration, chapters: videoChapters)
        // Until the seek to the starting point has landed, the player reports 0: nothing is offered or skipped from
        // there (an automatic skip would undo the resume).
        guard atStart else { return setSkipIntroOffered(false) }
        switch introTracker.update(position: position, autoSkip: app.settings.skipIntros) {
        case .none:
            setSkipIntroOffered(false)
        case .offer:
            setSkipIntroOffered(true)
        case let .autoSkip(to: end):
            setSkipIntroOffered(false)
            seek(to: end)
            showIntroSkipped()
        }
    }

    /// The built-in player's pill, or Apple's player's contextual action (changed only when it changes).
    private func setSkipIntroOffered(_ offered: Bool) {
        if builtInChrome.skipIntroOffered != offered { builtInChrome.skipIntroOffered = offered }
        let apple = offered && builtIn == nil
        guard apple != appleSkipIntroShown else { return }
        appleSkipIntroShown = apple
        let skip = MainThreadAction { [weak self] in self?.skipIntro() }
        controller?.contextualActions = apple
            ? [UIAction(title: "Skip Intro", image: UIImage(systemName: "forward.fill")) { _ in skip() }]
            : []
    }

    /// Skip Intro: to the intro's end. It's offered again if the viewer goes back into the intro.
    private func skipIntro() {
        guard let range = introTracker.range else { return }
        introTracker.skipped()
        setSkipIntroOffered(false)
        seek(to: range.end)
    }

    private func showIntroSkipped() {
        builtInChrome.introSkippedNotice = true
        introNoticeTask?.cancel()
        introNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.builtInChrome.introSkippedNotice = false
        }
    }

    /// Jumps to `seconds`, whichever player plays.
    private func seek(to seconds: Double) {
        if let builtIn {
            builtIn.seek(to: seconds)
        } else {
            player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    // MARK: Next episode (Netflix-style)

    private var autoplay: Bool {
        app.settings.autoPlayNextEpisode && sleepTimer?.option != .endOfEpisode && !stoppedBySleepTimer
    }

    /// From the start of the credits: "Next Episode · 8" counting down (then it plays), and "Watch Credits".
    /// Not in put.io yet: "Get Next Episode", which fetches it and plays it when ready.
    private func updateNextOffer(at seconds: Double, duration: Double, credits: CreditsStart?) {
        guard nextUp != nil, duration > 0, let credits else { return }
        let inCredits = creditsTracker.inCredits(position: seconds, start: credits)
        if !inCredits {
            // Before the credits (or seeked back): nothing on screen unless a download is under way.
            creditsDismissed = false
            countdownStarted = nil
        }
        refreshNextActions(atEnd: duration - seconds < 1.5, inCredits: inCredits)
    }

    private func refreshNextActions(atEnd: Bool, inCredits: Bool = true) {
        guard var next = nextUp, !finished else { return }
        if !next.isInPutio, gettingTask == nil { next = next.resolved(in: app.library); nextUp = next }
        var actions: [TVMenuItem] = []
        // Not in the library and no put.io to get it with (only other sources): nothing to offer.
        let show = ((inCredits && !creditsDismissed) || atEnd || gettingStatus != nil || gettingFailed)
            && (next.isInPutio || app.canGet)
        if show {
            if next.isInPutio {
                var title = "Next Episode"
                // The countdown only runs while the app is active: ticks still come for a moment after the TV
                // button, and they mustn't restart it with the clock then running on while the app is away.
                if autoplay, UIApplication.shared.applicationState != .active {
                    countdownStarted = nil
                } else if autoplay {
                    let started = countdownStarted ?? Date()
                    countdownStarted = started
                    let left = Int((NextUp.countdown - Date().timeIntervalSince(started)).rounded(.up))
                    if left <= 0 { playNext(); return }
                    title += " · \(left)"
                }
                actions.append(TVMenuItem(title: title, symbol: "play.fill") { [weak self] in self?.playNext() })
            } else if gettingFailed {
                actions.append(TVMenuItem(title: "Choose Version", symbol: "square.stack.3d.up") { [weak self] in self?.chooseVersion() })
            } else {
                actions.append(TVMenuItem(title: gettingStatus ?? "Get Next Episode", symbol: "icloud.and.arrow.down") { [weak self] in
                    self?.getNext()
                })
            }
            if !atEnd, gettingStatus == nil {
                actions.append(TVMenuItem(title: "Watch Credits", symbol: "text.append") { [weak self] in
                    self?.creditsDismissed = true
                    self?.creditsTracker.watchCreditsChosen()
                    self?.countdownStarted = nil
                    self?.refreshNextActions(atEnd: false)
                })
            }
        }
        let titles = actions.map(\.title)
        guard titles != shownActions else { return }
        shownActions = titles
        let secondary = actions.dropFirst().first
        // Menu on the remote: Watch Credits, or at the very end (or while it's being fetched) close the player.
        host.onUpNextBack = { [weak self] in
            if let watchCredits = secondary?.action { watchCredits() } else { self?.close() }
        }
        host.setUpNext(actions.first.map { primary in
            TVUpNextState(next: next, primary: primary, secondary: secondary,
                          countdownStarted: next.isInPutio && autoplay ? countdownStarted : nil, progress: gettingProgress)
        })
    }

    /// Play Next stops filling up, and the countdown starts from 8 again at the next offer (also on the panel: the
    /// next refresh pushes a fresh state even if the title hasn't changed).
    private func resetCountdown() {
        countdownStarted = nil
        shownActions = []
        host.pauseUpNextCountdown()
    }

    private func playNext() {
        guard let entry = nextUp?.entry, !finished else { return }
        learnCredits(pressedNext: true)
        // Next Episode (or its countdown): this one is watched, wherever it stopped.
        if let session, atStart {
            movedOnFromCredits = true
            let position = currentSeconds, duration = currentDuration
            BackgroundSave.run("Save playback position") { await session.markWatched(seconds: position, duration: duration) }
        }
        nextStarting = true
        finish()
        onNext?(entry)
    }

    // MARK: Credits

    /// The show this episode belongs to, which learned credits timing is kept under.
    private var showTMDBID: Int? {
        guard let match = request.entry.match, match.mediaType == .tv else { return nil }
        return match.tmdbID
    }

    /// An episode (of a show with a TMDB id, or with its season and episode known): its credits are estimated as an
    /// episode's and learned per show.
    private var isEpisode: Bool {
        (request.entry.match?.season != nil && request.entry.match?.episode != nil) || showTMDBID != nil
    }

    /// The learned timing at once; the server's marker when it answers (playback doesn't wait for it). Only another
    /// source's server (Plex, Jellyfin) can have a marker; put.io's videos have no source here.
    private func startCreditsHints() {
        creditsTracker.start(source: source, entry: request.entry,
                             learned: showTMDBID.flatMap { app.creditsMemory.learnedLength(showTMDBID: $0) },
                             isEpisode: isEpisode, demoStart: DemoMode.creditsAt)
    }

    /// The video's chapters: the built-in player's, or Apple's player's on a file.
    private var videoChapters: [ChapterMark] { builtIn?.chapters ?? appleChapters }

    /// Where the credits start now: the server's marker, the video's chapters, learned timing or an estimate.
    private func creditsStart(duration: Double) -> CreditsStart? {
        creditsTracker.resolve(duration: duration, chapters: videoChapters)
    }

    /// Learns where this show's credits start from where the viewer left an episode (`CreditsTracker.learn`: once
    /// per play, and only when the play teaches anything).
    private func learnCredits(pressedNext: Bool) {
        guard let show = showTMDBID else { return }
        let position = currentSeconds, duration = currentDuration
        guard let sample = creditsTracker.learn(position: position, duration: duration, chapters: videoChapters,
                                                playStartedAt: playStartedAt, pressedNext: pressedNext) else { return }
        app.creditsMemory.record(showTMDBID: show, position: sample, duration: duration)
    }

    /// Get Next Episode (offered once the credits start): pressing it is this play's lesson, as Next Episode's is, so
    /// the player closing when the download is ready (maybe well into the credits) teaches nothing.
    private func getNext() {
        learnCredits(pressedNext: true)
        guard let next = nextUp, gettingTask == nil else { return }
        // Pressed from the panel, in the credits: this one is watched, as with Next Episode.
        if atStart { movedOnFromCredits = true }
        guard let query = next.query else {
            gettingFailed = true
            gettingNote = "Couldn't look this episode up. Try from the show's page."
            refreshNextActions(atEnd: false)
            return
        }
        gettingStatus = "Matching…"
        refreshNextActions(atEnd: false)
        gettingTask = Task { [weak self] in
            guard let self else { return }
            var result = await app.smartGet(query, target: next.target)
            // No asking mid-movie: a weak episode is taken as before; a missing one points to its season.
            if case let .seasonOffer(offer) = result, let episode = offer.episode {
                result = await app.send(episode, target: next.target)
            }
            gettingNote = nil
            switch result {
            case .sent, .already(.downloading):
                while !Task.isCancelled, !finished {
                    if let transfer = app.transfers.latest(tmdbID: next.target.tmdbID, season: next.season, episode: next.episode) {
                        if transfer.playableFile != nil {
                            nextStarting = true
                            finish()
                            onNextTransfer?(transfer)
                            return
                        }
                        if case let .failed(message) = transfer.phase {
                            gettingNote = message
                            break
                        }
                        gettingStatus = "Getting Next Episode · \(transfer.percent)%"
                        gettingProgress = Double(transfer.percent) / 100
                        refreshNextActions(atEnd: false)
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
                if !finished { gettingFailed = true }
            case let .noMatch(reason):
                gettingFailed = true
                gettingNote = reason.message
            case let .seasonOffer(offer):
                gettingFailed = true
                gettingNote = offer.elsewhereNote
            case let .failed(error):
                gettingFailed = true
                gettingNote = error.getMessage
            case .already(.inPutio):
                gettingFailed = true
                gettingNote = AlreadyAdded.inPutio.userMessage
            }
            gettingStatus = nil
            gettingProgress = nil
            gettingTask = nil
            refreshNextActions(atEnd: false)
        }
    }

    private func chooseVersion() {
        learnCredits(pressedNext: true)
        guard let next = nextUp, let query = next.query else { return }
        // Choosing the next episode's version: no "How was it?" over that list (asked if it closes without one).
        nextStarting = true
        finish()
        onChooseVersion?(TVVersionsRequest(query: query, target: next.target, playNow: [], note: gettingNote))
    }

    // MARK: Sleep timer

    /// Fades the sound over the last 15 seconds, then pauses. The next episode stays offered (in the credits) but
    /// without its countdown: the user is asleep, or meant to stop here.
    private func applySleepTimer(position: Double) {
        guard let timer = sleepTimer else { return }
        let duration = currentDuration
        let now = Date()
        setVolume(timer.volume(now: now, position: position, duration: duration))
        if timer.shouldStop(now: now, position: position, duration: duration) {
            stoppedBySleepTimer = true
            countdownStarted = nil
            pausePlayback()
            setVolume(1)
            sleepTimer = nil
            // Rebuilt without the countdown (this tick's offer was made before the stop).
            updateNextOffer(at: position, duration: duration, credits: creditsStart(duration: duration))
            rebuildMenus()
            return
        }
        // Refresh "about N min left" in the menu once a minute.
        let minute = Int((timer.remaining(now: now, position: position, duration: duration) ?? 0) / 60)
        if minute != lastSleepMinute { lastSleepMinute = minute; rebuildMenus() }
    }

    /// Playback went on after the sleep timer stopped it: the next episode may count down and play by itself again.
    /// Only if it really is playing now: a "playing" change reported just before the stop arrives after it.
    private func resumedAfterSleepTimer() {
        guard stoppedBySleepTimer, builtIn?.isPlaying ?? (player.timeControlStatus == .playing) else { return }
        stoppedBySleepTimer = false
        countdownStarted = nil
    }

    private func sleepMenu() -> TVMenu {
        var items: [TVMenuItem] = []
        if let sleepTimer {
            let left = sleepTimer.remaining(now: Date(), position: currentSeconds, duration: currentDuration)
                .map { max(1, Int(($0 / 60).rounded())) }
            items.append(.header(left.map { "Stops in about \($0) min" } ?? sleepTimer.option.title))
            items.append(TVMenuItem(title: "Turn Off", symbol: "xmark") { [weak self] in
                self?.sleepTimer = nil
                self?.setVolume(1)
                self?.rebuildMenus()
            })
        }
        for option in SleepTimer.Option.choices {
            items.append(TVMenuItem(title: option.title, isOn: sleepTimer?.option == option) { [weak self] in
                self?.sleepTimer = SleepTimer(option, startedAt: Date())
                self?.lastSleepMinute = -1
                self?.rebuildMenus()
            })
        }
        return TVMenu(title: "Sleep Timer", symbol: sleepTimer == nil ? "moon" : "moon.fill", items: items)
    }

    // MARK: One subtitle at a time

    /// Captions inside the stream (put.io is asked for none, but a video can carry closed captions of its own).
    private func loadStreamCaptions() async {
        guard let item = player.currentItem else { return }
        let group = try? await item.asset.loadMediaSelectionGroup(for: .legible)
        guard item === player.currentItem else { return }
        streamGroup = group
        streamPick = nil
        systemSelectionChanged()
    }

    /// Ours turned on: switch off captions inside the stream (or the file, on the built-in player).
    private func ourSubtitleChanged() async {
        if finder.isShowing {
            selectStream(nil)
            if builtIn?.embeddedSubtitleID != nil { builtIn?.selectEmbeddedSubtitle(id: nil) }
        }
        rebuildMenus()
    }

    /// The player picked captions by itself (the stream's default): turn them off unless they're the ones picked in
    /// our menu, or ours are off and they're forced (signs) or the system's "Closed Captions and SDH" setting asks.
    private func systemSelectionChanged() {
        guard let item = player.currentItem, let group = streamGroup else { return }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        if let selected, selected != streamPick {
            let forced = Self.isForcedOnly(selected)
            if finder.isShowing || !(forced || UIAccessibility.isClosedCaptioningEnabled) {
                if group.allowsEmptySelection { item.select(nil, in: group) }
            } else if !forced {
                streamPick = selected
            }
        }
        rebuildMenus()
    }

    private func selectStream(_ option: AVMediaSelectionOption?) {
        streamPick = option
        guard let item = player.currentItem, let group = streamGroup, option != nil || group.allowsEmptySelection,
              item.currentMediaSelection.selectedMediaOption(in: group) != option else { return }
        item.select(option, in: group)
    }

    /// Stream captions worth offering: not forced-only tracks (those just translate signs and play on their own).
    private var streamOptions: [AVMediaSelectionOption] {
        (streamGroup?.options ?? []).filter { !Self.isForcedOnly($0) }
    }

    private static func isForcedOnly(_ option: AVMediaSelectionOption) -> Bool {
        option.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
    }

    // MARK: Menus (Apple's player's swipe-down bar, or the built-in player's panel)

    /// One Subtitles menu grouped by language, a Timing button beside it while one of our subtitles shows, and a Go to
    /// Time button. tvOS allows only one menu level here, so sections are gray labels and style options step through
    /// their values. The built-in player adds Audio and Speed (Apple's player has its own).
    private func rebuildMenus() {
        var items: [TVMenuItem] = []
        let embeddedID = builtIn?.embeddedSubtitleID
        let off = !finder.isShowing && streamPick == nil && embeddedID == nil
        items.append(TVMenuItem(title: "Off", isOn: off) { [weak self] in
            self?.selectStream(nil)
            self?.builtIn?.selectEmbeddedSubtitle(id: nil)
            Task { await self?.finder.turnOff(); self?.rebuildMenus() }
        })

        // An empty state above the groups, as on iPhone: nothing at all, or the preferred languages searched and empty.
        let options = subtitleOptions
        if let note = emptyNote(options) { items.append(.header(note)) }
        // One gray header per language (preferred first, the rest by name, "Other" last); each row says its source.
        for group in SubtitleMenu.groups(options, preferred: app.settings.subtitleLanguages) {
            items.append(.header(group.name))
            for option in group.options {
                items.append(TVMenuItem(title: option.title, subtitle: sourceLine(option), isOn: isOn(option),
                                        action: { [weak self] in self?.choose(option) }, id: option.id))
            }
        }
        if finder.canSearch {
            items.append(TVMenuItem(title: finder.isSearching ? "Searching…" : SubtitleMenu.searchOpenSubtitles, symbol: "magnifyingglass",
                                    action: finder.isSearching ? nil : { [weak self] in
                                        Task { await self?.finder.searchPreferred(); self?.rebuildMenus() }
                                    }))
        } else if !app.isKidsActive, !app.isGuest {
            // Kids and Guest don't see Settings → OpenSubtitles.
            items.append(.header("Add an OpenSubtitles API key in Settings"))
        }

        items.append(.header("Style"))
        let style = line.style
        items.append(styleItem("Size", Self.name(style.size), image: "textformat.size") { $0.size = Self.next($0.size) })
        items.append(styleItem("Background", Self.name(style.background), image: "rectangle.fill") { $0.background = Self.next($0.background) })
        items.append(styleItem("Color", Self.name(style.color), image: "paintpalette") { $0.color = Self.next($0.color) })
        items.append(styleItem("Font", Self.name(style.typeface), image: "textformat") { $0.typeface = Self.next($0.typeface) })

        if let message = finder.message { items.append(.header(message)) }
        var menus = [TVMenu(title: "Subtitles", symbol: "captions.bubble.fill", items: items)]
        // Only while one of the app's own subtitles is on: a button that opens the Timing panel over the video.
        if finder.isShowing {
            menus.append(TVMenu(title: "Timing", symbol: "timer") { [weak self] in self?.showTiming() })
        }
        // Beside Timing: a button that opens the Go to Time panel over the video.
        menus.append(TVMenu(title: "Go to Time", symbol: "clock") { [weak self] in self?.showGoToTime() })
        if let builtIn {
            if builtIn.audioTracks.count > 1 {
                menus.append(TVMenu(title: "Audio", symbol: "speaker.wave.2.fill", items: builtIn.audioTracks.map { track in
                    TVMenuItem(title: track.name, isOn: builtIn.currentAudioID == track.id, action: { [weak self] in
                        self?.builtIn?.selectAudio(id: track.id)
                        self?.rebuildMenus()
                    }, id: "audio:\(track.id)")
                }))
            }
            menus.append(TVMenu(title: "Speed", symbol: "gauge.with.dots.needle.67percent", items: [Float(0.5), 0.75, 1, 1.25, 1.5, 2].map { rate in
                TVMenuItem(title: rate == 1 ? "Normal" : String(format: "%g×", rate), isOn: builtIn.rate == rate) { [weak self] in
                    self?.builtIn?.rate = rate
                    self?.rebuildMenus()
                }
            }))
        }
        menus.append(sleepMenu())
        // The movie or show page (closes the player).
        if let item = request.entry.titleItem {
            menus.append(TVMenu(title: item.mediaType == .tv ? "Show Details" : "Movie Details", symbol: "info.circle") { [weak self] in
                guard let self else { return }
                finish()
                onDetails?(item)
            })
        }
        builtInChrome.menus = menus
        controller?.transportBarCustomMenuItems = menus.map(\.uiElement)
        // The built-in player learns its tracks after loading: refresh the menus once they're known. A few times
        // only: a file with no subtitles of its own never gets any, and rebuilding every 3 s for the whole film
        // disturbed the panel while it was open.
        if let builtIn, builtIn.embeddedSubtitles.isEmpty || builtIn.audioTracks.isEmpty, !menusRefreshScheduled,
           menusRefreshes < 5 {
            menusRefreshScheduled = true
            menusRefreshes += 1
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                self?.menusRefreshScheduled = false
                if self?.builtIn != nil { self?.rebuildMenus() }
            }
        }
    }

    private var menusRefreshScheduled = false
    /// Track refreshes so far for the built-in player on screen (back to 0 when one takes over).
    private var menusRefreshes = 0

    /// Every subtitle on offer: put.io's (or the server's), the file's own (built-in player), OpenSubtitles' results,
    /// and captions in the video stream (Apple's player).
    private var subtitleOptions: [SubtitleOption] {
        var options = finder.putioTracks.map { SubtitleMenu.option(track: $0, sourceName: finder.sourceName) }
        options += (builtIn?.embeddedSubtitles ?? []).map {
            SubtitleOption(source: .embedded(id: $0.id), language: $0.language, title: $0.name, origin: SubtitleMenu.inTheFile)
        }
        options += finder.results.prefix(12).map { SubtitleMenu.option(result: $0) }
        if builtIn == nil {
            options += streamOptions.enumerated().map { index, option in
                SubtitleOption(source: .stream(id: "\(index)"), language: SubtitleMenu.language(option.extendedLanguageTag),
                               title: Self.title(option), origin: SubtitleMenu.inTheVideo)
            }
        }
        return options
    }

    /// The row's second line: where it comes from ("put.io", "OpenSubtitles · matches this file"), and for a picture
    /// track in the file, that it shows as in the file.
    private func sourceLine(_ option: SubtitleOption) -> String {
        if case let .embedded(id) = option.source, builtIn?.embeddedSubtitles.first(where: { $0.id == id })?.isImage == true {
            return "\(option.sourceLine) · Picture subtitles: shown as in the file"
        }
        return option.sourceLine
    }

    /// Nothing to list, or every preferred language searched on OpenSubtitles and came back empty (iPhone's wording).
    private func emptyNote(_ options: [SubtitleOption]) -> String? {
        if finder.canSearch, finder.isSearching { return nil }
        if finder.canSearch, finder.searched, finder.results.isEmpty, finder.message == nil {
            let preferred = app.settings.subtitleLanguages
            return preferred.count > 1 ? "No subtitles found in your languages."
                : "No \(TVSettingsView.languageName(finder.language.components(separatedBy: "-")[0])) subtitles found for this video."
        }
        if options.isEmpty { return "\(finder.sourceName) has no subtitles for this video." }
        return nil
    }

    private func isOn(_ option: SubtitleOption) -> Bool {
        switch option.source {
        case let .track(key): finder.isShowing && finder.choice?.putioKey == key
        case let .openSubtitles(fileID): finder.isShowing && finder.choice?.putioKey == nil && finder.choice?.subtitleFileID == fileID
        case let .embedded(id): builtIn?.embeddedSubtitleID == id
        case let .stream(id): !finder.isShowing && streamPick.flatMap { streamOptions.firstIndex(of: $0) }.map(String.init) == id
        }
    }

    private func choose(_ option: SubtitleOption) {
        switch option.source {
        case let .track(key):
            guard let track = finder.putioTracks.first(where: { $0.key == key }) else { return }
            Task { await finder.choose(track); await ourSubtitleChanged() }
        case let .openSubtitles(fileID):
            guard let result = finder.results.first(where: { $0.fileID == fileID }) else { return }
            Task { await finder.choose(result); await ourSubtitleChanged() }
        case let .embedded(id):
            Task { await finder.turnOff(); builtIn?.selectEmbeddedSubtitle(id: id); rebuildMenus() }
        case let .stream(id):
            guard let index = Int(id), streamOptions.indices.contains(index) else { return }
            let pick = streamOptions[index]
            Task { await finder.turnOff(); selectStream(pick); rebuildMenus() }
        }
    }

    /// The Timing panel over the video (both players): the offset, updating as you step, and the steps and Reset in
    /// one row. It stays until Menu; playback goes on under it. (Apple's player closes its transport bar menus on every
    /// choice, `keepsMenuPresented` or not, so Timing isn't one of them.)
    private func showTiming() {
        builtInChrome.panelOpen = false
        guard host.presentedViewController == nil, finder.isShowing else { return }
        let panel = UIHostingController(rootView: TVTimingPanel(finder: finder, onPlayPause: { [weak self] in
            self?.togglePlayback()
        }, onClose: { [weak self] in
            self?.host.presentedViewController?.dismiss(animated: true)
        }))
        panel.view.backgroundColor = .clear
        panel.modalPresentationStyle = .overFullScreen
        panel.modalTransitionStyle = .crossDissolve
        host.present(panel, animated: true)
    }

    /// The Go to Time panel over the video (both players): a valid time goes there and closes it; Menu just closes it.
    private func showGoToTime() {
        builtInChrome.panelOpen = false
        guard host.presentedViewController == nil else { return }
        weak var shown: UIViewController?
        let panel = UIHostingController(rootView: TVGoToTimePanel(position: { [weak self] in self?.currentSeconds ?? 0 },
                                                                  duration: currentDuration, onGo: { [weak self] seconds in
            guard let self else { return }
            let duration = currentDuration
            seek(to: duration > 0 ? min(max(0, seconds), max(0, duration - 1)) : max(0, seconds))
            if let shown { close(goToTime: shown) }
        }, onPlayPause: { [weak self] in
            self?.togglePlayback()
        }, onClose: { [weak self] in
            self?.host.presentedViewController?.dismiss(animated: true)
        }))
        shown = panel
        panel.view.backgroundColor = .clear
        panel.modalPresentationStyle = .overFullScreen
        panel.modalTransitionStyle = .crossDissolve
        host.present(panel, animated: true)
    }

    /// Closes the Go to Time panel once it can be: after Done in the keyboard, the keyboard is still leaving, and a
    /// dismiss asked for then is ignored. Tried for up to 1.5 s.
    private func close(goToTime panel: UIViewController) {
        Task { [weak self, weak panel] in
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(150))
                guard let self, !self.finished, let panel, panel.presentingViewController != nil else { return }
                if panel.presentedViewController == nil, !panel.isBeingPresented, !panel.isBeingDismissed {
                    panel.dismiss(animated: true)
                }
            }
        }
    }

    /// "Size: Large" — selecting it steps to the next value; the change shows at once and is saved for next time.
    private func styleItem(_ label: String, _ value: String, image: String, _ change: @escaping (inout SubtitleStyle) -> Void) -> TVMenuItem {
        // Known by its label, not "Size: Large": stepping to the next value keeps focus on the row.
        TVMenuItem(title: "\(label): \(value)", symbol: image, action: { [weak self] in
            guard let self else { return }
            var style = line.style
            change(&style)
            line.style = style
            app.updateSubtitleStyle(style)
            rebuildMenus()
        }, id: "style:\(label)")
    }

    /// The stream's own name for it ("English CC"), or "Closed Captions" when it doesn't say its language.
    static func title(_ option: AVMediaSelectionOption) -> String {
        let unnamed = option.extendedLanguageTag == nil && option.locale == nil
        return unnamed && option.mediaType == .closedCaption ? "Closed Captions" : option.displayName
    }

    static func next<Value: CaseIterable & Equatable>(_ value: Value) -> Value where Value.AllCases: BidirectionalCollection {
        let all = Array(Value.allCases)
        guard let index = all.firstIndex(of: value) else { return value }
        return all[(index + 1) % all.count]
    }

    static func name(_ value: some RawRepresentable<String>) -> String {
        switch value.rawValue {
        case "extraLarge": "Extra Large"
        case "none": "None"
        default: value.rawValue.prefix(1).uppercased() + value.rawValue.dropFirst()
        }
    }
}

/// Subtitle text near the bottom of the picture, sized for the TV.
struct TVSubtitleOverlay: View {
    let line: TVSubtitleLine

    var body: some View {
        VStack {
            Spacer()
            if let text = line.text {
                StyledSubtitleText(text: text, style: line.style, compact: false, scale: 1.9)
                    .padding(.horizontal, 160)
                    .padding(.bottom, 90)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

/// Trailers play in the same TV player.
struct TVTrailerPlayer: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let controller = AVPlayerViewController()
        let player = AVPlayer(url: url)
        controller.player = player
        player.play()
        return controller
    }

    func updateUIViewController(_ controller: AVPlayerViewController, context: Context) {}

    static func dismantleUIViewController(_ controller: AVPlayerViewController, coordinator: ()) {
        controller.player?.pause()
    }
}

/// "Converting for Apple devices · 42%" over the video while put.io converts it.
private struct TVConversionOverlay: View {
    let conversions: VideoConversions
    let fileID: Int64

    var body: some View {
        if let state = conversions.states[fileID] {
            VStack(spacing: 18) {
                switch state {
                case .queued:
                    ProgressView().scaleEffect(2).frame(width: 170, height: 170)
                    Text("Waiting for put.io to convert it").font(.system(size: 34, weight: .semibold))
                    Text("This video's format doesn't play on Apple TV as it is. It plays by itself once put.io has converted it.")
                        .font(.system(size: 24)).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
                case let .converting(percent):
                    ProgressRing(progress: Double(percent) / 100, lineWidth: 12)
                        .frame(width: 170, height: 170)
                        .overlay {
                            Text("\(percent)%").font(.system(size: 44, weight: .bold).monospacedDigit())
                                .contentTransition(.numericText())
                        }
                        .animation(.easeInOut, value: percent)
                    Text("Converting for Apple TV").font(.system(size: 36, weight: .semibold))
                    Text("This video's format doesn't play on Apple TV as it is, so put.io is converting it. It starts by itself when it's ready.")
                        .font(.system(size: 24)).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
                case .failed:
                    Text("put.io couldn't convert this video").font(.system(size: 34, weight: .semibold))
                    Text("Try another version of it.").font(.system(size: 24)).foregroundStyle(.white.opacity(0.75))
                }
            }
            .padding(50)
            .frame(maxWidth: 820)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 40, style: .continuous))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
