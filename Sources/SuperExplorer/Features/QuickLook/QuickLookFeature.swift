import AppKit
import QuickLookUI
import SuperExplorerCore

/// Quick Look (Q1): Space, ⌘Y or File ▸ Quick Look “name” opens **the system's** Quick Look panel for the selection — the same
/// panel Finder uses, with its zoom-from-icon animation, full screen, share and open buttons, and the next / previous arrows when
/// several items are selected. There is no viewer of our own: the previews are whatever Quick Look can render on this Mac.
///
/// - `quicklook.toggle` — File ▸ Quick Look “name” / Close Quick Look “name” (⌘Y; the title follows the selection). The
///   preview pane's "Open Full Size" button runs this command, so the two never differ. Opens the panel for the active pane's
///   selection, or closes it when it is open; nothing selected = nothing happens.
/// - `quicklook.space` — Space, the key only (no menu line, as in Finder): the same toggle, but it takes the key only while the
///   keyboard is in the file pane and never while a text field (rename, path bar, search) is being edited. With nothing selected
///   Space is eaten, so it never reaches the list's type-to-select as a typed space.
/// - The panel's control (`acceptsPreviewPanelControl`…) sits on the window controller (`BrowserWindowController+QuickLook`),
///   the data source and delegate in `QuickLookCoordinator`, the zoom animation's seam in `QuickLookSource`.
final class QuickLookFeature: Feature {
    override class func register(in app: AppRegistry) {
        let hasSelection: @MainActor (CommandContext) -> Bool = { !$0.selection.isEmpty }

        app.commands.add(
            Command(
                id: "quicklook.toggle", order: 40, title: String(localized: "Quick Look"), keys: KeyChord("cmd+y"),
                menu: .file(20, order: 50), symbol: "eye",
                when: { QuickLookCoordinator.isOpen || hasSelection($0) },
                menuTitle: { QuickLookRules.menuTitle(names: $0.selection.map(\.name), isOpen: QuickLookCoordinator.isOpen) },
                run: { QuickLookCoordinator.toggle(in: $0) }))

        app.commands.add(
            Command(
                id: "quicklook.space", order: 41, title: String(localized: "Quick Look"), keys: KeyChord("space"),
                when: { !$0.isEditingText && $0.keyboardIsInPane },
                run: { QuickLookCoordinator.toggle(in: $0) }))

        // right-click: Finder's grouping puts "Quick Look “name”" with Rename / Duplicate (the `file` group)
        app.contextMenuItems.add(
            ContextMenuContribution(
                id: "quicklook.ctx", order: 50, group: 20,
                title: { QuickLookRules.menuTitle(names: $0.selection.map(\.name), isOpen: false) },
                when: hasSelection, run: { QuickLookCoordinator.toggle(in: $0) }))

        if AppServices.shared.environment.isE2E { registerTestSeams(in: app) }

        app.testState.add(
            TestStateContribution(id: "quicklook") {
                guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared() else {
                    return ["visible": false, "items": [String](), "index": NSNull(), "current": NSNull(), "controlled": false] as [String: Any]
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
                    "fullScreen": panel.isInFullScreenMode,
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
        // the panel is a window of its own, which the driver's screenshot does not know: this saves ITS picture (the window as the
        // compositor draws it, `screencapture -l`, never the screen) to `<userData>/quicklook-panel.png`
        app.commands.add(
            Command(
                id: "quicklook.test.capture-panel", order: 910, title: "Capture the Quick Look panel",
                run: { _ in
                    guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible else { return }
                    let path = AppServices.shared.environment.userData.appendingPathComponent("quicklook-panel.png").path
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                    process.arguments = ["-x", "-o", "-l\(panel.windowNumber)", path]
                    try? process.run()
                    process.waitUntilExit()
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
