import UIKit

/// One of the TV player's menus (Subtitles, Sleep Timer…) or a plain button (Show Details), described once and shown
/// by either player: Apple's (as transport bar menu items) or the built-in one (in its own swipe-down panel).
struct TVMenu: Identifiable {
    let title: String
    let symbol: String
    var items: [TVMenuItem] = []
    /// A button rather than a menu.
    var action: (() -> Void)?
    var id: String { title }

    /// The items with ids that stay the same each time the menu is rebuilt (a header or row is known by its title
    /// unless it brings its own id), made unique where two share one (audio tracks with the same name). New ids on
    /// every rebuild made the panel replace all its rows, so focus jumped while scrolling.
    var rows: [TVMenuItem] {
        var seen: [String: Int] = [:]
        return items.map { item in
            var item = item
            if item.id.isEmpty { item.id = (item.action == nil ? "header:" : "row:") + item.title }
            let count = seen[item.id, default: 0]
            seen[item.id] = count + 1
            if count > 0 { item.id += "#\(count)" }
            return item
        }
    }

    @MainActor var uiElement: UIMenuElement {
        if let action {
            let run = MainThreadAction(action)
            return UIAction(title: title, image: UIImage(systemName: symbol)) { _ in run() }
        }
        return UIMenu(title: title, image: UIImage(systemName: symbol), children: items.map(\.uiAction))
    }
}

/// A row in a menu: a choice (with a checkmark when on), or a gray label when it has no action.
struct TVMenuItem: Identifiable {
    let title: String
    /// A second, smaller line (a subtitle's source: "put.io", "In the File").
    var subtitle: String?
    var symbol: String?
    var isOn = false
    var action: (() -> Void)?
    /// Empty: `TVMenu.rows` gives it one from the title.
    var id: String = ""

    static func header(_ title: String) -> TVMenuItem { TVMenuItem(title: title) }

    @MainActor var uiAction: UIAction {
        guard let action else { return UIAction(title: title, attributes: .disabled) { _ in } }
        let run = MainThreadAction(action)
        return UIAction(title: title, subtitle: subtitle, image: symbol.flatMap { UIImage(systemName: $0) },
                        state: isOn ? .on : .off) { _ in run() }
    }
}

/// Carries a menu action into UIAction's handler, which UIKit always calls on the main thread.
struct MainThreadAction: @unchecked Sendable {
    private let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    func callAsFunction() { MainActor.assumeIsolated { action() } }
}
