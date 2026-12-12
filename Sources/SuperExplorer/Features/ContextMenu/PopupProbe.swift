import AppKit

/// Test seam (e2e only, command `contextmenu.popup-probe`): an e2e app never shows the right-click menu (a popup is modal and would
/// block the driver), so what only the SYSTEM does with it — the Services it appends for the selected files, which item images it
/// draws, the calls it makes to `validRequestor` while it is up — is invisible to the other tests. This shows the real menu for the
/// active pane's selection for a moment, notes what it holds while it is open, and closes it again (`features.contextmenu.popupProbe`).
///
/// With `SE_POPUP_CAPTURE=<file.png>` it also takes a picture of the open menu (`screencapture -l` of the menu's own window — only
/// this app's windows, never the screen); `SE_POPUP_SUBMENU=<title>` shows that submenu (Open With) as the menu, since nothing can
/// hover it open. What AppKit appends (the Services) is in the picture, not in `NSMenu.items`.
enum PopupProbe {
    private(set) static var result: [String: Any] = [:]
    private static var open: NSMenu?

    static func run(_ ctx: CommandContext) {
        result = [:]
        guard let window = ctx.window.window, var menu = ContextMenuBuilder.build(for: ctx) else {
            result = ["error": "no menu"]
            return
        }
        if let title = ProcessInfo.processInfo.environment["SE_POPUP_SUBMENU"], let submenu = menu.items.first(where: { $0.title == title })?.submenu {
            menu = submenu
        }
        let point = NSPoint(x: window.frame.width / 2, y: window.frame.height / 2)
        guard let view = (window.firstResponder as? NSView) ?? window.contentView,
            let event = NSEvent.mouseEvent(
                with: .rightMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
        else {
            result = ["error": "no view"]
            return
        }
        // menu tracking runs the run loop in its own mode: `.common` reaches it
        let timer = Timer(timeInterval: 1.0, repeats: false) { _ in
            MainActor.assumeIsolated {
                guard let menu = open else { return }
                var found: [String: Any] = ["outline": ContextMenuBuilder.outline(menu), "closedByProbe": true]
                let pid = ProcessInfo.processInfo.processIdentifier
                let menuWindow = (CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? [])
                    .first { ($0[kCGWindowOwnerPID as String] as? Int32) == pid && ($0[kCGWindowLayer as String] as? Int) == Int(CGWindowLevelForKey(.popUpMenuWindow)) }
                found["menuWindowOnScreen"] = menuWindow != nil
                if let path = ProcessInfo.processInfo.environment["SE_POPUP_CAPTURE"], let number = menuWindow?[kCGWindowNumber as String] as? Int {
                    // with a deadline (`WindowCapture`): a capture that hangs is ended and reported, the menu still closes
                    switch WindowCapture.run(windowNumber: number, to: path) {
                    case .success: found["captured"] = true
                    case .failure(let failure):
                        found["captured"] = false
                        found["captureFailure"] = failure.description
                    }
                }
                result = found
                menu.cancelTracking()
            }
        }
        open = menu
        RunLoop.main.add(timer, forMode: .common)
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        open = nil
        timer.invalidate()
        // closed before the probe looked (another app took the screen): say so rather than nothing
        if result.isEmpty { result = ["outline": ContextMenuBuilder.outline(menu), "closedByProbe": false] }
    }
}
