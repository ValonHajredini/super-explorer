import AppKit
import QuickLookUI
import SuperExplorerCore

/// Quick Look (Q1): Space, ⌘Y or File ▸ Quick Look “name” opens **the system's** Quick Look panel for the selection — the same
/// panel Finder uses, with its zoom-from-icon animation, full screen, share and open buttons, and the next / previous arrows when
/// several items are selected. There is no viewer of our own: the previews are whatever Quick Look can render on this Mac.
///
/// - `quicklook.toggle` — File ▸ Quick Look “name” / Close Quick Look “name” (⌘Y; the title follows the selection). The
///   preview pane's "Open Full Size" button runs this command, so the two never differ. Opens the panel for the active pane's
///   selection, or closes it when it is open; **nothing selected = the folder the pane shows**, as in Finder.
/// - `quicklook.space` — Space, the key only (no menu line, as in Finder): the same toggle, but it takes the key only while the
///   keyboard is in the file pane and never while a text field (rename, path bar, search) is being edited — nor while the view
///   is in the middle of a type-to-select ("my f…": the space belongs to the name being typed; `QuickLookTypeSelect`).
/// - `quicklook.escape` — Esc closes the panel while the browser window has the keyboard (after a click on another file the
///   panel is no longer the key window, so its own Esc would not get the key).
/// - The panel's control (`acceptsPreviewPanelControl`…) sits on the window controller (`BrowserWindowController+QuickLook`),
///   the data source and delegate in `QuickLookCoordinator`, the zoom animation's seam in `QuickLookSource`.
final class QuickLookFeature: Feature {
    override class func register(in app: AppRegistry) {
        let hasSelection: @MainActor (CommandContext) -> Bool = { !$0.selection.isEmpty }

        app.commands.add(
            Command(
                id: "quicklook.toggle", order: 40, title: String(localized: "Quick Look"), keys: KeyChord("cmd+y"),
                menu: .file(20, order: 50), symbol: "eye",
                menuTitle: { QuickLookRules.menuTitle(names: QuickLookCoordinator.names(in: $0), isOpen: QuickLookCoordinator.isOpen) },
                run: { QuickLookCoordinator.toggle(in: $0) }))

        app.commands.add(
            Command(
                id: "quicklook.space", order: 41, title: String(localized: "Quick Look"), keys: KeyChord("space"),
                when: { !$0.isEditingText && $0.keyboardIsInPane && !QuickLookTypeSelect.viewDecidesSpace(in: $0.window.window) },
                run: { QuickLookCoordinator.toggle(in: $0) }))

        // Esc with the panel open and the keyboard in the browser window (the panel's own Esc only works while it is the key window)
        app.commands.add(
            Command(
                id: "quicklook.escape", order: 42, title: String(localized: "Close Quick Look"), keys: KeyChord("escape"),
                when: { QuickLookCoordinator.isOpen && !$0.isEditingText && $0.keyboardIsInPane },
                run: { QuickLookCoordinator.toggle(in: $0) }))

        // right-click: Finder's second block is Get Info · Rename · Compress · Duplicate · Make Alias · Quick Look “name” — the `file`
        // group (20), whose items are numbered 1…6 in that order: Quick Look is the 6th, the block's last line
        app.contextMenuItems.add(
            ContextMenuContribution(
                id: "quicklook.ctx", order: 6, group: 20,
                title: { QuickLookRules.menuTitle(names: $0.selection.map(\.name), isOpen: false) },
                when: hasSelection, run: { QuickLookCoordinator.toggle(in: $0) }))

        if AppServices.shared.environment.isE2E { registerTestSeams(in: app) }

        app.testState.add(
            TestStateContribution(id: "quicklook") {
                guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared() else {
                    return [
                        "visible": false, "items": [String](), "index": NSNull(), "current": NSNull(), "controlled": false,
                        "chainFindsController": chainFindsController(),
                    ] as [String: Any]
                }
                let coordinator = QuickLookCoordinator.shared
                let current = panel.currentPreviewItem?.previewItemURL
                var state: [String: Any] = [
                    "visible": panel.isVisible,
                    "items": coordinator.items.map(\.path),
                    "index": panel.currentPreviewItemIndex == NSNotFound ? NSNull() : panel.currentPreviewItemIndex as Any,
                    "current": current?.path as Any? ?? NSNull(),
                    // the panel is controlled by a browser window (found through the responder chain, or taken by hand)
                    "controlled": panel.currentController is BrowserWindowController,
                    "dataSourceIsOurs": panel.dataSource === coordinator,
                    // the window whose pane the panel shows (index in `windows`), and how often a changed file was drawn again
                    "window": coordinator.controller.flatMap { c in AppServices.shared.windows.tabGroups.firstIndex { $0.contains { $0 === c } } } as Any? ?? NSNull(),
                    "refreshes": coordinator.refreshes,
                    "fullScreen": panel.isInFullScreenMode,
                    "chainFindsController": chainFindsController(),
                    "windowNumber": panel.windowNumber,
                    "frame": ["x": panel.frame.minX, "y": panel.frame.minY, "width": panel.frame.width, "height": panel.frame.height],
                ]
                if let current {
                    // where the zoom animation starts for the item on show: the icon's frame in WINDOW coordinates (origin top-left, y
                    // down — the same as the driver's `elements`), so a test can compare it with the row's frame
                    let frame = coordinator.sourceFrame(for: current)
                    if let window = coordinator.controller?.window, frame != .zero {
                        state["source"] = [
                            "x": frame.minX - window.frame.minX, "y": window.frame.maxY - frame.maxY, "width": frame.width, "height": frame.height,
                        ]
                    } else {
                        state["source"] = NSNull()
                    }
                }
                return state
            })
    }

    /// What the panel does to find its controller, done by hand: walk the responder chain from the focused window's first
    /// responder and take the first object that accepts the panel. True when that object is the window's own controller — the
    /// half of the real (key-window) path that is ours; an e2e app has no key window, so the panel itself never walks it there.
    private static func chainFindsController() -> Bool {
        guard let controller = AppServices.shared.windows.focused, let window = controller.window else { return false }
        var responder: NSResponder? = window.firstResponder ?? window
        while let current = responder {
            // an informal protocol: declared on NSObject, implemented only by who wants the panel — ask first, as the panel does
            if current.responds(to: #selector(NSObject.acceptsPreviewPanelControl(_:))), current.acceptsPreviewPanelControl(nil) {
                return current === controller
            }
            responder = current.nextResponder
        }
        return false
    }

    /// Test seams (only under `SE_E2E=1`). The driver's keys go to the browser window, but the panel is a window of the system's
    /// own: these send a real key event to it, the way the keyboard would while it is the key window (← → step through the
    /// selected items, Space / Esc close it, ↑ ↓ are handed to the file view), and one saves the panel's picture.
    private static func registerTestSeams(in app: AppRegistry) {
        func send(_ characters: String, code: UInt16, flags: NSEvent.ModifierFlags) {
            guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                guard
                    let event = NSEvent.keyEvent(
                        with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: panel.windowNumber, context: nil, characters: characters, charactersIgnoringModifiers: characters,
                        isARepeat: false, keyCode: code)
                else { return }
                panel.sendEvent(event)
            }
        }
        func arrow(_ key: NSEvent.SpecialKey) -> String { String(Character(UnicodeScalar(UInt32(key.rawValue))!)) }
        let arrows: NSEvent.ModifierFlags = [.numericPad, .function]
        let keys: [(id: String, characters: String, code: UInt16, flags: NSEvent.ModifierFlags)] = [
            ("quicklook.test.right", arrow(.rightArrow), 124, arrows), ("quicklook.test.left", arrow(.leftArrow), 123, arrows),
            ("quicklook.test.down", arrow(.downArrow), 125, arrows), ("quicklook.test.up", arrow(.upArrow), 126, arrows),
            ("quicklook.test.space", " ", 49, []), ("quicklook.test.escape", "\u{1B}", 53, []),
        ]
        for (index, key) in keys.enumerated() {
            app.commands.add(
                Command(
                    id: key.id, order: 900 + index, title: "Send \(key.id) to the Quick Look panel",
                    run: { _ in send(key.characters, code: key.code, flags: key.flags) }))
        }
        // the keyboard in a control that is not the file pane (a toolbar button under Full Keyboard Access, the path bar…): Space is its,
        // not Quick Look's. Nothing in the window takes the keyboard from the list by itself under e2e (the sidebar never takes it, as in Finder), so
        // this puts an invisible view that accepts it next to the pane and gives it the focus; `quicklook.test.focus-pane` gives it back
        app.commands.add(
            Command(
                id: "quicklook.test.focus-outside", order: 912, title: "Give the keyboard to a control outside the pane",
                run: { ctx in
                    guard let window = ctx.window.window, let content = window.contentView else { return }
                    let stray = content.subviews.compactMap { $0 as? StrayFocusView }.first ?? StrayFocusView()
                    if stray.superview == nil { content.addSubview(stray) }
                    window.makeFirstResponder(stray)
                }))
        app.commands.add(
            Command(
                id: "quicklook.test.focus-pane", order: 913, title: "Give the keyboard back to the file pane",
                run: { ctx in ctx.window.controller?.window?.contentViewController.map { ($0 as? MainSplitViewController)?.focusActivePane() } }))
        // The hand-over the panel makes when another window (or tab — a tab is a window) becomes the key one: `endPreviewPanelControl`
        // on the window that had the panel, `beginPreviewPanelControl` on the new one — the two calls the panel makes, on the real
        // controllers (an e2e app has no key window, so the panel never makes them itself). `…hand-over-late` makes them in the
        // other order.
        for (index, lateEnd) in [false, true].enumerated() {
            app.commands.add(
                Command(
                    id: lateEnd ? "quicklook.test.hand-over-late" : "quicklook.test.hand-over", order: 915 + index,
                    title: "Hand the Quick Look panel to this window",
                    run: { ctx in
                        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), let new = ctx.window.controller else { return }
                        let old = QuickLookCoordinator.shared.controller
                        if !lateEnd { old?.endPreviewPanelControl(panel) }
                        new.beginPreviewPanelControl(panel)
                        if lateEnd { old?.endPreviewPanelControl(panel) }
                    }))
        }
        // the panel is a window of its own, which the driver's screenshot does not know: this saves ITS picture (the window as the
        // compositor draws it, `screencapture -l`, never the screen) to `<userData>/quicklook-panel.png`
        app.commands.add(
            Command(
                id: "quicklook.test.capture-panel", order: 910, title: "Capture the Quick Look panel",
                run: { _ in
                    let userData = AppServices.shared.environment.userData
                    let note = userData.appendingPathComponent("quicklook-panel.txt")
                    guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else {
                        let panel = QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil
                        let why = "the panel is not visible (exists \(panel != nil), hidesOnDeactivate \(panel?.hidesOnDeactivate ?? false), "
                            + "app really active \(NSRunningApplication.current.isActive), app hidden \(NSApp.isHidden), "
                            + "frontmost \(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?"))"
                        try? why.write(to: note, atomically: true, encoding: .utf8)
                        return
                    }
                    let path = userData.appendingPathComponent("quicklook-panel.png").path
                    let process = Process()
                    let errors = Pipe()
                    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    process.arguments = ["-x", "-o", "-l\(panel.windowNumber)", path]
                    process.standardError = errors
                    try? process.run()
                    process.waitUntilExit()
                    // why a capture made no picture (the test shows it): screencapture's own words and exit status
                    let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    try? "window \(panel.windowNumber) onscreen=\(panel.isOnActiveSpace) exit \(process.terminationStatus): \(said)"
                        .write(to: note, atomically: true, encoding: .utf8)
                }))
    }
}

extension CommandContext {
    /// The keyboard is with the pane's file view — or with nobody in particular (the window itself) — and not with
    /// a toolbar control (Full Keyboard Access) or any other control outside the pane. Space belongs to whichever has it.
    var keyboardIsInPane: Bool {
        guard let nswindow = window.window else { return false }
        guard let responder = nswindow.firstResponder, responder !== nswindow else { return true }
        guard let view = responder as? NSView else { return false }
        guard let pane = nswindow.contentViewController?.paneController(paneID) else { return true }
        return view.isDescendant(of: pane.view)
    }
}

/// An invisible view that takes the keyboard (the e2e stand-in for a control outside the file pane).
private final class StrayFocusView: NSView {
    override var acceptsFirstResponder: Bool { true }
}
