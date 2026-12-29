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
        state["hiddenItems"] = model.menu.items.filter(\.isHidden).map(\.title)
        state["openProbe"] = openProbe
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

    // MARK: the real menu, opened (e2e only)

    /// What the last `view-layout.e2e-open-probe` found.
    private(set) static var openProbe: [String: Any] = [:]
    /// The menu and the button of the probe that is under way (the timer's closure may capture neither).
    private static var probing: (menu: NSMenu, button: NSPopUpButton)?

    /// Test seam (e2e only, command `view-layout.e2e-open-probe`): the driver's `toolbarMenu` asks the menu for its lines without
    /// opening it, so what only AppKit does with an open pull-down — it hid the menu's first line, "as Icons" — needs the real thing.
    /// This presses the toolbar's real button, notes what the open menu shows (the items that are not hidden, as the accessibility tree
    /// lists them, and the menu window on screen) and closes it again, like C1's `contextmenu.popup-probe`.
    static func probeOpenMenu() {
        openProbe = [:]
        guard let controller = AppServices.shared.windows.focused, let window = controller.window,
            let item = window.toolbar?.items.first(where: { $0.itemIdentifier.rawValue == ViewLayoutMenu.itemID }),
            let model = item.viewLayoutMenu, let titleBar = window.standardWindowButton(.closeButton)?.superview
        else {
            openProbe = ["error": "no View and layout button"]
            return
        }
        func find(_ view: NSView) -> NSPopUpButton? {
            if let popUp = view as? NSPopUpButton, popUp.menu === model.menu { return popUp }
            for child in view.subviews { if let found = find(child) { return found } }
            return nil
        }
        guard let button = find(titleBar) else {
            openProbe = ["error": "no pull-down holds the menu"]
            return
        }
        let before = model.timesOpened
        probing = (model.menu, button)
        // menu tracking runs the run loop in its own mode: `.common` reaches it
        let timer = Timer(timeInterval: 0.8, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard let (menu, button) = probing else { return }
                let pid = ProcessInfo.processInfo.processIdentifier
                let menuWindow = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                    .first { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.popUpMenuWindow)) }
                openProbe = [
                    "closedByProbe": true,
                    "shown": menu.items.filter { !$0.isHidden }.map { $0.isSeparatorItem ? "-" : $0.title },
                    "hidden": menu.items.filter(\.isHidden).map(\.title),
                    "accessible": (menu.accessibilityChildren() ?? []).compactMap { $0 as? NSMenuItem }.map { $0.isSeparatorItem ? "-" : $0.title },
                    "menuWindowOnScreen": menuWindow != nil,
                    "pullsDown": button.pullsDown,
                ]
                menu.cancelTracking()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        button.performClick(nil)
        probing = nil
        timer.invalidate()
        // the menu never opened, or closed before the probe looked (another app took the screen): say so rather than nothing
        if openProbe.isEmpty { openProbe = ["closedByProbe": false] }
        openProbe["opened"] = model.timesOpened > before
    }
}
