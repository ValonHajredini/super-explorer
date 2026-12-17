import AppKit
import SuperExplorerCore

extension E2EDriver {
    /// `state`: windows → tabs → panes plus each feature's `testState`.
    ///
    /// A **window** here is what the user sees as one: a native tab group (`NSWindowTabGroup`; a window with no other tab is a
    /// group of one). Its **tabs** are the window controllers in tab-bar order — each with its own model, so each lists its
    /// own panes — and `active` marks the tab that shows. Everything the pre-tab shape had (`windows[i].tabs[0].panes`,
    /// `AppState.pane`) still means the same for a window with one tab.
    ///
    /// `light`: leave out the names of every pane (`visibleNames`) and a selection of more than 50 paths, and say how many there are
    /// (`visibleCount`, `selectionCount`) — a 100,000-file folder makes those two lists megabytes a poll.
    func stateJSON(light: Bool = false) -> [String: Any] {
        let services = AppServices.shared
        let registry = services.windows
        let groups = registry.tabGroups
        let focused = registry.focused
        let screens = NSScreen.screens.map(\.visibleFrame)
        let windows: [[String: Any]] = groups.enumerated().map { index, group in
            let selected = group.first { registry.selectedTab(of: $0) === $0 } ?? group[0]
            let window = selected.window
            let frame = window?.frame ?? .zero
            return [
                "index": index,
                "id": window?.windowNumber ?? 0,
                "title": window?.title ?? "",
                "isFocused": group.contains { $0 === focused },
                "frame": ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height],
                "isFullScreen": window?.styleMask.contains(.fullScreen) ?? false,
                "fullScreenTransition": group.contains { $0.isChangingFullScreen },
                "onScreen": screens.contains { $0.intersects(frame) },
                "tabBarVisible": selected.tabStrip.map { !$0.isHiddenOrHasHiddenAncestor && $0.window != nil } ?? false,
                "systemTabBarVisible": group.contains { ($0.window as? BrowserWindow)?.showsSystemTabBar ?? false },
                "appearance": window?.effectiveAppearance.name.rawValue ?? "",
                "toolbar": Self.toolbarJSON(window?.toolbar),
                "sidebarCollapsed": (window?.contentViewController as? MainSplitViewController)?.isSidebarCollapsed ?? false,
                // AppKit's own window restoration is off for every window: the session file is the only thing that brings them back
                "isRestorable": group.contains { $0.window?.isRestorable ?? false },
                "tabbingMode": window?.tabbingMode.rawValue ?? -1,
                "tabbingIdentifier": window?.tabbingIdentifier ?? "",
                "frameAutosaveName": window?.frameAutosaveName ?? "",
                "toolbarCustomizable": window?.toolbar?.allowsUserCustomization ?? false,
                "activeTab": selected.context.model.state.activeTabID.raw,
                "tabs": group.enumerated().map { tabIndex, controller -> [String: Any] in
                    let model = controller.context.model
                    let tab = model.state.activeTab
                    return [
                        "id": tab.id.raw,
                        "index": tabIndex,
                        "active": controller === selected,
                        "title": controller.window?.title ?? "",
                        "windowNumber": controller.window?.windowNumber ?? 0,
                        "layout": tab.layout.rawValue,
                        "setupID": tab.setupID as Any? ?? NSNull(),
                        "panes": tab.panes.map { pane -> [String: Any] in
                            let entries = model.paneEntries(pane.id)
                            return [
                                "id": pane.id.raw,
                                "active": pane.id == tab.activePaneID,
                                "path": pane.path.path,
                                "viewMode": pane.viewMode,
                                "selection": (light && pane.selection.count > 50) ? [] : pane.selection.map(\.path),
                                "selectionCount": pane.selection.count,
                                "anchor": pane.anchor?.path as Any? ?? NSNull(),
                                "visibleNames": light ? [] : entries.entries.map(\.name),
                                "visibleCount": entries.entries.count,
                                "showHidden": pane.showHidden,
                                "sort": ["key": pane.sort.key.rawValue, "ascending": pane.sort.ascending],
                                "canGoBack": pane.canGoBack,
                                "canGoForward": pane.canGoForward,
                                "canGoUp": pane.canGoUp,
                                "history": pane.history.map(\.path),
                                "historyIndex": pane.historyIndex,
                                "loadState": describe(entries.loadState),
                            ]
                        },
                    ]
                },
            ]
        }

        var features: [String: Any] = [:]
        for contribution in services.registry.testState.items { features[contribution.id] = contribution.provide() }

        let env = services.environment
        return [
            "focusedWindow": groups.firstIndex { group in group.contains { $0 === focused } } as Any? ?? NSNull(),
            "windows": windows,
            "features": features,
            "app": [
                "e2e": env.isE2E,
                "pid": ProcessInfo.processInfo.processIdentifier,
                "appearance": env.appearance?.rawValue ?? "system",
                "home": env.home.path,
                "startPath": env.startPath.path,
                "userData": env.userData.path,
                "screens": screens.map { ["x": $0.minX, "y": $0.minY, "width": $0.width, "height": $0.height] },
                "tabCount": registry.controllers.count,
                "opened": services.opener.recorded,
                "watchedFolders": services.directories.watchedFolderCount,
                "cachedListings": services.directories.cachedListingCount,
                "featureClasses": FeatureLoader.loadedFeatureNames,
                "commands": services.registry.commands.items.map(\.id),
                "trace": E2ETrace.lines,
                // windows that are not browser windows (Settings…), by title
                "otherWindows": NSApp.windows.filter { $0.isVisible && !($0.windowController is BrowserWindowController) && $0.title != "" }.map(\.title),
                "mainMenu": Self.menuOutline(NSApp.mainMenu),
                "windowsMenuIsSystemOne": NSApp.windowsMenu != nil,
                "helpMenuIsSystemOne": NSApp.helpMenu != nil,
                "servicesMenuIsSet": NSApp.servicesMenu != nil,
            ] as [String: Any],
        ]
    }

    /// The menu bar as `[{title, items: [{title, key, separator}]}]`; `key` spells the shortcut like the driver does ("cmd+shift+h").
    static func menuOutline(_ menu: NSMenu?) -> [[String: Any]] {
        func chord(_ item: NSMenuItem) -> String {
            guard !item.keyEquivalent.isEmpty else { return "" }
            var parts: [String] = []
            let m = item.keyEquivalentModifierMask
            if m.contains(.control) { parts.append("ctrl") }
            if m.contains(.option) { parts.append("opt") }
            if m.contains(.shift) { parts.append("shift") }
            if m.contains(.command) { parts.append("cmd") }
            let names = ["\r": "return", "\u{F700}": "up", "\u{F701}": "down", "\u{F702}": "left", "\u{F703}": "right", "\u{8}": "delete", "\u{1B}": "escape", "\t": "tab", " ": "space"]
            parts.append(names[item.keyEquivalent] ?? item.keyEquivalent)
            return parts.joined(separator: "+")
        }
        return (menu?.items ?? []).map { top in
            [
                "title": top.submenu?.title ?? top.title,
                "items": (top.submenu?.items ?? []).filter { !$0.isHidden && !$0.isAlternate }.map { ["title": $0.title, "key": chord($0), "separator": $0.isSeparatorItem] as [String: Any] },
            ]
        }
    }

    /// The toolbar's items (group sub-items flattened) with what the toolbar itself says about them.
    static func toolbarJSON(_ toolbar: NSToolbar?) -> [[String: Any]] {
        var out: [[String: Any]] = []
        func visit(_ item: NSToolbarItem, group: String?) {
            if let g = item as? NSToolbarItemGroup {
                out.append(["id": g.itemIdentifier.rawValue, "label": g.label, "enabled": g.isEnabled, "selectedIndex": g.selectedIndex])
                for sub in g.subitems { visit(sub, group: g.itemIdentifier.rawValue) }
                return
            }
            var entry: [String: Any] = ["id": item.itemIdentifier.rawValue, "label": item.label, "enabled": item.isEnabled]
            if let group { entry["group"] = group }
            out.append(entry)
        }
        for item in toolbar?.items ?? [] { visit(item, group: nil) }
        return out
    }

    private func describe(_ state: PaneEntries.LoadState) -> String {
        switch state {
        case .loading: return "loading"
        case .loaded: return "loaded"
        case .failed(let message, _): return "failed: \(message)"
        }
    }

    /// `tokens`: every colour token resolved under the window's appearance, next to its light and dark value.
    func tokens(_ p: [String: Any]) throws -> Any {
        let window = try window(p)
        var result: [String: Any] = [:]
        window.effectiveAppearance.performAsCurrentDrawingAppearance {
            for token in Token.allCases {
                let values = token.values
                let current = token.nsColor.usingColorSpace(.sRGB) ?? token.nsColor
                result[token.rawValue] = [
                    "light": Self.hex(values.light), "dark": Self.hex(values.dark),
                    "current": Self.hex(RGBA(hexFrom(current), alpha: Double(current.alphaComponent))),
                ]
            }
        }
        return ["appearance": window.effectiveAppearance.name.rawValue, "tokens": result]
    }

    private func hexFrom(_ c: NSColor) -> UInt32 {
        func byte(_ v: CGFloat) -> UInt32 { UInt32((max(0, min(1, v)) * 255).rounded()) }
        return byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent)
    }

    static func hex(_ c: RGBA) -> String {
        let base = String(format: "#%06X", c.hex)
        return c.alpha < 0.999 ? base + String(format: "@%.2f", c.alpha) : base
    }
}
