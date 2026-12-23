import AMDBCore
import AMDBKit
import AVKit
import SwiftUI

/// Glass card shown before playback when put.io has a saved position.
struct ResumePrompt: View {
    let request: PlayerRequest
    /// Seconds to start from, or nil when cancelled.
    let onChoice: (Int?) -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).ignoresSafeArea().onTapGesture { onChoice(nil) }
            VStack(spacing: 14) {
                Text(request.title).font(.headline).multilineTextAlignment(.center)
                Button { onChoice(request.resumeFrom) } label: {
                    Label("Resume from \(Format.clock(request.resumeFrom))", systemImage: "play.fill")
                }
                .buttonStyle(.primaryPill)
                Button("Start over") { onChoice(0) }.buttonStyle(.glassPill)
                Button("Cancel") { onChoice(nil) }.font(.footnote).foregroundStyle(.white.opacity(0.7))
            }
            .padding(28)
            .glassRounded(24)
            .padding(32)
        }
        .transition(.opacity)
    }
}

@MainActor
enum PlayerPresenter {
    /// Presents Apple's player full screen. Its own close button is the only one; dismissal is detected by the coordinator.
    static func present(_ request: PlayerRequest, from seconds: Int, app: AppModel, router: Router, localURL: URL? = nil) {
        // One video at a time: whatever still plays (in Picture in Picture, say) is closed and its position saved
        // first, instead of living on unseen next to the new one.
        PlayerCoordinator.current?.end()
        // A "How was it?" waiting for a sheet to close would come up after this video, out of context: it's let go.
        router.ratingWaiting = nil
        guard request.entry.isPutio else {
            presentFromSource(request, from: seconds, app: app, router: router)
            return
        }
        guard let putio = app.putio, let presenter = topViewController() else {
            router.player = nil
            // Videos stream from put.io (and offline copies sync with it): nothing plays while no source is connected.
            if !app.isSignedIn { router.toast = "Add a media server in Settings → Media Servers to play your videos." }
            PlayerCoordinator.askHeld(app: app, router: router)
            return
        }
        let coordinator = PlayerCoordinator(request: request, putio: putio, app: app, router: router, localURL: localURL)
        PlayerCoordinator.current = coordinator
        coordinator.start(from: seconds, on: presenter)
    }

    /// Another source's video (a Jellyfin server's): its stream is asked for first (the original file, or the
    /// server's transcode where neither player here plays the original), then the player opens on it.
    private static func presentFromSource(_ request: PlayerRequest, from seconds: Int, app: AppModel, router: Router) {
        guard let source = app.library.source(for: request.entry) else {
            router.player = nil
            router.toast = app.isSignedIn ? "This video's server isn't connected. Check Settings → Media Servers."
                : "Add a media server in Settings → Media Servers to play your videos."
            PlayerCoordinator.askHeld(app: app, router: router)
            return
        }
        Task {
            let resolved = await SourceStart.resolve(request.entry, source: source, app: app)
            // Closed or replaced meanwhile.
            guard router.player?.id == request.id, PlayerCoordinator.current == nil else { return }
            let start: SourceStart
            switch resolved {
            case let .ready(ready):
                start = ready
            case let .cannotPlay(message):
                router.player = nil
                router.toast = message
                PlayerCoordinator.askHeld(app: app, router: router)
                return
            case .unreachable:
                router.player = nil
                router.toast = "Couldn't reach \(source.displayName). Try again in a moment."
                PlayerCoordinator.askHeld(app: app, router: router)
                return
            }
            guard let presenter = topViewController() else {
                router.player = nil
                PlayerCoordinator.askHeld(app: app, router: router)
                return
            }
            let coordinator = PlayerCoordinator(request: request, putio: app.putio, source: start, app: app, router: router)
            PlayerCoordinator.current = coordinator
            coordinator.start(from: seconds, on: presenter)
        }
    }

    static func topViewController() -> UIViewController? {
        var top = rootViewController
        while let presented = top?.presentedViewController, !presented.isBeingDismissed { top = presented }
        return top
    }

    /// Something is presented over the app (a sheet, a full-screen page, a player), or still on its way out: a sheet
    /// of the app's own (`MainView`'s) wouldn't show now.
    static var rootPresents: Bool { rootViewController?.presentedViewController != nil }

    private static var rootViewController: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.keyWindow?.rootViewController
    }
}

/// How another source's video starts: the source, what's tried first (see `SourceRoute`), its stream, and the
/// access to its files held while it plays (a folder's).
struct SourceStart {
    let source: any MediaSource
    let step: SourceStep
    let playback: SourcePlayback
    let access: SourceAccess?

    enum Resolved {
        case ready(SourceStart)
        /// Nothing here plays it (a file Apple's player can't play, on the Mac): the message says so.
        case cannotPlay(String)
        /// The source gave no stream.
        case unreachable
    }

    /// The first step that the source gives a stream for (the transcode when the original can't be had, where the
    /// source has one). A folder's access is taken first, away from the main actor (finding the folder may wait on
    /// the system), and kept in the start for the player.
    @MainActor
    static func resolve(_ entry: LibraryEntry, source: any MediaSource, app: AppModel) async -> Resolved {
        let builtIn = BuiltInPlayer.isAvailable
        var step = SourceRoute.first(applePlays: SourceRoute.applePlays(entry.source), canTranscode: source.canTranscode,
                                     preference: app.settings.unsupportedVideoPlayer, builtInAvailable: builtIn,
                                     appleNeedsCredentials: source.applePlayerNeedsCredentials)
        guard step != .fail else {
            BuiltInPlayer.log.notice("file \(entry.id): nothing here plays it from \(source.displayName, privacy: .public)")
            return .cannotPlay(SourceRoute.failureMessage(canTranscode: source.canTranscode, builtInAvailable: builtIn,
                                                          formatIsApples: SourceRoute.applePlays(entry.source)))
        }
        let access = await Task.detached { await source.beginAccess() }.value
        while let preference = step.preference {
            if let playback = try? await source.playback(for: entry, prefer: preference) {
                BuiltInPlayer.log.notice("file \(entry.id): first \(String(describing: step)) from \(source.displayName, privacy: .public)")
                return .ready(SourceStart(source: source, step: step.served(as: playback.kind), playback: playback, access: access))
            }
            step = SourceRoute.after(failed: step, canTranscode: source.canTranscode, builtInAvailable: builtIn)
        }
        access?.end()
        return .unreachable
    }
}

/// Runs one playback: the app's player screen, progress sync (put.io, or the video's own source), subtitles, next
/// episode, Picture in Picture.
@MainActor
final class PlayerCoordinator {
    static var current: PlayerCoordinator?
    /// The last player's closing save (see `endBeforeProfileSwitch`).
    private static var lastClose: Task<Void, Never>?
    /// A title watched to its end by a player that closed because the next episode was starting (autoplay, Next
    /// Episode): the next player's close asks about it if that player finishes nothing itself (`RatingAsk.onClose`).
    /// When the next player doesn't start after all, it's asked about then (`askHeld`).
    private static var heldForRating = RatingHold<RatingPrompt>()

    let request: PlayerRequest
    private let engine: PlayerEngine
    private let chrome: PlayerChrome
    private let controller: PlayerViewController
    private let session: PlaybackSession
    /// put.io (nil: signed out of it, playing another source's video).
    private let putio: (any PutioService)?
    /// Another source's video: where it streams from, and what plays it now (the original, or the transcode).
    private let source: (any MediaSource)?
    private var sourceStep: SourceStep?
    /// The source heard playback started (once the player is ready); paused since (the next play is a resume).
    private var begun = false
    private var paused = false
    private let app: AppModel
    private let router: Router
    private var progressTask: Task<Void, Never>?
    /// No next-episode card or auto-play (a sleep timer set to "end of episode").
    private var countdownDismissed = false
    /// The user chose Watch Credits: the card comes back when the episode ends.
    private var creditsDismissed = false
    /// Where the credits start (the server's marker, learned timing; the video's chapters come from the engine at
    /// each tick), the hold while the server is asked, and what this play teaches.
    private let creditsTracker = CreditsTracker()
    /// Where the intro is (the server's marker, the video's chapters, TheIntroDB), when Skip Intro shows, and the
    /// once-per-play automatic skip. Looked up once playback has started (`updateIntro`).
    private let introTracker: IntroTracker
    private var introLookedUp = false
    private var introNoticeTask: Task<Void, Never>?
    private var gettingNext: Task<Void, Never>?
    private var appliedLanguages = false
    private var inPictureInPicture = false
    /// Nothing more to try: the failure message is showing.
    private var gaveUp = false
    /// Which player to try next when one fails (nil for a file on this device).
    private let plan: PlaybackPlan?
    /// A folder's security-scoped access, held from before the player opens the file until it's torn down.
    private var sourceAccess: SourceAccess?
    /// Deciding or switching players: no "can't play" handling meanwhile.
    private var routing = true
    private var rememberedSuccess = false
    private var triedOriginalMP4 = false
    /// Waiting for put.io to convert the video (no "can't play" errors meanwhile).
    private var converting = false
    private var conversionTask: Task<Void, Never>?
    private var startSeconds = 0
    private var finished = false
    /// The file was watched before this play (`RatingAsk.reachedWatched`: closing it again in its credits asks nothing).
    private let watchedBefore: Bool
    /// The player is closing because the next episode starts (Next Episode, its countdown, a version of it): no
    /// "How was it?" now; a title finished here is held for the next player's close.
    private var nextStarting = false
    /// Next Episode from its card (in the credits): this one is watched, wherever it stopped.
    private var movedOnFromCredits = false
    /// A title the player before finished (held while this one started): asked about if this play finishes none.
    private var heldFromBefore: RatingPrompt?
    /// Subtitles on the TV during AirPlay (the TV plays the stream itself and never sees the app's drawing). put.io's
    /// streams only.
    private var airPlaySubtitles: AirPlaySubtitleSwitcher?
    private var resignObserver: NSObjectProtocol?

    /// put.io's video (`putio`), or another source's (`source`: its first stream already in hand).
    init(request: PlayerRequest, putio: (any PutioService)?, source start: SourceStart? = nil, app: AppModel, router: Router,
         localURL: URL? = nil) {
        self.request = request
        self.putio = putio
        self.source = start?.source
        self.app = app
        self.router = router
        introTracker = IntroTracker(app: app)
        watchedBefore = app.library.isWatched(fileID: request.file.id)
        // With the entry, a file the library doesn't have yet (played from Files, a new transfer) still shows in
        // Continue Watching as soon as it's been watched a little.
        let entry = app.library.entries.first { $0.id == request.file.id } ?? (request.entry.match != nil ? request.entry : LibraryEntry(
            file: request.file,
            match: request.played.map { LibraryMatch(tmdbID: $0.tmdbID, mediaType: $0.kind, season: request.season,
                                                     episode: request.episode, confidence: 1, title: $0.title) },
            folderName: nil, source: request.entry.source))
        if let start {
            // A folder's file opens only while its access is held (taken in `SourceStart.resolve`).
            sourceAccess = start.access
            // Another source: the original file (Apple's player or the built-in one) or the server's transcode.
            session = PlaybackSession(fileID: request.file.id, resumeFrom: request.resumeFrom, source: start.source, entry: entry,
                                      library: app.library, store: app.store, watchLog: app.watchLog,
                                      sharesWatchState: app.library.followsSharedWatchState, recordsNothing: app.isGuest)
            if start.step == .original(.builtIn),
               let builtIn = BuiltInPlayer.backend(url: start.playback.url, audioLanguage: app.settings.audioLanguage,
                                                   refreshURL: start.playback.refresh, headers: start.playback.builtInHeaders) {
                engine = PlayerEngine(backend: builtIn)
                sourceStep = start.step
            } else {
                engine = PlayerEngine(url: start.playback.url)
                sourceStep = start.step == .hls ? .hls : .original(.apple)
            }
            plan = nil
        } else {
            guard let putio else { preconditionFailure("a put.io video needs put.io") }
            session = PlaybackSession(fileID: request.file.id, resumeFrom: request.resumeFrom, putio: putio,
                                      library: app.library, store: app.store, entry: entry, watchLog: app.watchLog,
                                      sharesWatchState: app.library.followsSharedWatchState, recordsNothing: app.isGuest)
            // Offline copy when downloaded; otherwise put.io's HLS stream in Apple's player, unless the routing picks the
            // built-in player (see start). An original-file download (a video Apple's player can't play) is the built-in
            // player's from the start.
            if let localURL, OfflineDownloader.isOriginalFile(localURL),
               let builtIn = BuiltInPlayer.backend(url: localURL, audioLanguage: app.settings.audioLanguage, refreshURL: nil) {
                engine = PlayerEngine(backend: builtIn)
            } else {
                engine = PlayerEngine(url: localURL ?? session.streamURL)
            }
            plan = localURL == nil ? BuiltInPlayer.plan(fileID: request.file.id, app: app) : nil
        }
        let episode = request.season.map { season in request.episode.map { "Season \(season) · Episode \($0)" } ?? "Season \(season)" }
        chrome = PlayerChrome(title: request.played?.title ?? request.title, subtitle: episode,
                              subtitles: app.subtitleFinder(for: request.subtitleContext, fileSize: request.file.size, entry: entry))

        chrome.playingFromDevice = localURL != nil
        if start == nil, let putio {
            airPlaySubtitles = AirPlaySubtitleSwitcher(engine: engine, finder: chrome.subtitles, putio: putio, fileID: request.file.id,
                                                       plainStream: localURL == nil ? session.streamURL : nil,
                                                       fromDevice: localURL != nil)
            // "Open in put.io" goes out to the web: not from a Kids profile.
            chrome.failureLink = localURL == nil && !app.isKidsActive ? URL(string: "https://app.put.io/files/\(request.file.id)") : nil
        }
        chrome.subtitleStyle = app.settings.subtitleStyle
        chrome.subtitleLanguages = app.settings.subtitleLanguages
        chrome.offersSubtitleSettings = !app.isKidsActive && !app.isGuest
        controller = PlayerViewController(engine: engine, chrome: chrome)
    }

    func start(from seconds: Int, on presenter: UIViewController) {
        // Until it closes, the app's profile doesn't change under it (`finish` → `closeNow`).
        app.playerOpened(ObjectIdentifier(self))
        HouseLights.shared.opened(self)
        // Closed: everything is saved and torn down once it's off the screen, and "How was it?" may ask then.
        chrome.onClose = { [weak self] in
            self?.controller.dismiss(animated: true) { [weak self] in self?.finish() }
        }
        if let item = titleItem {
            chrome.detailsLabel = item.mediaType == .tv ? "Show details" : "Movie details"
            chrome.onDetails = { [weak self] in
                guard let self else { return }
                let router = router
                controller.dismiss(animated: true) { [weak self] in
                    router.showTitle(item)
                    self?.finish()
                }
            }
        }
        chrome.onNext = { [weak self] in self?.playNext() }
        chrome.onWatchCredits = { [weak self] in
            self?.creditsDismissed = true
            self?.creditsTracker.watchCreditsChosen()
            self?.chrome.nextUpCard = .hidden
        }
        chrome.onChooseNextVersion = { [weak self] in self?.chooseNextVersion() }
        chrome.onSkipIntro = { [weak self] in self?.skipIntro() }
        chrome.onStyleChanged = { [weak app] style in app?.updateSubtitleStyle(style) }
        controller.onPiPChanged = { [weak self] active in
            guard let self else { return }
            inPictureInPicture = active
            // Picture in Picture frees the app: get the full-screen player out of the way.
            if active, controller.presentingViewController != nil { controller.dismiss(animated: true) }
        }
        controller.onPiPRestore = { [weak self] completion in
            guard let self, controller.presentingViewController == nil, let presenter = PlayerPresenter.topViewController() else {
                completion(true)
                return
            }
            presenter.present(controller, animated: true) { completion(true) }
        }
        engine.enableNowPlaying(title: chrome.title)
        // Pausing (or reaching the end) saves the position, for put.io and the other devices. Another source also
        // hears when playback goes on again.
        engine.onPause = { [weak self] in
            self?.paused = true
            self?.saveNow()
            self?.reportLights()
        }
        engine.onPlay = { [weak self] in
            self?.resumedNow()
            self?.reportLights()
        }
        startSeconds = seconds
        // Autoplay: the episode just finished by the player before, if this plays the same show and that was moments
        // ago; any other held title is let go.
        heldFromBefore = Self.heldForRating.take(startingShow: titleItem.flatMap { $0.mediaType == .tv ? $0.tmdbID : nil },
                                                 at: Date())
        presenter.present(controller, animated: true)
        Task { [weak self] in await self?.begin() }
        progressTask = Task { [weak self] in await self?.run() }
        // Leaving the app (Home, the app switcher) can suspend it before the next save: save the position now.
        resignObserver = NotificationCenter.default.addObserver(forName: UIApplication.willResignActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
        Task { [weak self] in await self?.findNextUp() }
        Task { await chrome.subtitles?.restore() }
        startCreditsHints()
    }

    private func run() async {
        var waitedForReady = 0
        while !Task.isCancelled, !finished {
            try? await Task.sleep(for: .seconds(1))
            if controller.presentingViewController == nil, !inPictureInPicture {
                finish()
                return
            }
            if converting {
                chrome.conversion = app.conversions.states[request.file.id] ?? chrome.conversion
                continue
            }
            let status = engine.status
            chrome.preparing = status != .ready && !gaveUp
            if routing { continue }
            airPlaySubtitles?.update()
            // A stream switch for AirPlay subtitles handles its own failure (back to the plain stream).
            if airPlaySubtitles?.isSwitching == true { continue }
            if status == .ready {
                waitedForReady = 0
                if !begun {
                    begun = true
                    await session.begin(seconds: engine.position)
                }
                if !appliedLanguages, let apple = engine.backend as? AVPlayerBackend {
                    appliedLanguages = true
                    await apple.applyLanguagePreferences(audioLanguage: app.settings.audioLanguage)
                }
                if !rememberedSuccess {
                    rememberedSuccess = true
                    BuiltInPlayer.log.notice("file \(self.request.file.id): playing with \(self.engine.kind.rawValue)")
                    plan?.succeeded(engine.kind)
                }
            } else if airPlaySubtitles?.handlesFailures != true {
                waitedForReady += 1
            }
            // Apple's player not playing after 20 s: if put.io says the format needs converting, that's why.
            var stuck = false
            if engine.kind == .apple, waitedForReady == 20, plan != nil {
                stuck = await app.conversions.needsConversion(fileID: request.file.id)
            }
            if airPlaySubtitles?.handlesFailures != true, status.isFailed || stuck || (status != .ready && waitedForReady >= 60) {
                waitedForReady = 0
                await handleUnplayable()
            }
            let position = engine.position
            let total = engine.duration
            let start = creditsStart(duration: total)
            // A found start (never the estimate) also counts as the watched point.
            if session.creditsStart != start?.watchedFrom { session.creditsStart = start?.watchedFrom }
            if position > 0 { await session.tick(seconds: position, duration: total) }
            applySleepTimer(position: position, duration: total)
            updateNextUpCard(position: position, duration: total, credits: start)
            if begun { reportLights() }
            updateIntro(position: position, duration: total, ready: status == .ready)
        }
    }

    /// Fades the sound over the last 15 seconds, then pauses. "End of episode" also skips the next-episode countdown.
    private func applySleepTimer(position: Double, duration: Double) {
        guard let timer = chrome.sleepTimer else {
            if engine.volume < 1 { engine.volume = 1 }
            chrome.sleepLabel = nil
            return
        }
        let now = Date()
        chrome.sleepLabel = timer.label(now: now, position: position, duration: duration)
        engine.volume = timer.volume(now: now, position: position, duration: duration)
        if timer.option == .endOfEpisode { countdownDismissed = true }
        if timer.shouldStop(now: now, position: position, duration: duration) {
            engine.pause()
            engine.volume = 1
            chrome.sleepTimer = nil
            chrome.sleepLabel = nil
            chrome.nextUpCard = .hidden
            chrome.controlsVisible = true
        }
    }

    // MARK: Which player

    /// Picks the first player (Apple's on put.io's stream, or the built-in one on the original file when put.io's
    /// codec info says Apple's can't decode it, or it worked here before), then plays from the start point.
    private func begin() async {
        defer { routing = false }
        guard let plan else {
            engine.start(at: Double(startSeconds))
            return
        }
        let step = await plan.firstStep()
        BuiltInPlayer.log.notice("file \(self.request.file.id): first \(String(describing: step)), codecs \(String(describing: plan.verdict))")
        guard !finished else { return }
        if step == .play(.builtIn), await switchToBuiltIn() { return }
        engine.start(at: Double(startSeconds))
    }

    /// The player didn't play the video: the next one. Apple's → the built-in player on the original file → put.io's
    /// conversion (only when put.io says the format needs it) → a message.
    private func handleUnplayable() async {
        guard !gaveUp, !routing else { return }
        if chrome.playingFromDevice {
            giveUp("This download couldn't be played. Remove it and download it again, or stream it from put.io.")
            return
        }
        if let sourceStep {
            await sourceFailed(sourceStep)
            return
        }
        guard let plan else { return }
        routing = true
        defer { routing = false }
        let failed = engine.kind
        var step = await plan.step(afterFailureOf: failed)
        BuiltInPlayer.log.notice("file \(self.request.file.id): \(failed.rawValue) failed (\(String(describing: self.engine.status))), next \(String(describing: step))")
        while !finished {
            switch step {
            case let .play(next):
                let switched = if next == .builtIn { await switchToBuiltIn() } else { switchToApple() }
                if switched { return }
                // Couldn't even set it up (no link from put.io): count it as failed too.
                step = await plan.step(afterFailureOf: next)
            case .convert:
                startConversion()
                return
            case .fail:
                await fallBackOrGiveUp()
                return
            }
        }
    }

    /// Another source's original file didn't play: once more as the server's transcode (H.264/AAC HLS, Apple's
    /// player), or, for a source without one (WebDAV, folders), Apple's player failing goes to the built-in one; then
    /// a message.
    private func sourceFailed(_ failed: SourceStep) async {
        routing = true
        defer { routing = false }
        guard let source else {
            sourceStep = .fail
            if !finished { giveUp(SourceRoute.failureMessage(canTranscode: false, builtInAvailable: true)) }
            return
        }
        let builtInAvailable = BuiltInPlayer.isAvailable
        let next = SourceRoute.after(failed: failed, canTranscode: source.canTranscode, builtInAvailable: builtInAvailable)
        BuiltInPlayer.log.notice("file \(self.request.file.id): \(String(describing: failed)) failed (\(String(describing: self.engine.status))), next \(String(describing: next))")
        let message = SourceRoute.failureMessage(canTranscode: source.canTranscode, builtInAvailable: builtInAvailable,
                                                 formatIsApples: SourceRoute.applePlays(request.entry.source))
        guard let preference = next.preference, let playback = try? await source.playback(for: request.entry, prefer: preference),
              !finished else {
            sourceStep = .fail
            if !finished { giveUp(message) }
            return
        }
        let step = next.served(as: playback.kind)
        if step == .original(.builtIn) {
            guard let builtIn = BuiltInPlayer.backend(url: playback.url, audioLanguage: app.settings.audioLanguage,
                                                      refreshURL: playback.refresh, headers: playback.builtInHeaders) else {
                sourceStep = .fail
                giveUp(message)
                return
            }
            sourceStep = step
            engine.switchTo(builtIn, at: resumePoint)
        } else {
            sourceStep = step == .hls ? .hls : .original(.apple)
            engine.switchTo(AVPlayerBackend(url: playback.url), at: resumePoint)
            appliedLanguages = false
        }
        rememberedSuccess = false
        chrome.failure = nil
    }

    /// The built-in player on the original file (put.io's download link; refreshed when it expires).
    private func switchToBuiltIn() async -> Bool {
        guard let putio else { return false }
        let fileID = request.file.id
        guard let original = try? await putio.originalURL(fileID: fileID), !finished,
              let builtIn = BuiltInPlayer.backend(url: original, audioLanguage: app.settings.audioLanguage,
                                                  refreshURL: { try? await putio.originalURL(fileID: fileID) }) else { return false }
        engine.switchTo(builtIn, at: resumePoint)
        rememberedSuccess = false
        chrome.failure = nil
        return true
    }

    private func switchToApple() -> Bool {
        airPlaySubtitles?.plainStream = session.streamURL
        engine.switchTo(AVPlayerBackend(url: session.streamURL), at: resumePoint)
        appliedLanguages = false
        rememberedSuccess = false
        return true
    }

    /// Where a new player starts: where this one got to, or where playback was meant to start.
    private var resumePoint: Double { max(engine.position, Double(startSeconds)) }

    /// Nothing else to try. An MP4 put.io doesn't stream yet may still play from the original file in Apple's player.
    private func fallBackOrGiveUp() async {
        if !triedOriginalMP4, request.file.contentType == "video/mp4", let putio,
           let original = try? await putio.originalURL(fileID: request.file.id) {
            triedOriginalMP4 = true
            // Not an HLS stream: AirPlay plays the file as it is, without subtitles.
            airPlaySubtitles?.plainStream = nil
            engine.switchTo(AVPlayerBackend(url: original), at: resumePoint)
            return
        }
        giveUp("This video isn't ready to stream yet. Try again in a few minutes.")
    }

    private func giveUp(_ message: String) {
        gaveUp = true
        chrome.preparing = false
        chrome.failure = message
    }

    /// put.io converts the video for Apple devices (the player shows how far), then Apple's player plays it from where
    /// it was meant to start. The last resort: only after the built-in player couldn't play it either (or with
    /// "Convert" chosen as the player for unsupported videos in Settings). The wait runs on its own, so closing the player is never held up by it (the
    /// conversion carries on at put.io and shows again when the video is reopened).
    private func startConversion() {
        guard !converting, !finished else { return }
        converting = true
        engine.pause()
        chrome.preparing = false
        chrome.failure = nil
        chrome.conversion = app.conversions.states[request.file.id] ?? .queued
        let app = app, fileID = request.file.id
        conversionTask = Task { [weak self] in
            let ok = await app.conversions.makePlayable(fileID: fileID)
            guard let self, !self.finished, !Task.isCancelled else { return }
            self.conversionDone(ok)
        }
    }

    private func conversionDone(_ ok: Bool) {
        converting = false
        conversionTask = nil
        chrome.conversion = nil
        if ok {
            _ = switchToApple()
        } else {
            giveUp("put.io couldn't convert this video for Apple devices. Try another version of it.")
        }
    }

    /// Ends this playback now (another video is starting): the Picture in Picture window closes, the position is
    /// saved, the player is torn down. Closing PiP doesn't bring this player back on screen.
    func end() {
        guard !finished else { return }
        controller.onPiPRestore = { $0(true) }
        controller.onPiPChanged = { _ in }
        controller.stopPictureInPicture()
        if controller.presentingViewController != nil { controller.dismiss(animated: false) }
        // Another video starts (or the profile changes): nothing is asked now.
        finish(closing: false)
    }

    /// `closing`: the viewer closed the player (it's off the screen now), so "How was it?" may ask.
    private func finish(closing: Bool = true) {
        guard !finished else { return }
        finished = true
        // Before the player's torn down: where it stopped.
        let finishedTitle = reachedWatchedInThisPlay ? ratingPrompt : nil
        progressTask?.cancel()
        gettingNext?.cancel()
        conversionTask?.cancel()
        creditsTracker.cancel()
        introTracker.cancel()
        introNoticeTask?.cancel()
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        engine.onPause = nil
        engine.onPlay = nil
        HouseLights.shared.director.closed(self)
        learnCredits(pressedNext: false)
        closeNow()
        airPlaySubtitles?.tearDown()
        engine.tearDown()
        sourceAccess?.end()
        sourceAccess = nil
        if router.player?.id == request.id { router.player = nil }
        if Self.current === self { Self.current = nil }
        askHowItWas(finished: finishedTitle, closing: closing)
    }

    // MARK: How was it?

    /// The movie or episode this play is (nil: a file that isn't matched).
    private var ratingPrompt: RatingPrompt? {
        guard let item = titleItem else { return nil }
        return RatingPrompt(item: item, season: request.season ?? request.entry.match?.season,
                            episode: request.episode ?? request.entry.match?.episode, profile: app.profiles.activeID)
    }

    /// This play took the title to its watched point (not just closed again in the credits of one watched before).
    private var reachedWatchedInThisPlay: Bool {
        RatingAsk.reachedWatched(sessionSawWatched: session.reachedWatched || movedOnFromCredits, position: engine.position,
                                 duration: engine.duration, creditsStart: session.creditsStart,
                                 startedAt: Double(startSeconds), watchedBefore: watchedBefore)
    }

    /// Asks "How was it?" about the last title finished, now that the player is off the screen; while the next
    /// episode starts, holds it for that player's close instead. Once per title and profile on this device, only
    /// with the setting on and no rating yet (`AppModel.shouldAskToRate`).
    private func askHowItWas(finished: RatingPrompt?, closing: Bool) {
        let step = RatingAsk.onClose(finished: finished, held: heldFromBefore, nextStarting: nextStarting || !closing)
        heldFromBefore = nil
        if let hold = step.hold { Self.heldForRating.hold(hold, show: hold.season != nil ? hold.item.tmdbID : nil, at: Date()) }
        if let ask = step.ask { Self.ask(ask, app: app, router: router) }
        // Closed for the next episode, which isn't on its way anymore (its resume prompt already cancelled), or is
        // chosen in a list first (its versions): asked about now, or once that list has closed.
        if closing, nextStarting { Self.askHeld(app: app, router: router) }
    }

    /// The next episode isn't starting after all (its resume prompt was cancelled, its versions closed without
    /// playing, its stream couldn't be had): the title held for it is asked about now.
    static func askHeld(app: AppModel, router: Router) {
        guard current == nil, router.player == nil, let held = heldForRating.release(at: Date()) else { return }
        ask(held, app: app, router: router)
    }

    /// Shows "How was it?" (only to the profile it was asked for, and if `AppModel.shouldAskToRate` allows it), or,
    /// while something else is presented over the app (Settings, Versions, Fix Match, Add Source: a second sheet
    /// wouldn't show), once that has closed (`MainView`). Never a prompt set that isn't on the screen.
    private static func ask(_ prompt: RatingPrompt, app: AppModel, router: Router) {
        // Asked for another profile than the one now active (switched since): not this one's card, not even briefly.
        guard RatingAsk.isStillFor(askedFor: prompt.profile, active: app.profiles.activeID),
              app.shouldAskToRate(key: prompt.key) else { return }
        if canShowRatingNow(app: app, router: router, playerAsked: false) {
            router.ratingPrompt = prompt
        } else {
            router.ratingWaiting = prompt
        }
    }

    /// Nothing is over the app (a sheet, Who's watching?, a player): the card can show. `playerAsked`: a video asked
    /// for but not playing yet (its resume prompt) counts as a player too, for a card that waited.
    static func canShowRatingNow(app: AppModel, router: Router, playerAsked: Bool = true) -> Bool {
        let presented = PlayerPresenter.rootPresents || router.presentsSomething || router.picking || app.needsPicker
            || app.showsProfilesLoading
        return RatingAsk.canShowNow(somethingPresented: presented,
                                    playerOpen: current != nil || (playerAsked && router.player != nil))
    }

    /// Saves where playback is now (in the library at once, then to put.io), finishing even if the app is leaving.
    private func saveNow() {
        let position = engine.position
        let duration = engine.duration
        guard position > 0 else { return }
        let session = session
        BackgroundSave.run("Save playback position") { await session.finish(seconds: position, duration: duration) }
    }

    /// The last save as the player closes (another source also hears playback stopped), then the active profile's.
    private func closeNow() {
        let position = engine.position
        let duration = engine.duration
        // Another source always hears playback stopped once it started; put.io only saves a position that's been reached.
        let sourceBegun = !request.entry.isPutio && begun
        let saves = sourceBegun || position > 0
        let closeAt = sourceBegun ? max(position, Double(startSeconds)) : position
        let session = session
        let app = app
        let player = ObjectIdentifier(self)
        Self.lastClose = BackgroundSave.run("Save playback position") {
            if saves { await session.close(seconds: closeAt, duration: duration) }
            app.playerClosed(player)
            // The profile has where it was left (and the subtitles picked) now, not at the next 30-second check.
            await app.saveActiveProfileIfChanged()
        }
    }

    /// Ends a video still playing (in Picture in Picture) and waits for its last save: switching profiles before it
    /// lands would put its position in the next profile.
    static func endBeforeProfileSwitch() async {
        current?.end()
        // A title held for "How was it?" is the profile's before: the next one isn't asked about it.
        heldForRating.drop()
        guard let close = lastClose else { return }
        // Its local save is done at once; put.io's copy can wait on the network (offline: until the request gives
        // up), so the switch waits 3 seconds at most. The save itself carries on.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await close.value }
            group.addTask { try? await Task.sleep(for: .seconds(3)) }
            await group.next()
            group.cancelAll()
        }
    }

    /// Playing again after a pause: another source hears it isn't paused anymore.
    private func resumedNow() {
        guard paused, begun, !finished else { return }
        paused = false
        let position = engine.position
        let duration = engine.duration
        let session = session
        Task { await session.resumed(seconds: position, duration: duration) }
    }

    /// House Lights follow what the player does (engine reports "playing" while it buffers too).
    private func reportLights() {
        guard !finished else { return }
        let duration = engine.duration
        HouseLights.shared.director.report(HouseLightsDirector.phase(position: engine.position, duration: duration,
                                                                     isPlaying: engine.isPlaying,
                                                                     credits: creditsStart(duration: duration)), by: self)
    }

    // MARK: Credits

    /// An episode (of a show with a TMDB id, or with its season and episode known): its credits are estimated as an
    /// episode's and learned per show.
    private var isEpisode: Bool {
        (request.season != nil && request.episode != nil) || showTMDBID != nil
    }

    /// The show this episode belongs to, which learned credits timing is kept under.
    private var showTMDBID: Int? {
        if let played = request.played { return played.kind == .tv ? played.tmdbID : nil }
        if let match = request.entry.match, match.mediaType == .tv { return match.tmdbID }
        return nil
    }

    /// The learned timing at once; the server's marker when it answers (playback doesn't wait for it).
    private func startCreditsHints() {
        creditsTracker.start(source: source, entry: request.entry,
                      learned: showTMDBID.flatMap { app.creditsMemory.learnedLength(showTMDBID: $0) },
                      isEpisode: isEpisode, demoStart: DemoMode.creditsAt)
    }

    /// Where the credits start now: the server's marker, the video's chapters, learned timing or an estimate.
    private func creditsStart(duration: Double) -> CreditsStart? {
        creditsTracker.resolve(duration: duration, chapters: engine.chapters)
    }

    /// Learns where this show's credits start from where the viewer left an episode (`CreditsTracker.learn`: once
    /// per play, and only when the play teaches anything).
    private func learnCredits(pressedNext: Bool) {
        guard let show = showTMDBID else { return }
        let position = engine.position, duration = engine.duration
        guard let sample = creditsTracker.learn(position: position, duration: duration, chapters: engine.chapters,
                                         playStartedAt: Double(startSeconds), pressedNext: pressedNext) else { return }
        app.creditsMemory.record(showTMDBID: show, position: sample, duration: duration)
    }

    // MARK: Intro

    /// Each tick: once playing (the length known by then, for TheIntroDB and the half-length check), the intro is
    /// looked up; then Skip Intro shows inside it, or with Settings → Skip intros automatically, the first time
    /// playback is inside it, it's skipped once and "Intro skipped" shows for 3 s.
    private func updateIntro(position: Double, duration: Double, ready: Bool) {
        if !introLookedUp, ready {
            introLookedUp = true
            introTracker.start(source: source, entry: request.entry, showTMDBID: showTMDBID,
                               season: request.season ?? request.entry.match?.season,
                               episode: request.episode ?? request.entry.match?.episode,
                               duration: duration > 0 ? duration : nil, demo: DemoMode.introRange)
        }
        introTracker.resolve(duration: duration, chapters: engine.chapters)
        // Until the seek to the starting point has landed, Apple's player reports 0: nothing is offered or skipped from
        // there (an automatic skip would undo the resume).
        guard engine.startLanded else {
            if chrome.skipIntroOffered { chrome.skipIntroOffered = false }
            return
        }
        switch introTracker.update(position: position, autoSkip: app.settings.skipIntros) {
        case .none:
            if chrome.skipIntroOffered { chrome.skipIntroOffered = false }
        case .offer:
            if !chrome.skipIntroOffered { chrome.skipIntroOffered = true }
        case let .autoSkip(to: end):
            chrome.skipIntroOffered = false
            engine.seek(to: end)
            showIntroSkipped()
        }
    }

    /// Skip Intro: to the intro's end. It shows again if the viewer goes back into the intro.
    private func skipIntro() {
        guard let range = introTracker.range else { return }
        introTracker.skipped()
        chrome.skipIntroOffered = false
        engine.seek(to: range.end)
    }

    private func showIntroSkipped() {
        chrome.introSkippedNotice = true
        introNoticeTask?.cancel()
        introNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.chrome.introSkippedNotice = false
        }
    }

    // MARK: Next episode

    /// What comes after this episode, from TMDB, wherever playback started.
    private func findNextUp() async {
        guard let played = request.played, played.kind == .tv, let season = request.season, let episode = request.episode else { return }
        let next = await NextUpFinder.find(tmdbID: played.tmdbID, season: season, episode: episode, catalog: app.catalog,
                                           library: app.library)
        // Not in a library and nothing to get it with: no next-episode card.
        let offered = next.flatMap { $0.isInPutio || app.canGet ? $0 : nil }
        chrome.nextUp = offered
        chrome.nextLabel = offered?.label
    }

    /// The card shows when the credits start (or at the end after Watch Credits), and hides if you seek back.
    private func updateNextUpCard(position: Double, duration: Double, credits: CreditsStart?) {
        chrome.nextUpAutoplay = app.settings.autoPlayNextEpisode && !countdownDismissed
        if let next = chrome.nextUp, !next.isInPutio, chrome.nextUpGetting == nil {
            let resolved = next.resolved(in: app.library)
            if resolved != next { chrome.nextUp = resolved }
        }
        guard chrome.nextUp != nil, duration > 0, let credits, !countdownDismissed || chrome.nextUpGetting != nil else {
            if chrome.nextUpCard != .hidden { chrome.nextUpCard = .hidden }
            return
        }
        let remaining = duration - position
        let inCredits = creditsTracker.inCredits(position: position, start: credits)
        let state: NextUpCardState
        if remaining < 1.5 {
            state = .end
        } else if inCredits {
            state = creditsDismissed && chrome.nextUpGetting == nil ? .hidden : .credits
        } else {
            creditsDismissed = false
            state = chrome.nextUpGetting != nil ? .credits : .hidden
        }
        if chrome.nextUpCard != state { chrome.nextUpCard = state }
    }

    /// In put.io: play it. Not yet: send the best version to put.io and play it as soon as it's ready.
    /// The movie or show being played (from the library when it knows the file, with its artwork).
    private var titleItem: CatalogItem? {
        if let item = app.library.entries.first(where: { $0.id == request.file.id })?.titleItem { return item }
        return request.played.map { CatalogItem(tmdbID: $0.tmdbID, mediaType: $0.kind, title: $0.title) }
    }

    private func playNext() {
        guard let next = chrome.nextUp else { return }
        learnCredits(pressedNext: true)
        // From the Next Episode card (the credits, or its countdown): this one is watched, wherever it stopped.
        if chrome.nextUpCard != .hidden {
            movedOnFromCredits = true
            let session = session, position = engine.position, duration = engine.duration
            BackgroundSave.run("Save playback position") { await session.markWatched(seconds: position, duration: duration) }
        }
        if let entry = next.entry {
            let app = app, router = router
            nextStarting = true
            controller.dismiss(animated: true) {
                router.play(entry, resumeFrom: app.library.resumeSeconds(for: entry))
            }
            return
        }
        guard gettingNext == nil, let query = next.query else {
            if next.query == nil { chrome.nextUpGetting = .failed("Couldn't look this episode up. Try from the show's page.") }
            return
        }
        chrome.nextUpGetting = .searching
        gettingNext = Task { [weak self] in
            guard let self else { return }
            var result = await app.smartGet(query, target: next.target)
            // No asking mid-movie: a weak episode is taken as before; a missing one points to its season.
            if case let .seasonOffer(offer) = result, let episode = offer.episode {
                result = await app.send(episode, target: next.target)
            }
            switch result {
            case .sent, .already(.downloading):
                await waitForNext(next)
            case .already(.inPutio):
                chrome.nextUpGetting = .failed(AlreadyAdded.inPutio.userMessage)
            case let .noMatch(reason):
                chrome.nextUpGetting = .failed(reason.message)
            case let .seasonOffer(offer):
                chrome.nextUpGetting = .failed(offer.elsewhereNote)
            case let .failed(error):
                chrome.nextUpGetting = .failed(error.getMessage)
            }
            gettingNext = nil
        }
    }

    private func waitForNext(_ next: NextUp) async {
        while !Task.isCancelled, !finished {
            if let transfer = app.transfers.latest(tmdbID: next.target.tmdbID, season: next.season, episode: next.episode) {
                if transfer.playableFile != nil {
                    let router = router
                    nextStarting = true
                    controller.dismiss(animated: true) { router.play(transfer) }
                    return
                }
                if case .failed = transfer.phase {
                    chrome.nextUpGetting = .failed("put.io couldn't download this version.")
                    return
                }
                chrome.nextUpGetting = .downloading(percent: transfer.percent)
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func chooseNextVersion() {
        guard let next = chrome.nextUp, let query = next.query else { return }
        var note: String?
        if case let .failed(message)? = chrome.nextUpGetting { note = message }
        let router = router
        // Choosing the next episode's version: no "How was it?" over that list.
        nextStarting = true
        controller.dismiss(animated: true) {
            router.versions = VersionsRequest(query: query, target: next.target, playNow: [], note: note)
        }
    }

}
