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
/// built-in player's software path), a copy of the picture's view five times a second.
struct VideoReflection: UIViewRepresentable {
    let player: AVPlayer?
    /// The picture's view, copied when there's no AVPlayer.
    let source: UIView
    /// Where the picture sits in `source` (all of it, now that the picture's view is fitted to the picture).
    let crop: CGRect
    let fill: Bool

    func makeUIView(context: Context) -> ReflectionSurface { ReflectionSurface() }

    func updateUIView(_ view: ReflectionSurface, context: Context) {
        view.show(player: player, source: source, crop: crop, fill: fill)
    }

    static func dismantleUIView(_ view: ReflectionSurface, coordinator: ()) { view.stop() }
}

final class ReflectionSurface: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    private var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    private weak var source: UIView?
    private var crop: CGRect = .zero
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

    func show(player: AVPlayer?, source: UIView, crop: CGRect, fill: Bool) {
        let gravity: AVLayerVideoGravity = fill ? .resizeAspectFill : .resizeAspect
        if playerLayer.videoGravity != gravity { playerLayer.videoGravity = gravity }
        if let player {
            stopCopying()
            if playerLayer.player !== player { playerLayer.player = player }
        } else {
            playerLayer.player = nil
            self.source = source
            self.crop = crop
            startCopying()
        }
    }

    func stop() {
        stopCopying()
        playerLayer.player = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { stopCopying() } else if playerLayer.player == nil, source != nil { startCopying() }
    }

    private func startCopying() {
        guard timer == nil, window != nil else { return }
        copyPicture()
        timer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.copyPicture() }
        }
    }

    private func stopCopying() {
        timer?.invalidate()
        timer = nil
        copy?.removeFromSuperview()
        copy = nil
    }

    private func copyPicture() {
        guard window != nil, let source, let snapshot = source.snapshotView(afterScreenUpdates: false) else { return }
        snapshot.frame = CGRect(x: -crop.minX, y: -crop.minY, width: source.bounds.width, height: source.bounds.height)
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
