import AMDBCore
import AMDBKit
import AVFoundation
import os

/// Gets subtitles onto the TV during AirPlay. On the device the app draws subtitles over a subtitle-free stream, but
/// with AirPlay video the TV fetches and plays the stream itself and never sees that drawing. So while AirPlay is on
/// and a subtitle is picked, the player switches (same position, a short rebuffer) to a stream that carries it:
/// put.io's stream behind a playlist this device serves, whose only subtitle is the pick and whose defaults (subtitle
/// and audio) are what plays, so the TV and this device agree on the tracks (third-party TVs stall when they don't).
/// Without a local network, put.io's own stream with the track, for put.io subtitles. The TV gets it once it plays the
/// stream it has (`ReceiverSettle`): handed over while the TV is still starting, as when AirPlay has just begun, it's
/// lost on third-party TVs. When AirPlay ends, it goes back
/// to the plain stream and the app's own drawing, so style and timing work again. Runs once a second from the
/// player's loop.
@MainActor
final class AirPlaySubtitleSwitcher {
    /// DEBUG: `-forceExternalPlayback` acts as if AirPlay were on, so the simulator (which can't AirPlay) runs the
    /// same switch, and logs what the TV would get. `-forceExternalPlaybackSeconds N` turns it off again after N
    /// seconds (AirPlay ending); `-forceExternalPlaybackAfter N` turns it on after N seconds (AirPlay beginning).
    static var forcesExternalPlayback: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if let index = arguments.firstIndex(of: "-forceExternalPlaybackSeconds"), index + 1 < arguments.count,
           let seconds = Double(arguments[index + 1]) {
            return Date().timeIntervalSince(launched) < seconds
        }
        if let index = arguments.firstIndex(of: "-forceExternalPlaybackAfter"), index + 1 < arguments.count,
           let seconds = Double(arguments[index + 1]) {
            return Date().timeIntervalSince(launched) >= seconds
        }
        return arguments.contains("-forceExternalPlayback")
        #else
        false
        #endif
    }

    #if DEBUG
    private static let launched = Date()
    #endif

    static let log = Logger(subsystem: "app.amdb", category: "airplay")

    private let engine: PlayerEngine
    private let finder: SubtitleFinder?
    private let putio: any PutioService
    private let fileID: Int64
    private let fromDevice: Bool
    /// put.io's subtitle-free HLS stream; nil while Apple's player plays something else (the original MP4).
    var plainStream: URL?
    /// Switching streams: the player's "can't play" handling waits.
    private(set) var isSwitching = false
    /// The TV is on a stream with subtitles: if it fails, this goes back to the plain stream itself, so the player's
    /// "can't play" handling (which may move to the built-in player, sound only over AirPlay) stays out of it.
    var handlesFailures: Bool { isSwitching || current.drawnByReceiver }

    /// What the current stream carries.
    private var current: AirPlaySubtitleRoute = .appDrawn
    private var backendID: ObjectIdentifier?
    /// Seconds AirPlay has looked off: it flickers off for a moment while the TV loads a new stream.
    private var offSeconds = 0
    private var wasAirPlay = false
    /// Whether the TV has settled into the stream it has; a stream with a subtitle waits until it has.
    private var settle = ReceiverSettle()
    /// A stream with a subtitle that didn't play: not tried again until the pick changes.
    private var failed: AirPlaySubtitleRoute?
    /// Watches a subtitle stream once it plays (see startWatchdog).
    private var watchdog: Task<Void, Never>?
    private var itemFailureObserver: NSObjectProtocol?
    /// The subtitle stream's item gave up (failed to play to the end).
    private var itemFailed = false
    private let server = LocalHLSServer()
    #if DEBUG
    private var legibleLog: LegibleLog?
    #endif

    init(engine: PlayerEngine, finder: SubtitleFinder?, putio: any PutioService, fileID: Int64, plainStream: URL?, fromDevice: Bool) {
        self.engine = engine
        self.finder = finder
        self.putio = putio
        self.fileID = fileID
        self.plainStream = plainStream
        self.fromDevice = fromDevice
    }

    func tearDown() {
        stopWatchdog()
        server.stop()
    }

    func update() {
        guard let apple = engine.backend as? AVPlayerBackend else {
            // The built-in player: AirPlay sends only the sound, and it says so itself.
            reset()
            return
        }
        if backendID != ObjectIdentifier(apple) {
            // A new Apple player starts on the plain stream.
            backendID = ObjectIdentifier(apple)
            current = .appDrawn
            failed = nil
            settle = ReceiverSettle()
        }
        // While the TV reloads a stream the external-playback flag can drop for a while; the sound still going to
        // AirPlay keeps a subtitle stream on the TV instead of switching it back and forth.
        let airPlayNow = engine.isExternalPlayback || Self.forcesExternalPlayback
            || (current.drawnByReceiver && AVPlayerBackend.audioRoutedToAirPlay)
        if airPlayNow, !wasAirPlay {
            // AirPlay just began: the TV is starting the stream now.
            settle = ReceiverSettle()
            #if DEBUG
            if Self.forcesExternalPlayback { debugLog("AirPlay on at \(String(format: "%.1f", engine.position))") }
            #endif
        }
        wasAirPlay = airPlayNow
        let settled = settle.tick(position: engine.position, playing: engine.isPlaying, buffering: engine.isBuffering)
        offSeconds = airPlayNow ? 0 : offSeconds + 1
        let airPlay = airPlayNow || (current.drawnByReceiver && offSeconds < 3)

        var route = AirPlaySubtitleRoute.decide(externalPlayback: airPlay, appleEngine: true, choice: finder?.choice,
                                                hasText: finder?.isShowing == true, fromDevice: fromDevice,
                                                localNetwork: airPlay && LocalNetworkAddress.current() != nil)
        if route.drawnByReceiver, plainStream == nil { route = .appDrawn }
        if let failed {
            if route == failed { route = .unavailable(.failed) } else { self.failed = nil }
        }
        publish(route, airPlay: airPlay)

        guard !isSwitching, Self.stream(route) != Self.stream(current) else { return }
        // A stream with the subtitle handed to a TV still starting the one it has would leave it on that one, without
        // the subtitle (onn/Roku): it waits until the TV plays. Back to the plain stream never waits.
        guard settled || !route.drawnByReceiver else { return }
        Self.log.notice("file \(self.fileID): switching \(Self.stream(self.current), privacy: .public) → \(Self.stream(route), privacy: .public) (external \(self.engine.isExternalPlayback, privacy: .public), audio to AirPlay \(AVPlayerBackend.audioRoutedToAirPlay, privacy: .public))")
        isSwitching = true
        Task { await self.switchStream(to: route, on: apple) }
    }

    // MARK: Switching

    private func switchStream(to route: AirPlaySubtitleRoute, on apple: AVPlayerBackend) async {
        defer { isSwitching = false }
        stopWatchdog()
        let playing = engine.isPlaying || engine.status == .loading
        let choice = finder?.choice
        // The TV keeps playing the current stream until the next one, with its subtitle already on, is ready to hand over.
        guard let url = await streamURL(for: route, choice: choice, apple: apple), engine.backend === apple else {
            if route.drawnByReceiver { fail(route, playing: playing) }
            return
        }
        let position = engine.position
        Self.log.notice("file \(self.fileID): AirPlay subtitles \(String(describing: route), privacy: .public)")
        #if DEBUG
        debugLog("switch to \(Self.stream(route)) at \(String(format: "%.1f", position))")
        #endif
        apple.replace(with: AVPlayerItem(url: url), at: position, rate: engine.rate, playing: playing, forTV: route.drawnByReceiver)
        current = route
        settle = ReceiverSettle()
        guard route.drawnByReceiver else {
            server.stop()
            return
        }
        // Ready (or not) within 30 s; a stream that doesn't play goes back to the plain one.
        var waited = 0
        while engine.status == .loading, engine.backend === apple, waited < 60 {
            try? await Task.sleep(for: .milliseconds(500))
            waited += 1
        }
        guard engine.backend === apple, current == route else { return }
        guard engine.status == .ready else {
            // The user may have paused during the wait; a stream that failed outright can't say, so what was
            // meant before the switch counts.
            Self.log.notice("file \(self.fileID): subtitle stream not ready after \(waited / 2) s (\(String(describing: self.engine.status), privacy: .public)), back to the plain stream")
            fail(route, playing: engine.status.isFailed ? playing : engine.isPlaying)
            return
        }
        // Normally already on (picked as the stream loaded, see `replace`); a change here would make the TV reload, so
        // the log says if one was needed.
        let before = await apple.selectedStreamSubtitleName()
        let selected = await apple.selectStreamSubtitle()
        let name = await apple.selectedStreamSubtitleName()
        Self.log.notice("file \(self.fileID): subtitle rendition \(before == nil ? "selected now" : "on from the start", privacy: .public): \(selected) (\(name ?? "none", privacy: .public))")
        startWatchdog(route: route, on: apple)
        #if DEBUG
        if Self.forcesExternalPlayback {
            debugLog("stream \(url.absoluteString.contains("oauth_token") ? "put.io (token hidden)" : url.absoluteString)")
            debugLog("selected=\(selected) option=\(name ?? "none") fromTheStart=\(before != nil)")
            if let item = apple.player.currentItem { legibleLog = LegibleLog(item: item) }
        }
        #endif
    }

    /// The stream for `route`: plain, put.io's with the track, or the playlist served from here.
    private func streamURL(for route: AirPlaySubtitleRoute, choice: SubtitleChoice?, apple: AVPlayerBackend) async -> URL? {
        guard let plainStream else { return nil }
        switch route {
        case .appDrawn, .unavailable:
            apple.streamSubtitle = nil
            return plainStream
        case let .putioRendition(key):
            guard let choice else { return nil }
            apple.streamSubtitle = (name: choice.release, language: LanguageMatcher.code(choice.language))
            return putio.hlsURL(fileID: fileID, subtitleKey: key)
        case .deviceRendition:
            guard let choice, let track = finder?.track, let address = LocalNetworkAddress.current() else { return nil }
            do {
                let port = try await server.start()
                guard let base = URL(string: "http://\(address):\(port)") else { return nil }
                // A real code: put.io sometimes names the language ("English") instead.
                let language = LanguageMatcher.code(choice.language)
                let name = language.isEmpty ? "Subtitles" : Locale.current.localizedString(forLanguageCode: language)?.capitalized ?? "Subtitles"
                let audio = apple.currentAudio.map { HLSAudioPick(name: $0.name, language: $0.language) }
                let built = try await DeviceSubtitleStream.build(stream: plainStream, track: track, offset: choice.offset,
                                                                 language: language, name: name, baseURL: base,
                                                                 fallbackDuration: engine.duration, defaultAudio: audio,
                                                                 fetch: DeviceSubtitleStream.urlSession)
                server.publish(built.files)
                apple.streamSubtitle = (name: name, language: language)
                #if DEBUG
                if Self.forcesExternalPlayback {
                    debugLog("master \(base.absoluteString + built.masterPath) MPEGTS:\(built.mpegTimestamp)")
                }
                #endif
                return URL(string: base.absoluteString + built.masterPath)
            } catch {
                Self.log.error("file \(self.fileID): AirPlay subtitle stream failed: \(error.localizedDescription, privacy: .public)")
                return nil
            }
        }
    }

    /// Once the rendition is selected, watches the TV (see `ReceiverWatch`): a stream that never starts moving, freezes
    /// once it has, or that the item gives up on counts as failed, and the plain stream comes back, as when the stream
    /// didn't load.
    private func startWatchdog(route: AirPlaySubtitleRoute, on apple: AVPlayerBackend) {
        stopWatchdog()
        if let item = apple.player.currentItem {
            itemFailureObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification,
                                                                         object: item, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.itemFailed = true }
            }
        }
        watchdog = Task { [weak self] in
            var watch = ReceiverWatch()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled, engine.backend === apple, current == route, !isSwitching else { return }
                if itemFailed || engine.status.isFailed {
                    Self.log.notice("file \(self.fileID): subtitle stream failed after selection, back to the plain stream")
                    fail(route, playing: true)
                    return
                }
                let position = engine.position
                let airPlay = engine.isExternalPlayback || Self.forcesExternalPlayback || AVPlayerBackend.audioRoutedToAirPlay
                guard watch.tick(position: position, airPlay: airPlay, playing: engine.isPlaying, buffering: engine.isBuffering) else { continue }
                Self.log.notice("file \(self.fileID): receiver stuck at \(String(format: "%.1f", position), privacy: .public) with the subtitle rendition on, back to the plain stream")
                fail(route, playing: true)
                return
            }
        }
    }

    private func stopWatchdog() {
        watchdog?.cancel()
        watchdog = nil
        if let itemFailureObserver { NotificationCenter.default.removeObserver(itemFailureObserver) }
        itemFailureObserver = nil
        itemFailed = false
    }

    /// The subtitle didn't reach the TV: back to the plain stream, the subtitle stays on this device, and it says so.
    /// `playing` keeps whether the user had it running or paused.
    private func fail(_ route: AirPlaySubtitleRoute, playing: Bool) {
        stopWatchdog()
        failed = route
        current = .unavailable(.failed)
        if let apple = engine.backend as? AVPlayerBackend, let plainStream {
            apple.streamSubtitle = nil
            apple.replace(with: AVPlayerItem(url: plainStream), at: engine.position, rate: engine.rate, playing: playing)
            settle = ReceiverSettle()
        }
        server.stop()
        publish(.unavailable(.failed), airPlay: true)
    }

    private func publish(_ route: AirPlaySubtitleRoute, airPlay: Bool) {
        if engine.airPlaySubtitleRoute != route { engine.airPlaySubtitleRoute = route }
        let note = AirPlaySubtitleCopy.menuNote(route, externalPlayback: airPlay, fromDevice: fromDevice)
        if engine.airPlaySubtitleNote != note { engine.airPlaySubtitleNote = note }
        let notice: String? = if airPlay, case let .unavailable(problem) = route { AirPlaySubtitleCopy.problemNotice(problem) } else { nil }
        if engine.airPlayNotice != notice { engine.airPlayNotice = notice }
    }

    private func reset() {
        stopWatchdog()
        backendID = nil
        current = .appDrawn
        server.stop()
        if engine.airPlaySubtitleRoute != .appDrawn { engine.airPlaySubtitleRoute = .appDrawn }
        if engine.airPlaySubtitleNote != nil { engine.airPlaySubtitleNote = nil }
    }

    /// Which stream a route plays (two routes on the same stream need no switch).
    private static func stream(_ route: AirPlaySubtitleRoute) -> String {
        switch route {
        case .appDrawn, .unavailable: "plain"
        case let .putioRendition(key): "putio-\(key)"
        case let .deviceRendition(id): "device-\(id)"
        }
    }
}

#if DEBUG
/// DEBUG checks without a TV: stdout, and tmp/airplay-debug.log in the app's container (readable from the Mac).
private func debugLog(_ line: String) {
    print("[airplay-debug] \(line)")
    let file = FileManager.default.temporaryDirectory.appending(path: "airplay-debug.log")
    let data = Data("\(line)\n".utf8)
    if let handle = try? FileHandle(forWritingTo: file) {
        handle.seekToEndOfFile()
        handle.write(data)
        try? handle.close()
    } else {
        try? data.write(to: file)
    }
}

/// DEBUG with `-forceExternalPlayback`: prints the subtitle text the stream delivers and when, which is what the TV
/// would draw, to check the rendition is selected and lines up with the picture.
private final class LegibleLog: NSObject, AVPlayerItemLegibleOutputPushDelegate, @unchecked Sendable {
    private let output = AVPlayerItemLegibleOutput()

    init(item: AVPlayerItem) {
        super.init()
        output.setDelegate(self, queue: .main)
        item.add(output)
    }

    func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings strings: [NSAttributedString],
                       nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        debugLog(String(format: "cue at %.2f: %@", itemTime.seconds, strings.map(\.string).joined(separator: " / ")))
    }
}
#endif
