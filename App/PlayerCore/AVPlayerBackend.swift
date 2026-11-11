import AMDBKit
import AVKit
import os
import UIKit

/// A view whose backing layer is the AVPlayerLayer.
final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// Apple's player: put.io's HLS stream (or a downloaded copy) in an AVPlayer. AirPlay video, the system's
/// Picture in Picture and media selection all work here.
@MainActor
final class AVPlayerBackend: PlayerBackend {
    let kind = PlaybackEngineKind.apple
    let player: AVPlayer
    private let layerView = PlayerLayerView()
    private weak var engine: PlayerEngine?
    private var playerObservations: [NSKeyValueObservation] = []
    private var itemObservations: [NSKeyValueObservation] = []
    private var timeObserver: Any?
    private var audioGroup: AVMediaSelectionGroup?
    private var audioOptions: [AVMediaSelectionOption] = []
    private var routeObserver: NSObjectProtocol?
    private var errorLogObserver: NSObjectProtocol?
    private static let airPlayLog = Logger(subsystem: "app.amdb", category: "airplay")
    /// The audio track to pick again once a replaced stream is ready.
    private var pendingAudioIndex: Int?
    private let url: URL
    private var chaptersTask: Task<Void, Never>?

    /// The subtitle rendition to show from the stream itself (AirPlay: the TV draws it), by name and language.
    /// Nil keeps the stream's subtitles off, because on the device the app draws its own.
    var streamSubtitle: (name: String, language: String)?

    var videoView: UIView { layerView }
    var mirrorPlayer: AVPlayer? { player }
    var volume: Float {
        get { player.volume }
        set { player.volume = newValue }
    }

    init(url: URL) {
        self.url = url
        player = AVPlayer(url: url)
        player.allowsExternalPlayback = true
        layerView.playerLayer.player = player
        layerView.playerLayer.videoGravity = .resizeAspect
    }

    func attach(to engine: PlayerEngine) {
        self.engine = engine
        let status = player.observe(\.timeControlStatus, options: [.initial, .new]) { [weak self] player, _ in
            let value = player.timeControlStatus
            Task { @MainActor in self?.timeControlChanged(value) }
        }
        // AirPlay video: the TV fetches and plays the stream itself, so subtitles have to be in it (see
        // AirPlaySubtitleSwitcher). The route change catches AirPlay ending when the observation lags.
        let external = player.observe(\.isExternalPlaybackActive, options: [.initial, .new]) { [weak self] player, _ in
            let value = player.isExternalPlaybackActive
            Task { @MainActor in self?.externalPlaybackChanged(value) }
        }
        playerObservations = [status, external]
        routeObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil,
                                                               queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.externalPlaybackChanged(self?.player.isExternalPlaybackActive == true) }
        }
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 10), queue: .main) { [weak self] time in
            MainActor.assumeIsolated { self?.tick(time) }
        }
        observeItem()
        loadChapters()
    }

    func tearDown() {
        chaptersTask?.cancel()
        chaptersTask = nil
        player.pause()
        if let timeObserver { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        playerObservations.forEach { $0.invalidate() }
        itemObservations.forEach { $0.invalidate() }
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
        routeObserver = nil
        if let errorLogObserver { NotificationCenter.default.removeObserver(errorLogObserver) }
        errorLogObserver = nil
        engine = nil
    }

    // MARK: Controls

    func start(at seconds: Double, rate: Float) {
        if seconds > 0 { seek(to: seconds) {} }
        play(rate: rate)
    }

    func play(rate: Float) { player.playImmediately(atRate: rate) }
    func pause() { player.pause() }

    func seek(to seconds: Double, completion: @escaping @Sendable @MainActor () -> Void) {
        player.seek(to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            Task { @MainActor in completion() }
        }
    }

    func setRate(_ rate: Float, playing: Bool) {
        player.defaultRate = rate
        if playing { player.rate = rate }
    }

    func selectAudio(id: String) {
        guard let index = Int(id), audioOptions.indices.contains(index), let audioGroup, let item = player.currentItem,
              item.currentMediaSelection.selectedMediaOption(in: audioGroup) != audioOptions[index] else { return }
        item.select(audioOptions[index], in: audioGroup)
    }

    func selectEmbeddedSubtitle(id: Int?) {}

    func setFill(_ fill: Bool) {
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.25)
        layerView.playerLayer.videoGravity = fill ? .resizeAspectFill : .resizeAspect
        CATransaction.commit()
    }

    func makePictureInPicture() -> AVPictureInPictureController? {
        guard AVPictureInPictureController.isPictureInPictureSupported() else { return nil }
        return AVPictureInPictureController(playerLayer: layerView.playerLayer)
    }

    func pictureInPictureChanged(active: Bool) {}

    /// Picks the preferred audio track (Settings → Playback). Subtitles are drawn by the app (put.io + OpenSubtitles),
    /// so any subtitle track inside the stream (older offline copies) stays off, unless the stream carries one for
    /// AirPlay (`streamSubtitle`).
    func applyLanguagePreferences(audioLanguage: String?) async {
        guard let item = player.currentItem else { return }
        await selectStreamSubtitle()
        if let audioLanguage, let group = try? await item.asset.loadMediaSelectionGroup(for: .audible),
           let index = LanguageMatcher.bestIndex(available: group.options.map { $0.extendedLanguageTag ?? $0.locale?.identifier },
                                                 preferred: audioLanguage) {
            if item.currentMediaSelection.selectedMediaOption(in: group) != group.options[index] { item.select(group.options[index], in: group) }
            engine?.currentAudioID = String(index)
        }
    }

    /// The stream's subtitle rendition matching `streamSubtitle` (or none). False when the stream has no match. Leaves
    /// an already right selection alone: every change makes an AirPlay receiver reload.
    @discardableResult
    func selectStreamSubtitle() async -> Bool {
        guard let item = player.currentItem else { return streamSubtitle == nil }
        guard let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return streamSubtitle == nil }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        guard let wanted = streamSubtitle else {
            if group.allowsEmptySelection, selected != nil { item.select(nil, in: group) }
            return true
        }
        let options = group.options.map { option in
            StreamSubtitleOption(name: option.displayName, language: option.extendedLanguageTag ?? option.locale?.identifier,
                                 isClosedCaption: option.mediaType == .closedCaption,
                                 isForcedOnly: option.hasMediaCharacteristic(.containsOnlyForcedSubtitles))
        }
        guard let index = StreamSubtitleOption.bestIndex(options, name: wanted.name, language: wanted.language) else { return false }
        if selected != group.options[index] { item.select(group.options[index], in: group) }
        return true
    }

    /// The audio track playing now, so a stream made for the TV can mark it as its default.
    var currentAudio: (name: String, language: String?)? {
        guard let audioGroup, let option = player.currentItem?.currentMediaSelection.selectedMediaOption(in: audioGroup) else { return nil }
        return (option.displayName, option.extendedLanguageTag ?? option.locale?.identifier)
    }

    /// The selected subtitle rendition's name (checks and logs).
    func selectedStreamSubtitleName() async -> String? {
        guard let item = player.currentItem, let group = try? await item.asset.loadMediaSelectionGroup(for: .legible) else { return nil }
        return item.currentMediaSelection.selectedMediaOption(in: group)?.displayName
    }

    /// Switches to another stream of the same video (AirPlay with or without subtitles), keeping the position, the
    /// audio track and whether it was playing. The TV rebuffers for a moment.
    /// - Parameter forTV: a stream with `streamSubtitle` in it for an AirPlay TV. The player picks that subtitle and the
    ///   audio playing now as the stream loads, so the TV gets them from the start instead of a track change once it
    ///   plays: third-party TVs (onn/Roku, LG, Samsung) stall or never start on that. A selection made on the item
    ///   beforehand doesn't hold (the player picks again as the item loads), so it goes through the player's
    ///   selection criteria. Back on the plain stream they're cleared and the usual picks apply.
    func replace(with item: AVPlayerItem, at seconds: Double, rate: Float, playing: Bool, forTV: Bool = false) {
        let subtitle = forTV ? streamSubtitle.map {
            AVPlayerMediaSelectionCriteria(preferredLanguages: [$0.language.isEmpty ? "und" : $0.language], preferredMediaCharacteristics: [.legible])
        } : nil
        let audio = forTV ? currentAudio?.language.map { AVPlayerMediaSelectionCriteria(preferredLanguages: [$0], preferredMediaCharacteristics: nil) } : nil
        player.setMediaSelectionCriteria(subtitle, forMediaCharacteristic: .legible)
        player.setMediaSelectionCriteria(audio, forMediaCharacteristic: .audible)
        pendingAudioIndex = engine?.currentAudioID.flatMap { Int($0) }
        player.replaceCurrentItem(with: item)
        engine?.status = .loading
        observeItem()
        if seconds > 0 { seek(to: seconds) {} }
        if playing { play(rate: rate) } else { player.pause() }
    }

    private func externalPlaybackChanged(_ active: Bool) {
        guard let engine, engine.isExternalPlayback != active else { return }
        engine.isExternalPlayback = active
        Self.airPlayLog.notice("external playback \(active ? "on" : "off", privacy: .public), audio to AirPlay: \(Self.audioRoutedToAirPlay, privacy: .public)")
    }

    /// The sound goes to an AirPlay device. It stays so while a TV reloads a stream, when the external-playback flag
    /// can drop for a while.
    static var audioRoutedToAirPlay: Bool {
        AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .airPlay }
    }

    // MARK: Observation

    private func observeItem() {
        itemObservations.forEach { $0.invalidate() }
        guard let item = player.currentItem else { return }
        if let errorLogObserver { NotificationCenter.default.removeObserver(errorLogObserver) }
        // What the stream's loads ran into (HTTP errors, a playlist the player rejected), for the AirPlay log. The
        // URI's query holds the put.io token: only host and path are logged.
        errorLogObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.newErrorLogEntryNotification, object: item,
                                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let event = item.errorLog()?.events.last, self?.engine?.isExternalPlayback == true else { return }
                let place = event.uri.flatMap(URL.init(string:)).map { ($0.host() ?? "") + $0.path() } ?? "?"
                Self.airPlayLog.notice("stream error \(event.errorStatusCode, privacy: .public) \(event.errorDomain, privacy: .public) at \(place, privacy: .public): \(event.errorComment ?? "", privacy: .public)")
            }
        }
        itemObservations = [
            item.observe(\.status, options: [.initial, .new]) { [weak self] item, _ in
                let value = item.status
                let message = item.error?.localizedDescription
                Task { @MainActor in self?.statusChanged(value, message: message) }
            },
            item.observe(\.presentationSize, options: [.initial, .new]) { [weak self] item, _ in
                let size = item.presentationSize
                Task { @MainActor in self?.engine?.presentationSize = size }
            },
            item.observe(\.loadedTimeRanges, options: [.new]) { [weak self] item, _ in
                let end = item.loadedTimeRanges.map(\.timeRangeValue).map { CMTimeRangeGetEnd($0).seconds }.max() ?? 0
                Task { @MainActor in self?.engine?.buffered = end.isFinite ? end : 0 }
            },
        ]
    }

    private func timeControlChanged(_ value: AVPlayer.TimeControlStatus) {
        if engine?.isExternalPlayback == true {
            let reason = player.reasonForWaitingToPlay?.rawValue ?? "-"
            Self.airPlayLog.notice("TV \(value == .playing ? "playing" : value == .paused ? "paused" : "waiting", privacy: .public) (\(reason, privacy: .public)) at \(String(format: "%.1f", self.player.currentTime().seconds), privacy: .public)")
        }
        engine?.report(playing: value != .paused, buffering: value == .waitingToPlayAtSpecifiedRate)
    }

    private func statusChanged(_ value: AVPlayerItem.Status, message: String?) {
        guard let engine else { return }
        switch value {
        case .readyToPlay:
            guard let item = player.currentItem else { return }
            engine.reportDuration(item.duration.seconds)
            Task { await confirmDecodable(item) }
        case .failed:
            engine.status = .failed(message)
        default:
            engine.status = .loading
        }
    }

    /// "Ready to play" isn't enough: AVFoundation also gets there with a video it can open but not decode (an old
    /// codec), and then runs the clock over a black picture. Such a file counts as failed, so the next player gets it.
    private func confirmDecodable(_ item: AVPlayerItem) async {
        let asset = item.asset
        let video = (try? await asset.loadTracks(withMediaType: .video)) ?? []
        let audio = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        var videoOK = true
        for track in video where (try? await track.load(.isDecodable)) == false { videoOK = false }
        var audioOK = audio.isEmpty
        for track in audio where (try? await track.load(.isDecodable)) != false { audioOK = true }
        guard let engine, item === player.currentItem else { return }
        if videoOK, audioOK {
            engine.status = .ready
            await loadAudioOptions()
            if let index = pendingAudioIndex {
                pendingAudioIndex = nil
                selectAudio(id: String(index))
                engine.currentAudioID = String(index)
            }
        } else {
            engine.status = .failed(videoOK ? "Apple's player can't decode this video's sound." : "Apple's player can't decode this video.")
        }
    }

    private func loadAudioOptions() async {
        guard let item = player.currentItem, let group = try? await item.asset.loadMediaSelectionGroup(for: .audible) else { return }
        audioGroup = group
        audioOptions = group.options
        engine?.audioTracks = group.options.enumerated().map { PlayerAudioTrack(id: String($0.offset), name: $0.element.displayName) }
        if let selected = item.currentMediaSelection.selectedMediaOption(in: group), let index = group.options.firstIndex(of: selected) {
            engine?.currentAudioID = String(index)
        }
    }

    /// A file's chapters (an MP4's or MOV's chapter track), for credits detection. HLS streams (put.io's, a server's
    /// transcode) have none, so they aren't asked. Anything that can't be read leaves no chapters.
    private func loadChapters() {
        guard url.pathExtension.lowercased() != "m3u8", let asset = player.currentItem?.asset else { return }
        chaptersTask = Task { [weak self] in
            let groups = (try? await asset.loadChapterMetadataGroups(bestMatchingPreferredLanguages: Locale.preferredLanguages)) ?? []
            var chapters: [ChapterMark] = []
            for (index, group) in groups.enumerated() {
                let range = group.timeRange
                guard range.start.seconds.isFinite, range.duration.seconds.isFinite else { continue }
                let titleItem = AVMetadataItem.metadataItems(from: group.items, filteredByIdentifier: .commonIdentifierTitle).first
                    ?? group.items.first { $0.commonKey == .commonKeyTitle }
                let title = (try? await titleItem?.load(.stringValue)) ?? nil
                chapters.append(ChapterMark(name: title ?? "Chapter \(index + 1)", start: range.start.seconds,
                                            duration: range.duration.seconds))
            }
            guard !Task.isCancelled, let self, let engine = self.engine else { return }
            engine.chapters = chapters
        }
    }

    private func tick(_ time: CMTime) {
        guard let engine else { return }
        let seconds = time.seconds
        if seconds.isFinite { engine.position = seconds }
        if engine.duration == 0, let itemDuration = player.currentItem?.duration.seconds { engine.reportDuration(itemDuration) }
    }
}
