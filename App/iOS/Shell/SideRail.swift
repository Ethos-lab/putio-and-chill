import AMDBKit
import SwiftUI

// MARK: Where the system puts bars

/// iPhone Duo (iOS 27.1+): the system lays its bars out down one side, with the status bar in a strip on that edge
/// (a leading or trailing safe-area inset). `sideRailEdge` is that edge, as the system reports it
/// (`toolbarVerticalEdge`); nil on every other device and before iOS 27.1, where the tab bar stays as it is.
private struct SideRailEdgeKey: EnvironmentKey { static let defaultValue: HorizontalEdge? = nil }

extension EnvironmentValues {
    var sideRailEdge: HorizontalEdge? {
        get { self[SideRailEdgeKey.self] }
        set { self[SideRailEdgeKey.self] = newValue }
    }
}

extension View {
    /// Sets `sideRailEdge` for this view and everything in it.
    func readsSideRailEdge() -> some View { modifier(SideRailEdgeReader()) }
}

private struct SideRailEdgeReader: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.modifier(VerticalBarEdgeReader())
        } else {
            content
        }
    }
}

@available(iOS 27.1, *)
private struct VerticalBarEdgeReader: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var edge

    func body(content: Content) -> some View {
        content.environment(\.sideRailEdge, edge)
    }
}

// MARK: The rail

/// iPhone Duo: the tab bar as a glass rail down the side the system puts its bars on, in the strip under the status
/// bar. Top to bottom: the profile, the tabs (the same ones the bottom or top bar shows at this width), the library
/// update and transfers while they run, and Settings. It sits at the bottom of the strip, like the system's own
/// vertical bars (Photos), so it never meets the time and the other status icons at the top.
struct SideRail: View {
    /// The rail's width (its buttons plus the padding around them).
    static let width: CGFloat = buttonWidth + padding * 2
    private static let buttonWidth: CGFloat = 56
    private static let padding: CGFloat = 5

    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// Browse reopens Movies or TV, whichever was used last (as on the iPhone's bar).
    @State private var lastBrowse: AppTab = .movies
    @Namespace private var selection

    var body: some View {
        VStack(spacing: 2) {
            if app.profiles.isEnabled, app.profiles.active != nil {
                ProfileButton()
                RailDivider()
            }
            tabs
            LibraryUpdatePill(vertical: true)
            TransferPill(vertical: true)
            RailDivider()
            Button { router.showSettings = true } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: Self.buttonWidth, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
        }
        .padding(.vertical, 8)
        .padding(.horizontal, Self.padding)
        .glassCapsule()
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: router.tab)
        .animation(.snappy, value: app.library.isRefreshing)
        .onChange(of: router.tab, initial: true) { _, tab in if tab == .movies || tab == .tv { lastBrowse = tab } }
    }

    /// Compact width (closed): the iPhone bar's five tabs, Movies and TV sharing Browse. Wider (open): every tab, as
    /// on the iPad's bar.
    @ViewBuilder private var tabs: some View {
        if sizeClass == .compact {
            ForEach(PhoneTabBar.Item.allCases, id: \.self) { item in
                let selected = item.contains(router.tab)
                tab(item.title, short: item == .upcoming ? "Coming" : item.title, symbol: item.symbol, selected: selected) {
                    if selected { router.popToRoot(router.tab); return }
                    router.tab = switch item {
                    case .home: .home
                    case .browse: lastBrowse
                    case .upcoming: .upcoming
                    case .search: .search
                    case .library: .library
                    }
                }
            }
        } else {
            ForEach(AppTab.allCases) { tab in
                let selected = router.tab == tab
                self.tab(tab.title, short: tab == .upcoming ? "Coming" : tab.title, symbol: tab.symbol, selected: selected) {
                    if selected { router.popToRoot(tab) } else { router.tab = tab }
                }
            }
        }
    }

    private func tab(_ title: String, short: String, symbol: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).frame(height: 22)
                Text(short).font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(selected ? .white : .white.opacity(0.62))
            .frame(width: Self.buttonWidth, height: 52)
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(0.16))
                        .matchedGeometryEffect(id: "selection", in: selection)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct RailDivider: View {
    var body: some View {
        Rectangle().fill(.white.opacity(0.14)).frame(width: 30, height: 1).padding(.vertical, 4)
            .accessibilityHidden(true)
    }
}
