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
/// vertical bars (Photos), and never grows past the height it's given (MainView keeps the status bar out of it): when
/// everything doesn't fit, the tabs get shorter, then lose their labels, then the two status pills share one slot,
/// then the tabs scroll.
struct SideRail: View {
    /// The rail's width (its buttons plus the padding around them).
    static let width: CGFloat = buttonWidth + padding * 2
    /// How far from the top of the strip the rail may reach when the system doesn't say (MainView reads it from the
    /// container's corner insets, iOS 26+: 124 pt open, 174 pt closed on iPhone Duo): below the status bar's time and
    /// icons, which end at about 98 pt open and 157 pt closed.
    static let statusBarClearance: CGFloat = 164
    private static let buttonWidth: CGFloat = 56
    private static let padding: CGFloat = 5

    @Environment(AppModel.self) private var app
    @Environment(Router.self) private var router
    @Environment(\.horizontalSizeClass) private var sizeClass
    /// Browse reopens Movies or TV, whichever was used last (as on the iPhone's bar).
    @State private var lastBrowse: AppTab = .movies

    var body: some View {
        ViewThatFits(in: .vertical) {
            column(labels: true, onePill: false)
            column(labels: true, onePill: false, compact: true)
            column(labels: false, onePill: false)
            column(labels: false, onePill: true)
            column(labels: false, onePill: true, scrolls: true)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, Self.padding)
        .glassCapsule()
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
        .animation(.snappy, value: router.tab)
        .animation(.snappy, value: app.library.isRefreshing)
        .onChange(of: router.tab, initial: true) { _, tab in if tab == .movies || tab == .tv { lastBrowse = tab } }
    }

    /// `compact`: labelled tabs 46 pt tall with nothing between the buttons.
    private func column(labels: Bool, onePill: Bool, compact: Bool = false, scrolls: Bool = false) -> some View {
        VStack(spacing: compact ? 0 : 2) {
            if app.profiles.isEnabled, app.profiles.active != nil {
                ProfileButton()
                RailDivider()
            }
            if scrolls {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(spacing: 2) { tabs(labels: labels, compact: compact) }
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                tabs(labels: labels, compact: compact)
            }
            if onePill, hasTransfers {
                // One slot: the transfers (the library update shows again once they're done).
                TransferPill(vertical: true)
            } else {
                LibraryUpdatePill(vertical: true)
                TransferPill(vertical: true)
            }
            RailDivider()
            Button { router.showSettings = true } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: Self.buttonWidth, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Settings")
            .accessibilityShowsLargeContentViewer()
        }
    }

    private var hasTransfers: Bool { app.transfers.tracked.contains { !$0.notified } }

    /// Compact width (closed): the iPhone bar's five tabs, Movies and TV sharing Browse. Wider (open): every tab, as
    /// on the iPad's bar.
    @ViewBuilder private func tabs(labels: Bool, compact: Bool) -> some View {
        if sizeClass == .compact {
            ForEach(PhoneTabBar.Item.allCases, id: \.self) { item in
                let selected = item.contains(router.tab)
                tab(item.title, short: item == .upcoming ? "Coming" : item.title, symbol: item.symbol, labels: labels,
                    compact: compact, selected: selected) {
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
                self.tab(tab.title, short: tab == .upcoming ? "Coming" : tab.title, symbol: tab.symbol, labels: labels,
                         compact: compact, selected: selected) {
                    if selected { router.popToRoot(tab) } else { router.tab = tab }
                }
            }
        }
    }

    private func tab(_ title: String, short: String, symbol: String, labels: Bool, compact: Bool, selected: Bool,
                     action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: compact ? 0 : 3) {
                Image(systemName: symbol).font(.system(size: 18, weight: .semibold)).frame(height: 22)
                if labels {
                    Text(short).font(.system(size: 10, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                }
            }
            .foregroundStyle(selected ? .white : .white.opacity(0.62))
            .frame(width: Self.buttonWidth, height: labels ? (compact ? 46 : 52) : 44)
            .background {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.white.opacity(selected ? 0.16 : 0))
            }
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        // The labels don't grow with the text size (the rail has a fixed width): hold to see them large.
        .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
    }
}

private struct RailDivider: View {
    var body: some View {
        Rectangle().fill(.white.opacity(0.14)).frame(width: 30, height: 1).padding(.vertical, 4)
            .accessibilityHidden(true)
    }
}
