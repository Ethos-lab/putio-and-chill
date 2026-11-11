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

    /// The strips in `proxy`'s space (its local space, as the system reports them). `fillsScreen`: the proxy's view
    /// covers the whole screen (it ignores the safe area), so the screen is its own frame.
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
