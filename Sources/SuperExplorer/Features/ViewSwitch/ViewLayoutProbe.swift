import AppKit
import SuperExplorerCore

/// `features.view-layout` in the test driver's `state` (X25): what the focused window's View and layout button shows and holds.
@MainActor
enum ViewLayoutProbe {
    static func snapshot() -> [String: Any] {
        var state: [String: Any] = ["migration": ToolbarMigration.lastRun]
        guard let controller = AppServices.shared.windows.focused, let toolbar = controller.window?.toolbar else { return state }
        state["toolbarItems"] = toolbar.items.map(\.itemIdentifier.rawValue)
        guard let item = toolbar.items.first(where: { $0.itemIdentifier.rawValue == ViewLayoutMenu.itemID }) as? NSMenuToolbarItem,
            let model = item.viewLayoutMenu
        else { return state }
        let lines = model.lines()
        state["present"] = true
        state["symbol"] = model.symbol
        state["label"] = item.label
        state["paletteLabel"] = item.paletteLabel
        state["toolTip"] = item.toolTip ?? ""
        state["accessibilityLabel"] = item.image?.accessibilityDescription ?? ""
        state["showsIndicator"] = item.showsIndicator
        state["enabled"] = item.isEnabled
        state["hasAction"] = item.action != nil
        state["timesOpened"] = model.timesOpened
        var titles: [String] = []
        var checkedViews: [String] = []
        var checkedLayouts: [String] = []
        for line in lines {
            if line.startsBlock { titles.append("-") }
            titles.append(line.title)
            guard line.checked else { continue }
            if line.commandID.hasPrefix("split.") { checkedLayouts.append(line.title) } else { checkedViews.append(line.title) }
        }
        state["menuTitles"] = titles
        state["checkedViews"] = checkedViews
        state["checkedLayouts"] = checkedLayouts
        state["lines"] = lines.map { line -> [String: Any] in
            ["title": line.title, "symbol": line.symbol, "command": line.commandID, "checked": line.checked, "enabled": line.enabled]
        }
        return state
    }
}
