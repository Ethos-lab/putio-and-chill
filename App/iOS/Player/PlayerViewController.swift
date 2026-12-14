import AVKit
import SwiftUI
import UIKit

/// Full-screen player: the picture (Apple's player or the built-in one), Picture in Picture, and the app's SwiftUI
/// controls on top. A phone-sized screen plays in landscape; a bigger one follows the device.
@MainActor
final class PlayerViewController: UIViewController, @MainActor AVPictureInPictureControllerDelegate {
    let engine: PlayerEngine
    let chrome: PlayerChrome
    /// Holds the current player's picture view (it changes when the built-in player takes over).
    private let videoContainer = UIView()
    private var pip: AVPictureInPictureController?
    /// Picture in Picture is being closed because the picture changed underneath it: set it up again once it has.
    private var rebuildPiPAfterStop = false
    /// Where the picture goes when it doesn't fill the screen (iPhone Duo half-folded: above the fold).
    private var pictureFrame: CGRect?
    /// The SwiftUI controls over the picture; they also decide whether the status bar shows.
    private var controls: UIViewController?

    /// Picture in Picture started (the full-screen player gets out of the way) / ended.
    var onPiPChanged: (Bool) -> Void = { _ in }
    /// The user tapped "back to full screen" in the PiP window.
    var onPiPRestore: (@escaping (Bool) -> Void) -> Void = { $0(true) }

    init(engine: PlayerEngine, chrome: PlayerChrome) {
        self.engine = engine
        self.chrome = chrome
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        // The allowed orientations follow the size classes (`landscapeOnly`), which change when an iPhone Duo is
        // folded or unfolded mid-video: ask again then.
        registerForTraitChanges([UITraitHorizontalSizeClass.self, UITraitVerticalSizeClass.self]) { (controller: PlayerViewController, _: UITraitCollection) in
            controller.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        view.backgroundColor = .black
        videoContainer.frame = view.bounds
        videoContainer.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(videoContainer)
        showPicture()
        followHinge()

        let controls = UIHostingController(rootView: PlayerControlsView(engine: engine, chrome: chrome).readsSideRailEdge())
        self.controls = controls
        controls.view.backgroundColor = .clear
        controls.view.frame = view.bounds
        controls.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addChild(controls)
        view.addSubview(controls.view)
        controls.didMove(toParent: self)
        setNeedsStatusBarAppearanceUpdate()

        chrome.onSwipeDownChanged = { [weak self] drag in self?.followSwipe(drag) }
        chrome.onSwipeDownEnded = { [weak self] drag, predicted in self?.endSwipe(drag, predicted: predicted) }
        chrome.onFillChanged = { [weak self] fill in self?.engine.setFill(fill) }
        chrome.onPictureFrameChanged = { [weak self] frame in self?.placePicture(frame) }
        chrome.onTogglePiP = { [weak self] in
            guard let pip = self?.pip else { return }
            pip.isPictureInPictureActive ? pip.stopPictureInPicture() : pip.startPictureInPicture()
        }
        engine.onBackendChanged = { [weak self] in self?.showPicture() }
        engine.onPictureSourceChanged = { [weak self] in
            self?.setUpPictureInPicture()
            self?.chrome.pictureVersion += 1
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        if let pictureFrame { videoContainer.frame = pictureFrame }
    }

    /// The picture fills the screen (nil), or sits in `frame` (iPhone Duo half-folded: above the fold).
    private func placePicture(_ frame: CGRect?) {
        guard frame != pictureFrame else { return }
        pictureFrame = frame
        videoContainer.clipsToBounds = frame != nil
        UIView.animate(withDuration: 0.3, delay: 0, options: [.beginFromCurrentState, .curveEaseInOut]) {
            self.videoContainer.frame = frame ?? self.view.bounds
        }
    }

    /// iPhone Duo (iOS 27.1+): whether the hinge is half-folded, and its angle, for the controls' layout and the glow
    /// on their tiles. Nothing happens on a device without a hinge (the update's hinge is nil).
    private func followHinge() {
        guard #available(iOS 27.1, *) else { return }
        let interaction = UIHingeInteraction { [weak self] _, update in
            guard let self else { return }
            let hinge = update.hinge
            if chrome.hasHinge != (hinge != nil) { chrome.hasHinge = hinge != nil }
            let halfOpen = hinge?.status == .partiallyOpen
            if chrome.hingeHalfOpen != halfOpen { chrome.hingeHalfOpen = halfOpen }
            let angle = Double(hinge?.angle ?? .pi)
            // Only a change the glow can show (about a degree): the angle can update often while folding.
            if abs(chrome.hingeAngle - angle) > 0.015 { chrome.hingeAngle = angle }
        }
        view.addInteraction(interaction)
    }

    /// Puts the current player's picture on screen (again, after the built-in player took over).
    private func showPicture() {
        videoContainer.subviews.forEach { $0.removeFromSuperview() }
        let picture = engine.backend.videoView
        picture.frame = videoContainer.bounds
        picture.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        videoContainer.addSubview(picture)
        engine.setFill(chrome.fillsScreen)
        setUpPictureInPicture()
        chrome.pictureVersion += 1
    }

    /// Picture in Picture for whatever draws the picture now. The built-in player's layer only exists once it has
    /// loaded, so this runs again when it changes.
    private func setUpPictureInPicture() {
        if let pip, pip.isPictureInPictureActive {
            // The window would keep showing the previous player's layer (a backend switch while in PiP): close it,
            // and PiP is set up again for the new picture once it has stopped.
            rebuildPiPAfterStop = true
            pip.stopPictureInPicture()
            return
        }
        pip?.delegate = nil
        // Let go of the old controller first: made for the same layer while the old one lived, the new one read the
        // old one through the layer after it was gone (a crash on iPad when an audio switch rebuilt the picture).
        pip = nil
        pip = engine.backend.makePictureInPicture()
        pip?.canStartPictureInPictureAutomaticallyFromInline = true
        pip?.delegate = self
        chrome.pipSupported = pip != nil
    }

    /// Closes the Picture in Picture window, if there is one (the playback is being replaced or ended for good).
    func stopPictureInPicture() {
        rebuildPiPAfterStop = false
        guard let pip, pip.isPictureInPictureActive else { return }
        pip.stopPictureInPicture()
    }

    // MARK: Swipe down to close

    /// Drag the video down (from the video, not a button): it follows your finger and shrinks a little; let go far or
    /// fast enough and the player closes. The drag gesture lives in the SwiftUI controls (see PlayerControlsView).
    private func followSwipe(_ drag: CGFloat) {
        let progress = min(1, max(0, drag) / max(1, view.bounds.height))
        let scale = 1 - progress * 0.25
        view.transform = CGAffineTransform(translationX: 0, y: max(0, drag)).scaledBy(x: scale, y: scale)
        view.layer.cornerRadius = min(28, progress * 120)
        view.clipsToBounds = true
    }

    private func endSwipe(_ drag: CGFloat, predicted: CGFloat) {
        if drag > 120 || (drag > 40 && predicted > drag + 160) {
            chrome.onClose()
        } else {
            UIView.animate(withDuration: 0.35, delay: 0, usingSpringWithDamping: 0.85, initialSpringVelocity: 0) {
                self.view.transform = .identity
                self.view.layer.cornerRadius = 0
            }
        }
    }

    override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        landscapeOnly ? .landscape : .all
    }

    override var preferredInterfaceOrientationForPresentation: UIInterfaceOrientation {
        landscapeOnly ? .landscapeRight : super.preferredInterfaceOrientationForPresentation
    }

    /// A phone-sized screen (compact width, or compact height once it has turned; also iPhone Duo closed) plays in
    /// landscape only. A bigger one (iPad, Mac, iPhone Duo open) follows the device. Before the player is on screen
    /// its own size classes aren't known yet: then the screen presenting it decides.
    private var landscapeOnly: Bool {
        var traits = traitCollection
        if traits.horizontalSizeClass == .unspecified, let presenting = presentingViewController?.traitCollection {
            traits = presenting
        }
        return traits.horizontalSizeClass == .compact || traits.verticalSizeClass == .compact
    }

    override var prefersHomeIndicatorAutoHidden: Bool { true }

    /// The controls decide (`statusBarHidden` while they're hidden). Without this the system asks this controller,
    /// which never hid it: on iPad (which plays in either orientation) the clock and battery stayed over the video.
    /// Phones play in landscape only, where iOS hides the status bar anyway.
    override var childForStatusBarHidden: UIViewController? { controls }
    override var childForStatusBarStyle: UIViewController? { controls }

    // MARK: Picture in Picture

    func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        engine.backend.pictureInPictureChanged(active: true)
        chrome.pipActive = true
        onPiPChanged(true)
    }

    func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        engine.backend.pictureInPictureChanged(active: false)
        chrome.pipActive = false
        onPiPChanged(false)
        if rebuildPiPAfterStop {
            rebuildPiPAfterStop = false
            setUpPictureInPicture()
        }
    }

    func pictureInPictureController(_ controller: AVPictureInPictureController,
                                    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        onPiPRestore(completionHandler)
    }
}
