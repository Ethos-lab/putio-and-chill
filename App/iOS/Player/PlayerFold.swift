import AVFoundation
import SwiftUI
import UIKit

/// How the player lays its controls out. Only iPhone Duo (iOS 27.1+) leaves `.standard`, from what the system reports:
/// its bars down a side (`side`), or the hinge half-folded with the fold running across the screen (`halfFolded`).
enum PlayerStage: Equatable {
    /// Every other device and pose: today's controls over the picture.
    case standard
    /// Open: transport and options down the side the system puts its bars on, progress along the bottom.
    case side(HorizontalEdge)
    /// Half-folded like a laptop: the picture above the fold (its strip, in the player's space), the controls below.
    case halfFolded(fold: CGRect)

    static func resolve(railEdge: HorizontalEdge?, regularWidth: Bool, hingeHalfOpen: Bool, folds: FoldStrips) -> PlayerStage {
        if hingeHalfOpen, let level = folds.level { return .halfFolded(fold: level) }
        if let railEdge, regularWidth { return .side(railEdge) }
        return .standard
    }

    var isHalfFolded: Bool { if case .halfFolded = self { true } else { false } }

    /// How strong the half-folded tiles' glow is at this hinge angle (radians): none lying flat, full at 90° and
    /// beyond (more closed).
    static func glow(hingeAngle: Double) -> Double {
        min(1, max(0, (Double.pi - hingeAngle) / (Double.pi / 2)))
    }
}

/// The picture again, mirrored under the fold when half-folded (the effects are SwiftUI's, see the half-folded
/// layout): a second layer on the same AVPlayer, so nothing is decoded twice. Where no AVPlayer draws the picture (the
/// built-in player's software path), a copy of the picture's view five times a second while it plays (one copy, kept,
/// while paused). It's drawn at `scale` of the picture's size (the layout blurs it, then scales it back up), so the
/// blur works on a small image.
struct VideoReflection: UIViewRepresentable {
    let player: AVPlayer?
    /// The picture's view, copied when there's no AVPlayer.
    let source: UIView
    /// How big this view is next to the picture (1/4).
    let scale: CGFloat
    let fill: Bool
    let playing: Bool

    func makeUIView(context: Context) -> ReflectionSurface { ReflectionSurface() }

    func updateUIView(_ view: ReflectionSurface, context: Context) {
        view.show(player: player, source: source, scale: scale, fill: fill, playing: playing)
    }

    static func dismantleUIView(_ view: ReflectionSurface, coordinator: ()) { view.stop() }
}

final class ReflectionSurface: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    /// The AVPlayer to show while on screen: the layer is attached only while this view is in a window.
    private var player: AVPlayer?
    private weak var source: UIView?
    private var scale: CGFloat = 1
    private var playing = false
    private var timer: Timer?
    private var copy: UIView?

    init() {
        super.init(frame: .zero)
        clipsToBounds = true
        isUserInteractionEnabled = false
        backgroundColor = .clear
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func show(player: AVPlayer?, source: UIView, scale: CGFloat, fill: Bool, playing: Bool) {
        let gravity: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        if playerLayer.videoGravity != gravity { playerLayer.videoGravity = gravity }
        self.player = player
        self.source = player == nil ? source : nil
        self.scale = scale
        self.playing = playing
        refresh()
    }

    func stop() {
        player = nil
        source = nil
        refresh()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refresh()
    }

    /// Attaches what's wanted while on screen; detaches the layer and stops copying otherwise.
    private func refresh() {
        let onScreen = window != nil
        let wanted = onScreen ? player : nil
        if playerLayer.player !== wanted { playerLayer.player = wanted }
        guard onScreen, player == nil, source != nil else {
            stopCopying(removingCopy: player != nil || !onScreen || source == nil)
            return
        }
        if playing {
            startCopying()
        } else {
            // Paused: one copy of the picture as it is, then nothing until it plays again.
            stopCopying(removingCopy: false)
            if copy == nil { copyPicture() }
        }
    }

    private func startCopying() {
        guard timer == nil else { return }
        copyPicture()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.copyPicture() }
        }
    }

    private func stopCopying(removingCopy: Bool) {
        timer?.invalidate()
        timer = nil
        guard removingCopy else { return }
        copy?.removeFromSuperview()
        copy = nil
    }

    private func copyPicture() {
        guard window != nil, let source, let snapshot = source.snapshotView(afterScreenUpdates: false) else { return }
        snapshot.bounds = CGRect(origin: .zero, size: source.bounds.size)
        snapshot.transform = CGAffineTransform(scaleX: scale, y: scale)
        snapshot.center = CGPoint(x: source.bounds.width * scale / 2, y: source.bounds.height * scale / 2)
        copy?.removeFromSuperview()
        addSubview(snapshot)
        copy = snapshot
    }
}

/// A half-folded control tile: a glassy gradient with a highlight along its top edge, brighter the more the hinge is
/// closed (`glow` 0…1). `plain` (Reduce Transparency, Low Power Mode) is a flat fill without the glow.
struct FoldTileBackground: ViewModifier {
    let glow: Double
    let plain: Bool
    var radius: CGFloat = 18

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background {
                if plain {
                    shape.fill(.white.opacity(0.12))
                } else {
                    ZStack {
                        shape.fill(LinearGradient(colors: [.white.opacity(0.18), .white.opacity(0.04)],
                                                  startPoint: .topLeading, endPoint: .bottomTrailing))
                        shape.fill(LinearGradient(stops: [.init(color: .white.opacity(0.18 * glow), location: 0),
                                                          .init(color: .clear, location: 0.45)],
                                                  startPoint: .top, endPoint: .bottom))
                    }
                }
            }
            .overlay {
                if plain {
                    shape.strokeBorder(.white.opacity(0.14))
                } else {
                    shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.18 + 0.32 * glow), .white.opacity(0.08)],
                                                      startPoint: .top, endPoint: .bottom))
                }
            }
    }
}
