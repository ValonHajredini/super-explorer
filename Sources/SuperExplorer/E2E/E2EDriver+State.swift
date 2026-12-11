import AppKit
import SuperExplorerCore

extension E2EDriver {
    /// `state`: windows → tabs → panes plus each feature's `testState`.
    func stateJSON() -> [String: Any] {
        let services = AppServices.shared
        let controllers = services.windows.controllers
        let focused = services.windows.focused
        let windows: [[String: Any]] = controllers.enumerated().map { index, c in
            let model = c.context.model
            let state = model.state
            let frame = c.window?.frame ?? .zero
            return [
                "index": index,
                "id": c.window?.windowNumber ?? 0,
                "title": c.window?.title ?? "",
                "isFocused": c === focused,
                "frame": ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height],
                "appearance": c.window?.effectiveAppearance.name.rawValue ?? "",
                "toolbar": Self.toolbarJSON(c.window?.toolbar),
                "sidebarCollapsed": (c.window?.contentViewController as? MainSplitViewController)?.isSidebarCollapsed ?? false,
                "isRestorable": c.window?.isRestorable ?? false,
                "tabbingMode": c.window?.tabbingMode.rawValue ?? -1,
                "tabbingIdentifier": c.window?.tabbingIdentifier ?? "",
                "frameAutosaveName": c.window?.frameAutosaveName ?? "",
                "toolbarCustomizable": c.window?.toolbar?.allowsUserCustomization ?? false,
                "activeTab": state.activeTabID.raw,
                "tabs": state.tabs.map { tab -> [String: Any] in
                    [
                        "id": tab.id.raw,
                        "active": tab.id == state.activeTabID,
                        "layout": tab.layout.rawValue,
                        "panes": tab.panes.map { pane -> [String: Any] in
                            let entries = model.paneEntries(pane.id)
                            return [
                                "id": pane.id.raw,
                                "active": pane.id == tab.activePaneID,
                                "path": pane.path.path,
                                "viewMode": pane.viewMode,
                                "selection": pane.selection.map(\.path),
                                "visibleNames": entries.entries.map(\.name),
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
            "focusedWindow": focused.flatMap { controllers.firstIndex(of: $0) } as Any? ?? NSNull(),
            "windows": windows,
            "features": features,
            "app": [
                "e2e": env.isE2E,
                "pid": ProcessInfo.processInfo.processIdentifier,
                "appearance": env.appearance?.rawValue ?? "system",
                "home": env.home.path,
                "startPath": env.startPath.path,
                "userData": env.userData.path,
                "opened": services.opener.recorded,
                "watchedFolders": services.directories.watchedFolderCount,
                "cachedListings": services.directories.cachedListingCount,
                "featureClasses": FeatureLoader.discover().map { NSStringFromClass($0) },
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
