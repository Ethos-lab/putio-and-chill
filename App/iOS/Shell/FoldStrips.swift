import SwiftUI

/// Where an iPhone Duo's fold crosses the screen, from the system's division regions (iOS 27.1). A division region is
/// the fold's strip with its margins, not the halves either side: on the open iPhone Duo held wide (951×669) it's
/// (455.5, 0, 40×669), 20 pt either side of the crease at 475.5; held upright it runs across, 455.5 from the top;
/// closed there is none. Lying flat it's inactive (the default query returns nothing), so inactive ones count too: the
/// crease is still there to read across. Everywhere without a fold (iPhone, iPad, Mac, before iOS 27.1) both are nil.
struct FoldStrips: Equatable {
    /// The first strip running top to bottom (the open screen held wide), in the measuring view's space.
    var upright: CGRect?
    /// The first strip running across (the open screen held upright), in the measuring view's space.
    var level: CGRect?

    /// The strips in `proxy`'s space: the system reports them in its local space (a view 84 pt in from the leading
    /// edge and 50 down, as with the rail's strip on the leading side, reads the wide fold at (371.5, -50, 40×669)).
    /// `fillsScreen`: the proxy's view covers the whole screen (it ignores the safe area), so the screen is its own frame.
    static func measure(_ proxy: GeometryProxy, fillsScreen: Bool = false) -> FoldStrips {
        var folds: [CGRect] = []
        if #available(iOS 27.1, *) {
            folds = proxy.reservedRegions(kind: .division, options: .includeInactive).map(\.frame)
        }
        return resolve(folds: folds, size: proxy.size, safe: fillsScreen ? EdgeInsets() : proxy.safeAreaInsets)
    }

    /// The screen in the space of a view `size` big, `safe` in from the screen's edges.
    static func screen(size: CGSize, safe: EdgeInsets) -> CGRect {
        CGRect(x: -safe.leading, y: -safe.top, width: size.width + safe.leading + safe.trailing,
               height: size.height + safe.top + safe.bottom)
    }

    /// The strips among these division frames that cross the screen as it is now: mid-fold the system briefly reports
    /// the inner screen's strip (669 wide) on the closed one (466 wide).
    static func resolve(folds: [CGRect], size: CGSize, safe: EdgeInsets) -> FoldStrips {
        let screen = screen(size: size, safe: safe)
        let current = folds.filter { screen.insetBy(dx: -1, dy: -1).contains($0) }
        return FoldStrips(
            upright: current.filter { $0.height > $0.width && $0.minX > screen.minX }.min { $0.minX < $1.minX },
            level: current.filter { $0.width > $0.height && $0.minY > screen.minY }.min { $0.minY < $1.minY })
    }
}

/// iPhone Duo: the status bar's column, down the side the system puts its bars on, and the side rail and the player's
/// side column that sit in it. The column is the screen's top corner on that side, as `containerCornerInsets` (iOS 26+)
/// reports it: 84 pt wide, down to 124 pt open and 174 pt closed (also where `UIView.LayoutRegion.bar(onEdge:)` puts a
/// system bar on that edge). Only measured with a side rail or a hinge; nothing else reads it.
struct StatusColumn: Equatable {
    /// The side rail's and the player's side column's width (their buttons plus padding).
    static let railWidth: CGFloat = 66
    /// The room either wants at the screen's edge: itself, 4 pt either side.
    static let railSpace: CGFloat = railWidth + 8
    /// Where the column ends, from the top of the screen, when the system doesn't say (before iOS 26, or before the
    /// first measurement): below the status bar's time and icons, which end at about 98 pt open and 157 pt closed.
    static let fallbackBottom: CGFloat = 164

    /// The screen's corners as the measuring view sees them.
    var topLeading = CGSize.zero
    var topTrailing = CGSize.zero
    var bottomLeading = CGSize.zero
    var bottomTrailing = CGSize.zero

    /// `proxy`: a view that ignores the safe area (MainView's reader behind the tabs, the player).
    static func measure(_ proxy: GeometryProxy) -> StatusColumn {
        guard #available(iOS 26.0, *) else { return StatusColumn() }
        let corners = proxy.containerCornerInsets
        return StatusColumn(topLeading: corners.topLeading, topTrailing: corners.topTrailing,
                            bottomLeading: corners.bottomLeading, bottomTrailing: corners.bottomTrailing)
    }

    /// Where the column ends on that side, from the top of the screen.
    func bottom(_ edge: HorizontalEdge) -> CGFloat {
        let height = top(edge).height
        return height > 0 ? height : Self.fallbackBottom
    }

    /// How wide the rail's or side column's space is at the screen's edge: the status bar's strip (`strip`, the safe
    /// area's inset on that side; the player's own safe area leaves it out) or the column, whichever is wider, and at
    /// least `railSpace`.
    func space(_ edge: HorizontalEdge, strip: CGFloat) -> CGFloat {
        max(strip, top(edge).width, Self.railSpace)
    }

    /// How far each top corner reaches past the screen's plain rounded corner below it: on iPhone Duo with no side
    /// layout (the player), the status bar's corner over the picture (held upright: top right). Nil when neither does.
    var topOverhang: (leading: CGFloat, trailing: CGFloat)? {
        let leading = max(0, topLeading.width - bottomLeading.width)
        let trailing = max(0, topTrailing.width - bottomTrailing.width)
        return leading > 0 || trailing > 0 ? (leading, trailing) : nil
    }

    /// The side insets words and rows stay inside while artwork runs under them: the safe area's (`safe`) with a side
    /// rail (the status bar's strip down one side), none without (every other device).
    static func sides(_ safe: EdgeInsets, railEdge: HorizontalEdge?) -> EdgeInsets {
        railEdge == nil ? EdgeInsets() : EdgeInsets(top: 0, leading: safe.leading, bottom: 0, trailing: safe.trailing)
    }

    private func top(_ edge: HorizontalEdge) -> CGSize { edge == .leading ? topLeading : topTrailing }
}
