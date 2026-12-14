import AMDBKit
import AVKit
import Combine
import SwiftUI

/// Everything around the picture that isn't playback state: title, overlays, subtitles, and what the buttons do.
@Observable @MainActor
final class PlayerChrome {
    let title: String
    let subtitle: String?
    let subtitles: SubtitleFinder?
    var controlsVisible = true
    var preparing = false
    /// put.io is converting the video for Apple devices; playback starts when it's done.
    var conversion: VideoConversions.State?
    var failure: String?
    var failureLink: URL?
    /// "S1 E2" for the bottom bar's Next button.
    var nextLabel: String?
    /// The episode after this one (Netflix-style Next Episode card), when there is one.
    var nextUp: NextUp?
    var nextUpCard: NextUpCardState = .hidden
    /// Counts down and plays the next episode by itself (Settings → Auto-play next episode; not with a sleep timer).
    var nextUpAutoplay = true
    var nextUpGetting: NextUpGetting?
    /// Inside the episode's intro: the Skip Intro pill shows (over the video, with or without the controls).
    var skipIntroOffered = false
    /// "Intro skipped", for 3 s after the automatic skip (Settings → Skip intros automatically).
    var introSkippedNotice = false
    var pipSupported = false
    var pipActive = false
    var fillsScreen = false
    /// Playing the downloaded copy rather than streaming.
    var playingFromDevice = false
    var subtitleStyle = SubtitleStyle.standard
    var subtitleLanguages: [String] = []
    /// The subtitles sheet may point to Settings → OpenSubtitles (not for Kids or Guest, who don't see it).
    var offersSubtitleSettings = true
    /// Stops playback after a while or at the end of the episode.
    var sleepTimer: SleepTimer?
    /// "29:41 left", refreshed by the coordinator every second.
    var sleepLabel: String?
    /// iPhone Duo (iOS 27.1+): the hinge is part-way open (half-folded), and its angle in radians (π lying flat, 0
    /// closed). False and π on every other device.
    var hingeHalfOpen = false
    var hingeAngle: Double = .pi
    /// The device has a hinge (iPhone Duo), as the system reports it.
    var hasHinge = false
    /// Goes up whenever what draws the picture changes (another player, or the built-in one changing path): the
    /// half-folded reflection looks for its source again.
    var pictureVersion = 0

    /// "Movie details" / "Show details" in the top bar: closes the player and opens the title's page.
    var detailsLabel: String?
    @ObservationIgnored var onDetails: () -> Void = {}
    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored var onNext: () -> Void = {}
    @ObservationIgnored var onWatchCredits: () -> Void = {}
    @ObservationIgnored var onSkipIntro: () -> Void = {}
    @ObservationIgnored var onChooseNextVersion: () -> Void = {}
    @ObservationIgnored var onTogglePiP: () -> Void = {}
    @ObservationIgnored var onFillChanged: (Bool) -> Void = { _ in }
    /// Where the picture goes, in the player's space: nil fills the screen (as everywhere); the iPhone Duo half-folded
    /// with its fold across puts it above the fold.
    @ObservationIgnored var onPictureFrameChanged: (CGRect?) -> Void = { _ in }
    @ObservationIgnored var onStyleChanged: (SubtitleStyle) -> Void = { _ in }
    /// Swipe down on the video to close: how far, and (at the end) how far it would have gone.
    @ObservationIgnored var onSwipeDownChanged: (CGFloat) -> Void = { _ in }
    @ObservationIgnored var onSwipeDownEnded: (_ drag: CGFloat, _ predicted: CGFloat) -> Void = { _, _ in }

    init(title: String, subtitle: String? = nil, subtitles: SubtitleFinder? = nil) {
        self.title = title
        self.subtitle = subtitle
        self.subtitles = subtitles
    }
}

/// The app's player controls, drawn over the video: top bar, center transport, scrubber, and option buttons.
/// Tap toggles them, and they fade after a few seconds, paused or playing (as YouTube's do); moving the pointer
/// shows them. Double-tap a side skips 10 s, pinch fills or fits the screen.
struct PlayerControlsView: View {
    let engine: PlayerEngine
    let chrome: PlayerChrome
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// iPhone Duo: the edge the system puts its bars on (nil everywhere else).
    @Environment(\.sideRailEdge) private var railEdge
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var scrubbing: Double?
    @State private var showOptions = false
    @State private var audioMenuOpen = false
    /// Go to Time (tap the elapsed time): the alert, what's typed, and whether the last try wasn't a time.
    @State private var goToTimeShown = false
    @State private var goToTimeText = ""
    @State private var goToTimeInvalid = false
    @State private var hideToken = 0
    @State private var skipFlash: (forward: Bool, id: Int)?
    /// iPhone Duo half-folded: the controls sit below the fold, off the picture, and stay.
    @State private var halfFolded = false
    /// The half-folded reflection and glow are off in Low Power Mode.
    @State private var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled

    private var regular: Bool { sizeClass != .compact }
    private var visible: Bool { chrome.controlsVisible || scrubbing != nil || halfFolded }

    var body: some View {
        GeometryReader { proxy in
            let stage = stage(in: proxy)
            Group {
                if case let .halfFolded(fold) = stage {
                    halfFoldedScreen(fold: fold, proxy: proxy)
                } else {
                    screen(stage, proxy: proxy)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: visible)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: chrome.nextUpCard)
            .animation(.easeInOut(duration: 0.25), value: chrome.skipIntroOffered)
            .animation(.easeInOut(duration: 0.25), value: chrome.introSkippedNotice)
            .onChange(of: pictureFrame(stage, proxy: proxy), initial: true) { _, frame in chrome.onPictureFrameChanged(frame) }
            .onChange(of: stage.isHalfFolded, initial: true) { _, folded in halfFolded = folded }
        }
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .statusBarHidden(!visible)
        .persistentSystemOverlays(visible ? .automatic : .hidden)
        .sheet(isPresented: $showOptions) {
            if let finder = chrome.subtitles {
                SubtitleSheet(finder: finder, engine: engine, preferred: chrome.subtitleLanguages,
                              offersSettings: chrome.offersSubtitleSettings, style: Binding(get: { chrome.subtitleStyle }, set: { style in
                    chrome.subtitleStyle = style
                    chrome.onStyleChanged(style)
                })) {}
                    .presentationDetents([.medium, .large])
            }
        }
        .alert("Go to Time", isPresented: $goToTimeShown) {
            TextField("1:05:30", text: $goToTimeText)
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            Button("Go") { goToTime() }
            Button("Cancel", role: .cancel) { goToTimeInvalid = false; poke() }
        } message: {
            if goToTimeInvalid { Text("Type a time like 1:05:30, or 45 for 45 minutes.") }
        }
        .task(id: hideToken) { await autoHide() }
        // Playing or pausing (from here, Control Center or the sleep timer) shows them for a few seconds.
        .onChange(of: engine.isPlaying) { _, _ in poke() }
        .onChange(of: showOptions) { _, open in if !open { poke() } }
        .onChange(of: audioMenuOpen) { _, open in if !open { poke() } }
    }

    // MARK: Layout

    /// iPhone Duo's layouts come from what the system reports (its bars down a side; the hinge half-folded with the
    /// fold across); everywhere else it's `.standard`.
    private func stage(in proxy: GeometryProxy) -> PlayerStage {
        guard railEdge != nil || chrome.hingeHalfOpen else { return .standard }
        return PlayerStage.resolve(railEdge: railEdge, regularWidth: sizeClass == .regular, hingeHalfOpen: chrome.hingeHalfOpen,
                                   folds: FoldStrips.measure(proxy, fillsScreen: true))
    }

    /// The picture fills the screen, except half-folded: then it sits on the fold (fitted into the part above it,
    /// against its bottom edge, so the reflection carries straight on from it; any spare room goes above).
    private func pictureFrame(_ stage: PlayerStage, proxy: GeometryProxy) -> CGRect? {
        guard case let .halfFolded(fold) = stage else { return nil }
        let top = proxy.safeAreaInsets.top
        return videoRect(in: CGRect(x: 0, y: top, width: proxy.size.width, height: max(0, fold.minY - top)), onBottom: true)
    }

    /// How far subtitles and the Next Episode card keep above the screen's bottom while the controls show.
    private func lift(_ stage: PlayerStage) -> CGFloat {
        if case .side = stage { return 124 }
        return regular ? 150 : 110
    }

    /// The controls over the picture (every device; iPhone Duo open has them down the side).
    private func screen(_ stage: PlayerStage, proxy: GeometryProxy) -> some View {
        ZStack {
            gestureSurface(width: proxy.size.width)
            if let subtitles = chrome.subtitles {
                SubtitleOverlayView(finder: subtitles, engine: engine, videoRect: videoRect(in: proxy.size),
                                    style: chrome.subtitleStyle, liftedBy: visible ? lift(stage) : 0)
                    .modifier(SideColumnClearance(stage: stage, width: visible ? sideClearance(stage, proxy: proxy) : 0))
            }
            if visible {
                Group {
                    if case let .side(edge) = stage {
                        sideControls(edge: edge, proxy: proxy)
                    } else if let clearance = statusBarClearance(proxy) {
                        controls(clearingStatusBar: clearance)
                    } else {
                        controls
                    }
                }
                .transition(.opacity)
            } else if engine.isBuffering {
                ProgressView().controlSize(.large).tint(.white)
            }
            skipIndicator(width: proxy.size.width)
            progressNotices
            if chrome.nextUpCard != .hidden, let next = chrome.nextUp {
                NextUpCard(next: next, chrome: chrome, regular: regular, liftedBy: visible ? lift(stage) : 0)
                    .modifier(SideColumnClearance(stage: stage, width: visible ? sideClearance(stage, proxy: proxy) : 0))
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                SkipIntroOverlay(chrome: chrome, regular: regular, liftedBy: visible ? lift(stage) : 0)
                    .modifier(SideColumnClearance(stage: stage, width: visible ? sideClearance(stage, proxy: proxy) : 0))
            }
            if let notice = engine.airPlayNotice, chrome.failure == nil {
                AirPlayNotice(text: notice, regular: regular)
            }
            if let failure = chrome.failure {
                PlayerFailureView(message: failure, link: chrome.failureLink, close: chrome.onClose)
            }
        }
    }

    /// iPhone Duo open: how far the Next Episode card keeps from the column's edge (beyond the safe area).
    private func sideClearance(_ stage: PlayerStage, proxy: GeometryProxy) -> CGFloat {
        guard case let .side(edge) = stage else { return 0 }
        let strip = edge == .leading ? proxy.safeAreaInsets.leading : proxy.safeAreaInsets.trailing
        return max(0, sideColumnSpace(edge, proxy: proxy) - strip)
    }

    /// put.io converting the video, or the player getting ready.
    @ViewBuilder private var progressNotices: some View {
        if let conversion = chrome.conversion, conversion != .failed, chrome.failure == nil {
            ConversionCard(state: conversion)
        } else if chrome.preparing, chrome.failure == nil {
            Text("Preparing…").font(.callout.weight(.medium)).foregroundStyle(.white.opacity(0.85))
                .padding(.horizontal, 14).padding(.vertical, 7).glassCapsule()
                .offset(y: 90)
        }
    }

    private var controls: some View { controls(clearingStatusBar: nil) }

    /// iPhone Duo (it has a hinge) outside the side layout: the player gets no safe area there, and the status bar
    /// sits in a top corner over the picture (held upright: top right, 144×82 pt). The top bar keeps that much more
    /// clear on that side: how far the corner reaches past the screen's plain rounded corner below it
    /// (`StatusColumn.topOverhang`). Nil everywhere else, where the top bar stays as it is.
    private func statusBarClearance(_ proxy: GeometryProxy) -> (leading: CGFloat, trailing: CGFloat)? {
        guard chrome.hasHinge else { return nil }
        return StatusColumn.measure(proxy).topOverhang
    }

    private func controls(clearingStatusBar clearance: (leading: CGFloat, trailing: CGFloat)?) -> some View {
        ZStack {
            LinearGradient(stops: [.init(color: .black.opacity(0.7), location: 0), .init(color: .clear, location: 0.25),
                                   .init(color: .clear, location: 0.6), .init(color: .black.opacity(0.8), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            VStack(spacing: 0) {
                Group {
                    if let clearance {
                        topBar.padding(.leading, clearance.leading).padding(.trailing, clearance.trailing)
                    } else {
                        topBar
                    }
                }
                Spacer()
                bottomBar
            }
            .padding(.horizontal, regular ? 32 : 20)
            .padding(.vertical, regular ? 24 : 14)
            .safeAreaPadding(.all)
            centerTransport
        }
    }

    private var topBar: some View { topBar(airPlayAndPiPHere: true) }

    /// `airPlayAndPiPHere` false: they're in the side column instead (iPhone Duo open).
    private func topBar(airPlayAndPiPHere: Bool) -> some View {
        HStack(alignment: .center, spacing: 14) {
            circleButton("xmark", label: "Close", size: 44, key: .escape) { chrome.onClose() }
            VStack(alignment: .leading, spacing: 2) {
                Text(chrome.title).font(.headline).lineLimit(1)
                if let subtitle = chrome.subtitle {
                    Text(subtitle).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            if let detailsLabel = chrome.detailsLabel {
                circleButton("info", label: detailsLabel, size: 44) { chrome.onDetails() }
            }
            if chrome.playingFromDevice {
                if chrome.hasHinge {
                    // iPhone Duo: the row can be narrow (the status bar takes a corner). The title gives way first,
                    // then the pill becomes its icon.
                    ViewThatFits(in: .horizontal) {
                        onDeviceLabel.fixedSize()
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.caption.weight(.semibold))
                            .frame(width: 32, height: 32)
                            .glassCapsule()
                            .accessibilityLabel("On this device")
                    }
                    .layoutPriority(1)
                } else {
                    onDeviceLabel
                }
            }
            if airPlayAndPiPHere {
                // The built-in player can't send the picture over AirPlay (only the sound): no video devices first there.
                RoutePicker(prefersVideo: engine.kind == .apple)
                    .frame(width: 44, height: 44)
                    .glassCapsule()
                    .accessibilityLabel("AirPlay")
                if chrome.pipSupported {
                    circleButton(chrome.pipActive ? "pip.exit" : "pip.enter", label: "Picture in Picture", size: 44) {
                        chrome.onTogglePiP()
                    }
                }
            }
        }
    }

    private var onDeviceLabel: some View {
        Label("On this device", systemImage: "arrow.down.circle.fill")
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 12).frame(height: 32)
            .glassCapsule()
    }

    private var centerTransport: some View {
        HStack(spacing: regular ? 72 : 48) {
            circleButton("gobackward.10", label: "Skip back 10 seconds", size: regular ? 64 : 52, key: .leftArrow) { skip(-10) }
            Button { engine.togglePlay(); poke() } label: {
                ZStack {
                    if engine.isBuffering, engine.isPlaying {
                        ProgressView().controlSize(.large).tint(.white)
                    } else {
                        Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: regular ? 38 : 30, weight: .semibold))
                            .contentTransition(.symbolEffect(.replace))
                    }
                }
                .frame(width: regular ? 92 : 76, height: regular ? 92 : 76)
                .glassCapsule()
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(engine.isPlaying ? "Pause" : "Play")
            // Space plays and pauses (Mac, or an iPad with a keyboard).
            .keyboardShortcut(.space, modifiers: [])
            circleButton("goforward.10", label: "Skip forward 10 seconds", size: regular ? 64 : 52, key: .rightArrow) { skip(10) }
        }
        .foregroundStyle(.white)
    }

    private var scrubber: some View {
        Scrubber(position: scrubbing ?? engine.position, duration: engine.duration, buffered: engine.buffered,
                 onScrub: { value in scrubbing = value },
                 onCommit: { value in
                     engine.seek(to: value)
                     scrubbing = nil
                     poke()
                 })
    }

    private var bottomBar: some View {
        VStack(spacing: regular ? 14 : 10) {
            scrubber
            HStack(spacing: regular ? 12 : 8) {
                goToTimeButton { Text(timeLabel).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8)) }
                Spacer(minLength: 8)
                sleepMenu
                speedMenu
                if chrome.subtitles != nil {
                    let showing = chrome.subtitles?.isShowing == true || engine.embeddedSubtitleID != nil
                    pillButton(showing ? "captions.bubble.fill" : "captions.bubble",
                               title: regular ? "Subtitles" : nil, label: "Subtitles") { showOptions = true }
                }
                if hasAudioChoice {
                    audioMenu(.pill(title: regular))
                }
                if let label = chrome.nextLabel {
                    pillButton("forward.end.fill", title: regular ? "Next" : nil, label: "Next episode \(label)") { chrome.onNext() }
                }
                pillButton(chrome.fillsScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                           title: nil, label: chrome.fillsScreen ? "Fit to screen" : "Fill screen") { toggleFill() }
            }
        }
    }

    private var sleepMenu: some View {
        Menu {
            if chrome.sleepTimer != nil {
                Button(role: .destructive) { chrome.sleepTimer = nil; chrome.sleepLabel = nil; poke() } label: {
                    Label("Turn Off", systemImage: "moon.zzz")
                }
            }
            ForEach(SleepTimer.Option.choices, id: \.self) { option in
                Button { chrome.sleepTimer = SleepTimer(option, startedAt: .now); poke() } label: {
                    if chrome.sleepTimer?.option == option { Label(option.title, systemImage: "checkmark") } else { Text(option.title) }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: chrome.sleepTimer == nil ? "moon" : "moon.fill")
                if let label = chrome.sleepLabel, regular || chrome.sleepTimer != nil {
                    Text(label.replacingOccurrences(of: " left", with: "")).monospacedDigit()
                }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 12).frame(height: 44)
            .background(.white.opacity(chrome.sleepTimer == nil ? 0.12 : 0.25), in: Capsule())
            .contentShape(Capsule())
        }
        .foregroundStyle(.white)
        .accessibilityLabel(chrome.sleepLabel.map { "Sleep timer, \($0)" } ?? "Sleep timer")
    }

    private var speedChoices: some View {
        ForEach([Float(0.5), 0.75, 1, 1.25, 1.5, 2], id: \.self) { rate in
            Button { engine.rate = rate; poke() } label: {
                if engine.rate == rate { Label(Self.speedText(rate), systemImage: "checkmark") } else { Text(Self.speedText(rate)) }
            }
        }
    }

    private var speedMenu: some View {
        Menu {
            speedChoices
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "gauge.with.dots.needle.67percent")
                if regular || engine.rate != 1 { Text(Self.speedText(engine.rate)).monospacedDigit() }
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 12).frame(minWidth: 44, minHeight: 44)
            .glassCapsule()
            .contentShape(Capsule())
        }
        .tint(.white)
        .accessibilityLabel("Playback speed")
    }

    // MARK: Gestures

    private func gestureSurface(width: CGFloat) -> some View {
        Color.black.opacity(0.001)
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture(count: 2).onEnded { value in
                    skip(value.location.x < width / 2 ? -10 : 10)
                }
                .exclusively(before: TapGesture().onEnded { toggleControls() })
            )
            // Swipe down to close. Only on the video itself, so buttons above it keep their own touches.
            .simultaneousGesture(
                DragGesture(minimumDistance: 24, coordinateSpace: .global)
                    .onChanged { value in
                        guard value.translation.height > 0,
                              abs(value.translation.height) > abs(value.translation.width) * 1.5 else { return }
                        chrome.onSwipeDownChanged(value.translation.height - 24)
                    }
                    .onEnded { value in
                        let vertical = abs(value.translation.height) > abs(value.translation.width) * 1.5
                        chrome.onSwipeDownEnded(vertical ? value.translation.height - 24 : 0,
                                                vertical ? value.predictedEndTranslation.height - 24 : 0)
                    }
            )
            .simultaneousGesture(MagnifyGesture().onEnded { value in
                if value.magnification > 1.1, !chrome.fillsScreen { toggleFill() }
                if value.magnification < 0.9, chrome.fillsScreen { toggleFill() }
            })
            // A mouse or trackpad (Mac, iPad): moving the pointer over the video shows the controls.
            .onContinuousHover { phase in if case .active = phase { poke() } }
            .accessibilityHidden(true)
    }

    @ViewBuilder private func skipIndicator(width: CGFloat) -> some View {
        if let flash = skipFlash {
            HStack {
                if flash.forward { Spacer() }
                Label(flash.forward ? "10" : "10", systemImage: flash.forward ? "goforward.10" : "gobackward.10")
                    .labelStyle(.iconOnly)
                    .font(.system(size: 34, weight: .semibold))
                    .frame(width: 96, height: 96)
                    .glassCapsule()
                    .padding(.horizontal, width * 0.12)
                if !flash.forward { Spacer() }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.8)))
            .id(flash.id)
            .allowsHitTesting(false)
        }
    }

    // MARK: Actions

    private func toggleControls() {
        withAnimation(.easeInOut(duration: 0.2)) { chrome.controlsVisible.toggle() }
        if chrome.controlsVisible { poke() }
    }

    private func skip(_ seconds: Double) {
        engine.skip(by: seconds)
        let id = (skipFlash?.id ?? 0) + 1
        withAnimation(.snappy) { skipFlash = (seconds > 0, id) }
        Task {
            try? await Task.sleep(for: .milliseconds(600))
            if skipFlash?.id == id { withAnimation(.easeOut) { skipFlash = nil } }
        }
        poke()
    }

    private func toggleFill() {
        chrome.fillsScreen.toggle()
        chrome.onFillChanged(chrome.fillsScreen)
        poke()
    }

    /// Go to Time's Go: a time (`TimeEntry`: "1:05:30", "65:30", "45" for minutes, "1h 5m") jumps there, kept inside
    /// the video; anything else asks again, saying how to type one.
    private func goToTime() {
        guard let seconds = TimeEntry.seconds(from: goToTimeText) else {
            goToTimeInvalid = true
            // The alert closes on any button: it comes back once it's gone, with what was typed and the hint.
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(400))
                goToTimeShown = true
            }
            return
        }
        let end = engine.duration > 0 ? max(engine.duration - 1, 0) : seconds
        engine.seek(to: min(max(seconds, 0), end))
        goToTimeInvalid = false
        goToTimeText = ""
        poke()
    }

    /// Any interaction restarts the auto-hide timer.
    private func poke() {
        if !chrome.controlsVisible { withAnimation(.easeInOut(duration: 0.2)) { chrome.controlsVisible = true } }
        hideToken += 1
    }

    /// They stay up while something is open, at the end of the video, after an error, and with VoiceOver on.
    private func autoHide() async {
        try? await Task.sleep(for: .seconds(3))
        guard !Task.isCancelled, scrubbing == nil, !showOptions, !audioMenuOpen, !goToTimeShown, !halfFolded, !atEnd,
              !engine.status.isFailed, !UIAccessibility.isVoiceOverRunning else { return }
        withAnimation(.easeInOut(duration: 0.3)) { chrome.controlsVisible = false }
    }

    private var atEnd: Bool { !engine.isPlaying && engine.duration > 0 && engine.position >= engine.duration - 1 }

    // MARK: Pieces

    /// `key`: the keyboard key for it (Mac, or an iPad with a keyboard): Esc closes, ← → skip.
    private func circleButton(_ symbol: String, label: String, size: CGFloat, key: KeyEquivalent? = nil,
                              action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.38, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .glassCapsule()
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .modifier(OptionalShortcut(key: key))
    }

    private func pillButton(_ symbol: String, title: String?, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            PillFace(symbol: symbol, title: title)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    /// The file has more than one audio track: the Audio button shows (every layout, next to Subtitles).
    private var hasAudioChoice: Bool { engine.audioTracks.count > 1 }

    /// "Audio": a menu of the tracks; the controls stay up while it's open and hide a few seconds after it closes.
    private func audioMenu(_ look: AudioMenu.Look) -> some View {
        AudioMenu(engine: engine, tracks: engine.audioTracks, current: engine.currentAudioID, look: look, open: $audioMenuOpen)
    }

    /// The elapsed time, which opens Go to Time (every layout). VoiceOver reads "Go to Time" and the time.
    private func goToTimeButton(@ViewBuilder label: () -> some View) -> some View {
        let label = label()
        return Button {
            goToTimeInvalid = false
            goToTimeShown = true
        } label: {
            label.frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Go to Time")
        .accessibilityValue(timeLabel)
    }

    private var timeLabel: String {
        let position = Int(scrubbing ?? engine.position)
        guard engine.duration > 0 else { return Format.clock(position) }
        return "\(Format.clock(position)) / −\(Format.clock(max(Int(engine.duration) - position, 0)))"
    }

    private static func speedText(_ rate: Float) -> String {
        rate == 1 ? "1×" : String(format: "%g×", rate)
    }

    /// Where the picture sits: aspect-fit inside the screen, or the whole screen when filling.
    private func videoRect(in size: CGSize) -> CGRect { videoRect(in: CGRect(origin: .zero, size: size)) }

    /// The same inside `area`, centered (or on its bottom edge: half-folded, the picture sits on the fold).
    private func videoRect(in area: CGRect, onBottom: Bool = false) -> CGRect {
        let video = engine.presentationSize
        guard !chrome.fillsScreen, video.width > 0, video.height > 0 else { return area }
        let scale = min(area.width / video.width, area.height / video.height)
        let fitted = CGSize(width: video.width * scale, height: video.height * scale)
        let y = onBottom ? area.maxY - fitted.height : area.minY + (area.height - fitted.height) / 2
        return CGRect(x: area.minX + (area.width - fitted.width) / 2, y: y, width: fitted.width, height: fitted.height)
    }
}

// MARK: - iPhone Duo

extension PlayerControlsView {
    // MARK: Open: down the side

    /// The column's width (its buttons plus padding): the side rail's.
    fileprivate static let sideColumnWidth = StatusColumn.railWidth

    /// iPhone Duo open: close and title top left, progress along the bottom, and transport and options in a column
    /// in the status bar's strip, under the status bar (mockup "Open · Player").
    fileprivate func sideControls(edge: HorizontalEdge, proxy: GeometryProxy) -> some View {
        let insets = proxy.safeAreaInsets
        let strip = edge == .leading ? insets.leading : insets.trailing
        let column = sideColumnSpace(edge, proxy: proxy)
        return ZStack {
            LinearGradient(stops: [.init(color: .black.opacity(0.55), location: 0), .init(color: .clear, location: 0.22),
                                   .init(color: .clear, location: 0.72), .init(color: .black.opacity(0.7), location: 1)],
                           startPoint: .top, endPoint: .bottom)
                .allowsHitTesting(false)
            LinearGradient(colors: [.clear, .black.opacity(0.55)],
                           startPoint: edge == .trailing ? .leading : .trailing, endPoint: edge == .trailing ? .trailing : .leading)
                .frame(width: column + 116)
                .frame(maxWidth: .infinity, alignment: edge == .trailing ? .trailing : .leading)
                .allowsHitTesting(false)
            VStack(spacing: 0) {
                topBar(airPlayAndPiPHere: false)
                Spacer()
                VStack(spacing: 10) {
                    scrubber
                    HStack(spacing: 12) {
                        goToTimeButton { Text(timeLabel).font(.caption.monospacedDigit()).foregroundStyle(.white.opacity(0.8)) }
                        Spacer(minLength: 8)
                        sleepMenu
                        pillButton(chrome.fillsScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                                   title: nil, label: chrome.fillsScreen ? "Fit to screen" : "Fill screen") { toggleFill() }
                    }
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .safeAreaPadding(.all)
            // The player's own safe area doesn't include the status bar's strip: keep clear of the column.
            .padding(edge == .leading ? .leading : .trailing, max(0, column - strip))
            ViewThatFits(in: .vertical) {
                sideColumn(labels: true)
                sideColumn(labels: false)
                ScrollView(.vertical, showsIndicators: false) { sideColumn(labels: false) }
                    .frame(width: Self.sideColumnWidth)
            }
            .frame(width: column)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: edge == .leading ? .topLeading : .topTrailing)
            .padding(.top, StatusColumn.measure(proxy).bottom(edge))
            .padding(.bottom, insets.bottom + 4)
        }
    }

    /// How wide the side column's space is, at the screen's edge: the status bar's column (84 pt on iPhone Duo; the
    /// player's own safe area leaves it out), at least the column itself (`StatusColumn.space`).
    fileprivate func sideColumnSpace(_ edge: HorizontalEdge, proxy: GeometryProxy) -> CGFloat {
        StatusColumn.measure(proxy).space(edge, strip: edge == .leading ? proxy.safeAreaInsets.leading : proxy.safeAreaInsets.trailing)
    }

    /// Back 10 s, play/pause, forward 10 s; subtitles, audio, Picture in Picture, AirPlay, speed; next episode.
    private func sideColumn(labels: Bool) -> some View {
        VStack(spacing: labels ? 4 : 2) {
            sideButton("gobackward.10", title: nil, label: "Skip back 10 seconds", key: .leftArrow) { skip(-10) }
            playButton(size: 56, symbolSize: 22, background: .white.opacity(0.18), foreground: .white)
            sideButton("goforward.10", title: nil, label: "Skip forward 10 seconds", key: .rightArrow) { skip(10) }
            columnDivider
            if chrome.subtitles != nil {
                sideButton(subtitlesShowing ? "captions.bubble.fill" : "captions.bubble", title: labels ? "Subtitles" : nil,
                           label: "Subtitles") { showOptions = true }
            }
            if hasAudioChoice {
                audioMenu(.side(title: labels))
                    .accessibilityShowsLargeContentViewer { Label("Audio", systemImage: "speaker.wave.2") }
            }
            if chrome.pipSupported {
                sideButton(chrome.pipActive ? "pip.exit" : "pip.enter", title: labels ? "PiP" : nil, label: "Picture in Picture") {
                    chrome.onTogglePiP()
                }
            }
            airPlayButton(title: labels ? "AirPlay" : nil, width: 56, height: labels ? 50 : 44)
            Menu {
                speedChoices
            } label: {
                SideItem(text: Self.speedText(engine.rate), title: labels ? "Speed" : nil)
            }
            .tint(.white)
            .accessibilityLabel("Playback speed")
            .accessibilityShowsLargeContentViewer { Text("Playback speed, \(Self.speedText(engine.rate))") }
            if let label = chrome.nextLabel {
                columnDivider
                sideButton("forward.end.fill", title: labels ? "Next" : nil, label: "Next episode \(label)") { chrome.onNext() }
            }
        }
        .padding(.vertical, 10)
        .foregroundStyle(.white)
        .frame(width: Self.sideColumnWidth)
        .glassRounded(Self.sideColumnWidth / 2)
        .shadow(color: .black.opacity(0.3), radius: 18, y: 6)
    }

    private var columnDivider: some View {
        Rectangle().fill(.white.opacity(0.18)).frame(width: 34, height: 1).padding(.vertical, 4).accessibilityHidden(true)
    }

    private var subtitlesShowing: Bool { chrome.subtitles?.isShowing == true || engine.embeddedSubtitleID != nil }

    private func sideButton(_ symbol: String, title: String?, label: String, key: KeyEquivalent? = nil,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            SideItem(symbol: symbol, title: title)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityShowsLargeContentViewer { Label(title ?? label, systemImage: symbol) }
        .modifier(OptionalShortcut(key: key))
    }

    /// Play/pause (Space), with the buffering spinner, in the side column and below the fold.
    private func playButton(size: CGFloat, symbolSize: CGFloat, background: Color, foreground: Color) -> some View {
        Button { engine.togglePlay(); poke() } label: {
            ZStack {
                if engine.isBuffering, engine.isPlaying {
                    ProgressView().tint(foreground)
                } else {
                    Image(systemName: engine.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: symbolSize, weight: .semibold))
                        .contentTransition(.symbolEffect(.replace))
                }
            }
            .foregroundStyle(foreground)
            .frame(width: size, height: size)
            .background(background, in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(engine.isPlaying ? "Pause" : "Play")
        .keyboardShortcut(.space, modifiers: [])
    }

    /// AirPlay with a label: the system's button, invisible, over the app's own icon (blue while the TV plays it).
    private func airPlayButton(title: String?, width: CGFloat?, height: CGFloat, large: Bool = false) -> some View {
        ZStack {
            SideItem(symbol: engine.kind == .apple ? "airplayvideo" : "airplayaudio", title: title, large: large)
                .foregroundStyle(engine.isExternalPlayback ? Color.blue : Color.white)
                .accessibilityHidden(true)
            RoutePicker(prefersVideo: engine.kind == .apple, drawsIcon: false)
                .accessibilityLabel("AirPlay")
        }
        .frame(width: width, height: height)
        .frame(maxWidth: width == nil ? .infinity : nil)
    }

    // MARK: Half-folded: below the fold

    /// iPhone Duo half-folded like a laptop: the picture above the fold (the controller puts it there), and below it
    /// the title, progress, big transport, Subtitles / Audio / Episodes / AirPlay and Up next, over the picture's
    /// reflection (mockup "Half-folded").
    fileprivate func halfFoldedScreen(fold: CGRect, proxy: GeometryProxy) -> some View {
        let size = proxy.size
        // The picture's frame (the controller puts it there; it's the fitted picture itself, or the whole part above
        // the fold while filling or before the picture's size is known).
        let video = pictureFrame(.halfFolded(fold: fold), proxy: proxy) ?? CGRect(origin: .zero, size: size)
        let deckTop = fold.midY
        return ZStack(alignment: .top) {
            // Above the fold: the picture's gestures and what sits on it.
            ZStack {
                gestureSurface(width: size.width)
                if engine.isBuffering, engine.isPlaying {
                    ProgressView().controlSize(.large).tint(.white)
                }
                skipIndicator(width: size.width)
                progressNotices
                if chrome.nextUpCard != .hidden, let next = chrome.nextUp {
                    NextUpCard(next: next, chrome: chrome, regular: regular, liftedBy: 0)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    SkipIntroOverlay(chrome: chrome, regular: regular, liftedBy: 0)
                }
            }
            .frame(width: size.width, height: fold.minY)
            if let subtitles = chrome.subtitles {
                SubtitleOverlayView(finder: subtitles, engine: engine, videoRect: video, style: chrome.subtitleStyle, liftedBy: 0)
                    .frame(width: size.width, height: size.height)
            }
            ZStack(alignment: .top) {
                deckBackdrop(video: video, width: size.width, height: size.height - deckTop)
                Rectangle().fill(.white.opacity(0.12)).frame(height: 1).accessibilityHidden(true)
                ViewThatFits(in: .vertical) {
                    deck
                    ScrollView(.vertical, showsIndicators: false) { deck }
                }
                .padding(.top, max(0, fold.maxY - deckTop) + 12)
                .padding(.horizontal, max(32, max(proxy.safeAreaInsets.leading, proxy.safeAreaInsets.trailing) + 16))
                .padding(.bottom, proxy.safeAreaInsets.bottom + 12)
            }
            .frame(width: size.width, height: max(0, size.height - deckTop))
            .clipped()
            .frame(maxHeight: .infinity, alignment: .bottom)
            if let notice = engine.airPlayNotice, chrome.failure == nil {
                AirPlayNotice(text: notice, regular: regular)
            }
            if let failure = chrome.failure {
                PlayerFailureView(message: failure, link: chrome.failureLink, close: chrome.onClose)
            }
        }
        .task {
            // Read now (it may have changed while another layout showed), then follow it while this one shows.
            lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            for await _ in NotificationCenter.default.publisher(for: Notification.Name.NSProcessInfoPowerStateDidChange)
                .map({ _ in () }).receive(on: RunLoop.main).values {
                lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
    }

    /// The reflection and the glow, unless Reduce Transparency or Low Power Mode is on.
    private var foldEffects: Bool { !reduceTransparency && !lowPower }

    /// The picture mirrored upside down as if on a glossy table: blurred, a little more saturated, about half as
    /// strong at the fold and gone by 85% of the way down, under a dark scrim that keeps the controls readable. Plain
    /// dark without the effects (and while the TV shows the picture over AirPlay).
    private func deckBackdrop(video: CGRect, width: CGFloat, height: CGFloat) -> some View {
        ZStack(alignment: .top) {
            Color(red: 0.02, green: 0.02, blue: 0.024)
            if foldEffects, !engine.isExternalPlayback, video.width > 0, video.height > 0 {
                let _ = chrome.pictureVersion
                let small: CGFloat = 0.25
                // Drawn and blurred at a quarter of the picture's size (the blur's 3.5 pt there is 14 pt once scaled
                // back up), then flipped about its top edge and moved down by its height, so it starts right under the fold.
                VideoReflection(player: engine.backend.mirrorPlayer, source: engine.backend.videoView, scale: small,
                                fill: chrome.fillsScreen, playing: engine.isPlaying)
                    .frame(width: video.width * small, height: video.height * small)
                    .blur(radius: 14 * small)
                    .saturation(1.3)
                    .scaleEffect(x: 1.06 / small, y: -1.06 / small, anchor: .top)
                    .offset(x: video.midX - width / 2, y: video.height * 1.06)
                    .opacity(0.5)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .mask {
                        LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.35), location: 0.45),
                                               .init(color: .clear, location: 0.85)], startPoint: .top, endPoint: .bottom)
                    }
                LinearGradient(stops: [.init(color: .black.opacity(0.3), location: 0), .init(color: .black.opacity(0.6), location: 0.55),
                                       .init(color: .black.opacity(0.85), location: 1)], startPoint: .top, endPoint: .bottom)
            }
        }
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var deck: some View {
        let glow = foldEffects ? PlayerStage.glow(hingeAngle: chrome.hingeAngle) : 0
        return VStack(spacing: 16) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(chrome.title).font(.title3.weight(.bold)).lineLimit(1)
                    if let subtitle = chrome.subtitle {
                        Text(subtitle).font(.subheadline).foregroundStyle(.white.opacity(0.72)).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if chrome.playingFromDevice {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .accessibilityLabel("On this device")
                }
                if chrome.pipSupported {
                    deckCircle(chrome.pipActive ? "pip.exit" : "pip.enter", label: "Picture in Picture") { chrome.onTogglePiP() }
                }
                deckCircle("xmark", label: "Close", key: .escape) { chrome.onClose() }
            }
            VStack(spacing: 6) {
                scrubber
                HStack(spacing: 10) {
                    goToTimeButton { Text(Format.clock(Int(scrubbing ?? engine.position))) }
                    Spacer(minLength: 8)
                    sleepMenu
                    speedMenu
                    pillButton(chrome.fillsScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right",
                               title: nil, label: chrome.fillsScreen ? "Fit to screen" : "Fill screen") { toggleFill() }
                    Spacer(minLength: 8)
                    Text(engine.duration > 0 ? "−\(Format.clock(max(Int(engine.duration) - Int(scrubbing ?? engine.position), 0)))" : "")
                }
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
            }
            HStack(spacing: 56) {
                deckSkip(back: true)
                playButton(size: 76, symbolSize: 28, background: .white, foreground: .black)
                deckSkip(back: false)
            }
            HStack(spacing: 10) {
                if chrome.subtitles != nil {
                    deckTile(subtitlesShowing ? "captions.bubble.fill" : "captions.bubble", title: "Subtitles", glow: glow) {
                        showOptions = true
                    }
                }
                if hasAudioChoice {
                    audioMenu(.deck(glow: glow, plain: !foldEffects))
                }
                if let details = chrome.detailsLabel {
                    let show = chrome.subtitle != nil
                    deckTile(show ? "list.bullet.rectangle" : "info.circle", title: show ? "Episodes" : "Details", glow: glow) {
                        chrome.onDetails()
                    }
                    .accessibilityHint(show ? "Closes the player and opens the show's page." : details)
                }
                airPlayButton(title: "AirPlay", width: nil, height: 64, large: true)
                    .modifier(FoldTileBackground(glow: glow, plain: !foldEffects))
            }
            if let next = chrome.nextUp {
                upNext(next, glow: glow)
            }
        }
        .foregroundStyle(.white)
    }

    private func deckCircle(_ symbol: String, label: String, key: KeyEquivalent? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(.white.opacity(0.12), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .modifier(OptionalShortcut(key: key))
    }

    private func deckSkip(back: Bool) -> some View {
        Button { skip(back ? -10 : 10) } label: {
            Image(systemName: back ? "gobackward.10" : "goforward.10")
                .font(.system(size: 32, weight: .medium))
                .frame(width: 60, height: 60)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(back ? "Skip back 10 seconds" : "Skip forward 10 seconds")
        .keyboardShortcut(back ? .leftArrow : .rightArrow, modifiers: [])
    }

    private func deckTile(_ symbol: String, title: String, glow: Double, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            DeckTileFace(symbol: symbol, title: title, glow: glow, plain: !foldEffects)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    private func upNext(_ next: NextUp, glow: Double) -> some View {
        HStack(spacing: 14) {
            RemoteImage(path: next.stillPath, size: "w300", seed: next.name)
                .frame(width: 104, height: 58)
                .clipShape(RoundedRectangle(cornerRadius: 9))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(upNextStatus ?? "Up next").font(.caption).foregroundStyle(.white.opacity(0.72)).lineLimit(2)
                Text("\(next.label) · \(next.name)").font(.subheadline.weight(.semibold)).lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            if case .failed? = chrome.nextUpGetting {
                Button("Choose Version") { chrome.onChooseNextVersion() }
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 16).frame(minHeight: 44)
                    .background(.white.opacity(0.14), in: Capsule())
                    .buttonStyle(.plain)
            } else {
                Button { chrome.onNext() } label: {
                    Text(next.isInPutio ? "Play Next" : chrome.nextUpGetting == nil ? "Get" : "Getting…")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 16).frame(minHeight: 44)
                        .background(.white.opacity(0.14), in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(chrome.nextUpGetting != nil)
                .accessibilityLabel(next.isInPutio ? "Next episode, \(next.label)" : "Get next episode, \(next.label)")
            }
        }
        .padding(10)
        .modifier(FoldTileBackground(glow: glow * 0.5, plain: !foldEffects, radius: 16))
    }

    private var upNextStatus: String? {
        switch chrome.nextUpGetting {
        case .searching?: "Matching…"
        case let .downloading(percent)?: "Getting it from put.io… \(percent)%"
        case let .failed(message)?: message
        case nil: nil
        }
    }
}

/// iPhone Duo open: padding on the side column's edge. Nothing at all in the other layouts (no modifier).
private struct SideColumnClearance: ViewModifier {
    let stage: PlayerStage
    let width: CGFloat

    func body(content: Content) -> some View {
        if case let .side(edge) = stage {
            content
                .padding(edge == .leading ? .leading : .trailing, width)
                .animation(.easeInOut(duration: 0.2), value: width)
        } else {
            content
        }
    }
}

/// The Audio button: its face drawn like the buttons beside it, and over it a UIKit menu button listing the tracks
/// (language, name, channels), the one playing checked. VoiceOver reads the one playing as its value.
/// UIKit, not a SwiftUI Menu: it says when the menu opens and closes (a SwiftUI Menu doesn't, and the controls then
/// never hid again), and redrawing the face on every tick of the clock or glow doesn't rebuild an open menu.
private struct AudioMenu: View {
    enum Look {
        /// The bottom bar's capsule, "Audio" beside the icon on a regular width.
        case pill(title: Bool)
        /// iPhone Duo open: the side column.
        case side(title: Bool)
        /// iPhone Duo half-folded: a tile below the fold.
        case deck(glow: Double, plain: Bool)
    }

    let engine: PlayerEngine
    let tracks: [PlayerAudioTrack]
    let current: String?
    let look: Look
    @Binding var open: Bool

    var body: some View {
        face
            .accessibilityHidden(true)
            .overlay {
                AudioMenuButton(tracks: tracks, current: current,
                                choose: { engine.selectAudio(id: $0) }, setOpen: { open = $0 })
            }
    }

    @ViewBuilder private var face: some View {
        switch look {
        case let .pill(title):
            PillFace(symbol: "speaker.wave.2", title: title ? "Audio" : nil)
        case let .side(title):
            SideItem(symbol: "speaker.wave.2", title: title ? "Audio" : nil)
        case let .deck(glow, plain):
            DeckTileFace(symbol: "speaker.wave.2", title: "Audio", glow: glow, plain: plain)
        }
    }
}

/// A clear button over the Audio face whose tap opens the tracks' menu.
private struct AudioMenuButton: UIViewRepresentable {
    let tracks: [PlayerAudioTrack]
    let current: String?
    let choose: (String) -> Void
    let setOpen: (Bool) -> Void

    func makeUIView(context: Context) -> MenuButton {
        let button = MenuButton(type: .custom)
        button.showsMenuAsPrimaryAction = true
        // English first, top to bottom, whichever way the menu opens.
        button.preferredMenuElementOrder = .fixed
        button.accessibilityLabel = "Audio"
        button.accessibilityIdentifier = "player-audio"
        button.showsLargeContentViewer = true
        button.largeContentTitle = "Audio"
        button.largeContentImage = UIImage(systemName: "speaker.wave.2")
        return button
    }

    func updateUIView(_ button: MenuButton, context: Context) {
        button.setOpen = setOpen
        button.accessibilityValue = tracks.first { $0.id == current }?.name
        // Only a change of tracks or of the one playing rebuilds the menu (an open menu keeps its taps).
        let shown = tracks.map(\.id) + tracks.map(\.name) + [current ?? ""]
        guard shown != button.shown else { return }
        button.shown = shown
        // Before a track is known none is checked.
        button.menu = UIMenu(options: .singleSelection, children: tracks.map { track in
            UIAction(title: track.name, state: track.id == current ? .on : .off) { [weak button] _ in
                choose(track.id)
                button?.setOpen?(false)
            }
        })
    }
}

/// Says when its menu opens and closes (however it closes: a choice, a tap outside, Esc).
/// On a Mac the menu is AppKit's: the interaction ends as soon as it opens, and AppKit says when it closes.
private final class MenuButton: UIButton {
    var setOpen: ((Bool) -> Void)?
    var shown: [String] = []
    #if targetEnvironment(macCatalyst)
    /// This button just opened a menu, which AppKit is about to show; then AppKit is showing it.
    private var opening = false
    private var showing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appKitMenuBegan), name: Notification.Name("NSMenuDidBeginTrackingNotification"), object: nil)
        center.addObserver(self, selector: #selector(appKitMenuEnded), name: Notification.Name("NSMenuDidEndTrackingNotification"), object: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func appKitMenuBegan() {
        guard opening else { return }
        opening = false
        showing = true
        setOpen?(true)
    }

    @objc private func appKitMenuEnded() {
        guard showing else { return }
        showing = false
        setOpen?(false)
    }
    #endif

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        #if targetEnvironment(macCatalyst)
        opening = true
        #else
        setOpen?(true)
        #endif
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         willEndFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        #if !targetEnvironment(macCatalyst)
        setOpen?(false)
        #endif
    }
}

/// The bottom bar's capsule button face: an icon, with its title on a regular width.
private struct PillFace: View {
    let symbol: String
    let title: String?

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
            if let title { Text(title) }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 12).frame(minWidth: 44, minHeight: 44)
        .glassCapsule()
        .contentShape(Capsule())
    }
}

/// A half-folded tile's face (below the fold).
private struct DeckTileFace: View {
    let symbol: String
    let title: String
    let glow: Double
    let plain: Bool

    var body: some View {
        SideItem(symbol: symbol, title: title, large: true)
            .frame(maxWidth: .infinity)
            .frame(height: 64)
            .modifier(FoldTileBackground(glow: glow, plain: plain))
            .contentShape(RoundedRectangle(cornerRadius: 18))
    }
}

/// A button's face in the side column (icon or text over a small label) or a half-folded tile (`large`).
private struct SideItem: View {
    var symbol: String?
    var text: String?
    var title: String?
    var large = false

    var body: some View {
        VStack(spacing: large ? 6 : 3) {
            Group {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: large ? 20 : 19, weight: .semibold))
                } else if let text {
                    Text(text).font(.system(size: 15, weight: .bold)).monospacedDigit()
                }
            }
            .frame(height: 24)
            if let title {
                Text(title)
                    .font(.system(size: large ? 12 : 10, weight: .semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(width: large ? nil : 56, height: large ? nil : (title == nil ? 44 : 50))
        .contentShape(Rectangle())
    }
}

/// Timeline with buffered range, a draggable thumb and a time bubble while scrubbing.
struct Scrubber: View {
    let position: Double
    let duration: Double
    let buffered: Double
    let onScrub: (Double) -> Void
    let onCommit: (Double) -> Void
    @State private var dragging = false

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let progress = duration > 0 ? min(max(position / duration, 0), 1) : 0
            let loaded = duration > 0 ? min(max(buffered / duration, 0), 1) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                Capsule().fill(.white.opacity(0.35)).frame(width: width * loaded)
                Capsule().fill(.white).frame(width: width * progress)
                Circle().fill(.white)
                    .frame(width: dragging ? 22 : 14, height: dragging ? 22 : 14)
                    .shadow(color: .black.opacity(0.4), radius: 4)
                    .offset(x: width * progress - (dragging ? 11 : 7))
                if dragging {
                    Text(Format.clock(Int(position)))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .padding(.horizontal, 8).padding(.vertical, 4)
                        .glassCapsule()
                        .fixedSize()
                        .offset(x: min(max(width * progress - 28, 0), width - 64), y: -30)
                }
            }
            .frame(height: dragging ? 8 : 5)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                guard duration > 0 else { return }
                dragging = true
                onScrub(min(max(value.location.x / width, 0), 1) * duration)
            }.onEnded { value in
                guard duration > 0 else { return }
                dragging = false
                onCommit(min(max(value.location.x / width, 0), 1) * duration)
            })
            .animation(.snappy(duration: 0.15), value: dragging)
        }
        .frame(height: 28)
        .accessibilityElement()
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(Format.clock(Int(position))) of \(Format.clock(Int(duration)))")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onCommit(min(position + 10, duration))
            case .decrement: onCommit(max(position - 10, 0))
            @unknown default: break
            }
        }
    }
}

/// AirPlay button. `drawsIcon` false: the button is invisible (but still takes the tap) over an icon drawn by the
/// caller.
struct RoutePicker: UIViewRepresentable {
    var prefersVideo = true
    var drawsIcon = true

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = drawsIcon ? .white : .clear
        picker.activeTintColor = drawsIcon ? .systemBlue : .clear
        picker.prioritizesVideoDevices = prefersVideo
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) { uiView.prioritizesVideoDevices = prefersVideo }
}

/// The built-in player is on and AirPlay is the audio route: says plainly that only the sound goes there.
private struct AirPlayNotice: View {
    let text: String
    let regular: Bool

    var body: some View {
        VStack {
            Label(text, systemImage: "airplayaudio")
                .font(.footnote.weight(.medium))
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .glassRounded(16)
                .frame(maxWidth: 460)
                .padding(.top, regular ? 96 : 72)
            Spacer()
        }
        .safeAreaPadding(.horizontal)
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
    }
}

struct PlayerFailureView: View {
    let message: String
    let link: URL?
    let close: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(spacing: 14) {
                Text(message).multilineTextAlignment(.center)
                if let link {
                    Link("Open in put.io", destination: link).buttonStyle(.glassPill)
                }
                Button("Close", action: close).buttonStyle(.primaryPill)
            }
            .padding(28)
            .glassRounded(24)
            .padding(40)
        }
    }
}


enum NextUpCardState: Equatable {
    case hidden
    /// The credits have started.
    case credits
    /// The episode has ended.
    case end
}

enum NextUpGetting: Equatable {
    case searching
    case downloading(percent: Int)
    case failed(String)
}

/// Skip Intro at the bottom right over the video while playback is inside the intro, whether or not the controls show
/// (above them when they do); "Intro skipped" in its place for 3 s after the automatic skip.
struct SkipIntroOverlay: View {
    let chrome: PlayerChrome
    let regular: Bool
    let liftedBy: CGFloat

    var body: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                if chrome.skipIntroOffered {
                    Button { chrome.onSkipIntro() } label: {
                        Label("Skip Intro", systemImage: "forward.fill").lineLimit(1).fixedSize()
                    }
                    .buttonStyle(.glassPill)
                    .accessibilityLabel("Skip Intro")
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                } else if chrome.introSkippedNotice {
                    Label("Intro skipped", systemImage: "forward.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18).padding(.vertical, 11)
                        .glassCapsule()
                        .transition(.opacity)
                }
            }
        }
        .padding(.horizontal, regular ? 32 : 20)
        .padding(.bottom, liftedBy + (regular ? 28 : 16))
        .safeAreaPadding(.all)
    }
}

/// Netflix-style Next Episode: a picture and title of the next episode, Watch Credits, and a Next Episode button that
/// fills up as it counts down, then plays. Not in put.io yet: Get Next Episode sends it there and plays when ready.
struct NextUpCard: View {
    let next: NextUp
    let chrome: PlayerChrome
    let regular: Bool
    let liftedBy: CGFloat
    @State private var fill: Double = 0

    private var counting: Bool { chrome.nextUpAutoplay && next.isInPutio && chrome.nextUpGetting == nil }

    var body: some View {
        VStack {
            Spacer()
            HStack {
                Spacer()
                card.frame(width: regular ? 400 : 360)
            }
        }
        .padding(.horizontal, regular ? 32 : 20)
        .padding(.bottom, liftedBy + (regular ? 28 : 16))
        .safeAreaPadding(.all)
        .task(id: chrome.nextUpCard) { await countdown() }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                RemoteImage(path: next.stillPath, size: "w300", seed: next.name)
                    .frame(width: regular ? 136 : 104, height: regular ? 76 : 58)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 3) {
                    Text("NEXT EPISODE").font(.caption2.weight(.bold)).tracking(1.5).foregroundStyle(.white.opacity(0.6))
                    Text("\(next.label) · \(next.name)").font(.subheadline.weight(.semibold)).lineLimit(2)
                    if regular, !next.overview.isEmpty {
                        Text(next.overview).font(.caption).foregroundStyle(.white.opacity(0.7)).lineLimit(2)
                    }
                }
            }
            status
            HStack(spacing: 10) {
                Button { chrome.onWatchCredits() } label: { Text("Watch Credits").lineLimit(1).fixedSize() }
                    .buttonStyle(.glassPill)
                    .opacity(chrome.nextUpCard == .credits ? 1 : 0)
                    .disabled(chrome.nextUpCard != .credits)
                primary
            }
        }
        .padding(14)
        .glassRounded(22)
        .foregroundStyle(.white)
    }

    @ViewBuilder private var status: some View {
        switch chrome.nextUpGetting {
        case .searching?:
            Label("Matching…", systemImage: "magnifyingglass").font(.caption).foregroundStyle(.white.opacity(0.75))
        case let .downloading(percent)?:
            VStack(alignment: .leading, spacing: 4) {
                Text("Getting it from put.io… \(percent)%").font(.caption).foregroundStyle(.white.opacity(0.75))
                ProgressView(value: Double(percent), total: 100).tint(.white)
            }
        case let .failed(message)?:
            Text(message).font(.caption).foregroundStyle(.white.opacity(0.75))
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder private var primary: some View {
        if case .failed? = chrome.nextUpGetting {
            Button { chrome.onChooseNextVersion() } label: { Label("Choose Version", systemImage: "square.stack.3d.up") }
                .buttonStyle(.primaryPill)
        } else if next.isInPutio {
            Button { chrome.onNext() } label: {
                Label("Next Episode", systemImage: "play.fill")
                    .lineLimit(1)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18).frame(height: 44)
                    .frame(maxWidth: .infinity)
                    .background {
                        // Fills left to right as it counts down, like Netflix.
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.75))
                                Capsule().fill(.white).frame(width: proxy.size.width * (counting ? fill : 1))
                            }
                        }
                    }
                    .clipShape(Capsule())
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Next episode, \(next.label)")
        } else {
            Button { chrome.onNext() } label: {
                Label(chrome.nextUpGetting == nil ? "Get Next Episode" : "Getting…", systemImage: "icloud.and.arrow.down")
                    .lineLimit(1).minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.primaryPill)
            .disabled(chrome.nextUpGetting != nil)
        }
    }

    private func countdown() async {
        fill = 0
        guard counting, chrome.nextUpCard != .hidden else { return }
        withAnimation(.linear(duration: NextUp.countdown)) { fill = 1 }
        try? await Task.sleep(for: .seconds(NextUp.countdown))
        guard !Task.isCancelled, counting, chrome.nextUpCard != .hidden else { return }
        chrome.onNext()
    }
}

/// "Converting for Apple devices": put.io turns a video Apple devices can't play into an MP4 first.
private struct ConversionCard: View {
    let state: VideoConversions.State

    var body: some View {
        VStack(spacing: 12) {
            switch state {
            case let .converting(percent):
                ProgressRing(progress: Double(percent) / 100, lineWidth: 5)
                    .frame(width: 54, height: 54)
                    .overlay { Text("\(percent)%").font(.caption.monospacedDigit().weight(.semibold)) }
                    .animation(.easeInOut, value: percent)
                Text("Converting for Apple devices").font(.headline)
            default:
                ProgressView().controlSize(.large).tint(.white).frame(width: 54, height: 54)
                Text("Waiting for put.io to convert it").font(.headline)
            }
            Text("This video's format doesn't play on iPhone and iPad as it is, so put.io is converting it. It plays by itself when it's ready. You can close the player: it keeps converting, and shows how far when you come back.")
                .font(.footnote).foregroundStyle(.white.opacity(0.75)).multilineTextAlignment(.center)
        }
        .padding(22)
        .frame(maxWidth: 380)
        .glassRounded(22)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
    }

    private var label: String {
        if case let .converting(percent) = state { return "Converting for Apple devices, \(percent) percent" }
        return "Waiting for put.io to convert it"
    }
}

/// A key (without ⌘) for a button, when there is one.
private struct OptionalShortcut: ViewModifier {
    let key: KeyEquivalent?

    func body(content: Content) -> some View {
        if let key { content.keyboardShortcut(key, modifiers: []) } else { content }
    }
}
