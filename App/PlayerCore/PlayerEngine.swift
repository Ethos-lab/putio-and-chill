import AMDBKit
import AVFoundation
import MediaPlayer
import Observation
import UIKit

/// Playback state for the app's own player controls, whichever player plays: Apple's or the built-in one (see
/// PlayerBackend). Publishes what the controls draw, passes their commands on, and can switch players mid-way
/// (Apple's failed: the built-in player takes over at the same position). Also feeds Lock Screen / Control Center
/// "Now Playing".
@Observable @MainActor
final class PlayerEngine {
    private(set) var backend: any PlayerBackend
    var kind: PlaybackEngineKind { backend.kind }

    // Reported by the backend.
    private(set) var isPlaying = false
    private(set) var isBuffering = true
    var position: Double = 0 {
        didSet { if !startLanded, position >= startTarget - 1 { startLanded = true } }
    }
    /// The seek to `start(at:)`'s point has landed. Until then Apple's player still reports 0, so nothing acts on the
    /// position (an automatic intro skip from there would undo the resume). Also true once the position reaches the
    /// point, so a seek that never reports back can't hold it false.
    private(set) var startLanded = true
    @ObservationIgnored private var startTarget = 0.0
    var duration: Double = 0
    var buffered: Double = 0
    var presentationSize: CGSize = .zero
    var status: PlayerStatus = .loading
    var audioTracks: [PlayerAudioTrack] = []
    var currentAudioID: String?
    /// Subtitle tracks inside the file (built-in player), and the one showing.
    var embeddedSubtitles: [PlayerSubtitleTrack] = []
    var embeddedSubtitleID: Int?
    var embeddedSubtitle: EmbeddedSubtitle?
    /// Shown on the picture while AirPlay can't do everything: the built-in player sends only the sound, or a
    /// subtitle can't reach the TV.
    var airPlayNotice: String?
    /// AirPlay video (or a cable to a TV) shows the picture: the TV plays the stream itself, so it never sees the
    /// subtitles the app draws (Apple's player only).
    var isExternalPlayback = false
    /// How subtitles reach the screen now; the app doesn't draw what the TV draws.
    var airPlaySubtitleRoute: AirPlaySubtitleRoute = .appDrawn
    /// What the subtitles menu says about AirPlay (the TV's caption style, timing), nil when not on AirPlay.
    var airPlaySubtitleNote: String?
    /// The video's own chapters, when the player can read them (the built-in player's file; Apple's player on a file,
    /// not an HLS stream). Credits detection looks for the credits among them.
    var chapters: [ChapterMark] = []

    /// Speed used whenever playback runs.
    var rate: Float = 1 {
        didSet {
            backend.setRate(rate, playing: isPlaying)
            updateNowPlaying()
        }
    }
    /// The sleep timer fades the sound out with this.
    var volume: Float = 1 { didSet { backend.volume = volume } }

    /// Playback stopped (the user paused, or it ended): a moment to save the position.
    @ObservationIgnored var onPause: (() -> Void)?
    /// Playback started or went on (after a pause, or buffering).
    @ObservationIgnored var onPlay: (() -> Void)?
    /// The player changed (the screen swaps the picture and rebuilds Picture in Picture).
    @ObservationIgnored var onBackendChanged: (() -> Void)?
    /// The picture's layer changed within the same player (the built-in one moved to its software path).
    @ObservationIgnored var onPictureSourceChanged: (() -> Void)?
    @ObservationIgnored private var nowPlayingTitle: String?
    /// When `togglePlay` last ran.
    @ObservationIgnored private var lastToggle = Date.distantPast
    /// This engine's own handlers on the shared remote commands, so tearing down removes only these. Two engines
    /// overlap for a moment on Next Episode (the new one starts before the old one's loop notices it closed) and
    /// whenever a trailer closes over a video in Picture in Picture; wiping every target then left the lock screen,
    /// Control Center and AirPods controls dead for the video still playing.
    @ObservationIgnored private var commandTargets: [(command: MPRemoteCommand, target: Any)] = []
    /// The engine whose video the lock screen shows: the newest one to enable Now Playing. Only it writes the
    /// Now Playing info, and only it clears it when it goes away.
    @ObservationIgnored private static weak var nowPlayingOwner: PlayerEngine?

    init(backend: any PlayerBackend) {
        self.backend = backend
        backend.attach(to: self)
    }

    /// Apple's player on `url` (put.io's stream or a downloaded HLS copy).
    convenience init(url: URL) { self.init(backend: AVPlayerBackend(url: url)) }

    func tearDown() {
        backend.tearDown()
        for (command, target) in commandTargets { command.removeTarget(target) }
        commandTargets = []
        if Self.nowPlayingOwner === self {
            Self.nowPlayingOwner = nil
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        }
    }

    // MARK: Controls

    func start(at seconds: Double) {
        position = seconds
        startTarget = seconds
        startLanded = seconds <= 0
        backend.start(at: seconds, rate: rate)
    }

    func play() { backend.play(rate: rate) }
    func pause() { backend.pause() }
    /// The app's own Play/Pause (a button, the remote's press). Remembered, so the same press arriving again as a
    /// system command a moment later (`echoesToggle`) isn't obeyed twice.
    func togglePlay() {
        lastToggle = Date()
        isPlaying ? pause() : play()
    }

    /// A system play/pause right after the app's own toggle: the same press heard twice (some remotes send both a
    /// button press and a media key). Obeyed, it would undo the toggle.
    private var echoesToggle: Bool { Date().timeIntervalSince(lastToggle) < 0.5 }

    func seek(to seconds: Double) {
        let target = max(0, duration > 0 ? min(seconds, duration - 1) : seconds)
        position = target
        backend.seek(to: target) { [weak self] in self?.updateNowPlaying() }
    }

    func skip(by seconds: Double) { seek(to: position + seconds) }

    func selectAudio(id: String) {
        backend.selectAudio(id: id)
        currentAudioID = id
    }

    func selectEmbeddedSubtitle(id: Int?) {
        backend.selectEmbeddedSubtitle(id: id)
        embeddedSubtitleID = id
        if id == nil { embeddedSubtitle = nil }
    }

    func setFill(_ fill: Bool) { backend.setFill(fill) }

    /// Another player takes over (Apple's couldn't play it) from `seconds`, playing if this one was meant to.
    func switchTo(_ next: any PlayerBackend, at seconds: Double) {
        backend.tearDown()
        backend = next
        isPlaying = false
        isBuffering = true
        status = .loading
        presentationSize = .zero
        buffered = 0
        audioTracks = []
        currentAudioID = nil
        embeddedSubtitles = []
        embeddedSubtitleID = nil
        embeddedSubtitle = nil
        airPlayNotice = nil
        isExternalPlayback = false
        airPlaySubtitleRoute = .appDrawn
        airPlaySubtitleNote = nil
        chapters = []
        next.attach(to: self)
        next.volume = volume
        onBackendChanged?()
        start(at: seconds)
    }

    // MARK: Reports from the backend

    func report(playing: Bool, buffering: Bool) {
        if !playing, isPlaying { onPause?() }
        if playing, !isPlaying { onPlay?() }
        if isPlaying != playing { isPlaying = playing }
        if isBuffering != buffering { isBuffering = buffering }
        updateNowPlaying()
    }

    /// The player is at `start(at:)`'s point (its seek finished, landed or not, or the file opened there).
    func reportStartLanded() {
        if !startLanded { startLanded = true }
    }

    func reportDuration(_ seconds: Double) {
        guard seconds.isFinite, seconds > 0, seconds != duration else { return }
        duration = seconds
        updateNowPlaying()
    }

    // MARK: Now Playing

    /// Lock Screen / Control Center show this engine's video from now on, until another engine takes over or this
    /// one is torn down.
    func enableNowPlaying(title: String) {
        nowPlayingTitle = title
        Self.nowPlayingOwner = self
        if commandTargets.isEmpty {
            let center = MPRemoteCommandCenter.shared()
            center.skipForwardCommand.preferredIntervals = [10]
            center.skipBackwardCommand.preferredIntervals = [10]
            commandTargets = [
                (center.playCommand, center.playCommand.addTarget { [weak self] _ in
                    MainActor.assumeIsolated { if self?.echoesToggle == false { self?.play() } }
                    return .success
                }),
                (center.pauseCommand, center.pauseCommand.addTarget { [weak self] _ in
                    MainActor.assumeIsolated { if self?.echoesToggle == false { self?.pause() } }
                    return .success
                }),
                (center.togglePlayPauseCommand, center.togglePlayPauseCommand.addTarget { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self, !self.echoesToggle else { return }
                        self.isPlaying ? self.pause() : self.play()
                    }
                    return .success
                }),
                (center.skipForwardCommand, center.skipForwardCommand.addTarget { [weak self] _ in
                    MainActor.assumeIsolated { self?.skip(by: 10) }
                    return .success
                }),
                (center.skipBackwardCommand, center.skipBackwardCommand.addTarget { [weak self] _ in
                    MainActor.assumeIsolated { self?.skip(by: -10) }
                    return .success
                }),
                (center.changePlaybackPositionCommand, center.changePlaybackPositionCommand.addTarget { [weak self] event in
                    guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
                    MainActor.assumeIsolated { self?.seek(to: event.positionTime) }
                    return .success
                }),
            ]
        }
        updateNowPlaying()
    }

    private func updateNowPlaying() {
        // An engine on its way out (the previous episode, a trailer) never overwrites the current video's info.
        guard let nowPlayingTitle, Self.nowPlayingOwner === self else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: nowPlayingTitle,
            MPMediaItemPropertyPlaybackDuration: duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: position,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? Double(rate) : 0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.video.rawValue,
        ]
    }
}
