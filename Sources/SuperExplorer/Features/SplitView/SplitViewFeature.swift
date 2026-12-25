import AppKit
import SuperExplorerCore
import SwiftUI

/// Split panes (SP1, Hap's E9.1–E9.3): the tab shows one, two (right or down) or four panes, each a full browser with its own folder,
/// view, selection and history. This feature adds the toolbar's layout switch, View ▸ Split ▸ …, the strip on top of each pane
/// and the click-to-activate monitor; the grid itself is `SplitGridView`, hosted by
/// `PaneAreaViewController`; the rules are Core's `SplitLayout`.
///
/// **Keys** (none of them is Finder's, none is used elsewhere in the app):
/// - ⌃⌘1 / 2 / 3 / 4 — Single Pane / Split Right / Split Down / Four Panes. ⌘1–4 are the views (Finder's), ⌥1–9 the launcher; ⌃ + ⌘
///   is the modifier pair Finder leaves alone (⌃⌘T / G / A / I are ours already) and the digit says "how many layout".
/// - Tab / ⇧Tab — next / previous pane, as in every dual-pane file manager (ForkLift, Commander One, Total Commander). Only while
///   the tab has several panes and the keyboard is in a pane's file view, so Tab keeps its key-view meaning in a text field, the
///   sidebar and the toolbar — and not at all with Full Keyboard Access on (System Settings ▸ Keyboard ▸ Keyboard navigation):
///   there Tab walks the controls, the panes' own strips included, and the pane the keyboard walks into becomes the active one.
///   A hidden shortcut: the menu line carries ⌥⌘→ / ⌥⌘← for the same thing.
/// - ⌥⌘1 / 2 / 3 / 4 — go to pane N (the badge on its header). ⌥ + ⌘ + digit is "jump to number N" next to the launcher's ⌥ + digit.
/// - ⌃⌥⌘ + arrows — move the divider (2 % of the space a key), ⌃⌥⌘= equalizes. Three modifiers on purpose: nothing else moves a
///   divider, and a plain arrow always belongs to the list.
final class SplitViewFeature: Feature {
    override class func register(in app: AppRegistry) {
        let submenu = String(localized: "Split")

        // MARK: layout
        let layouts: [(id: String, layout: TabLayout, title: String, symbol: String, digit: Int)] = [
            ("split.single", .single, String(localized: "Single Pane"), "rectangle", 1),
            ("split.right", .right, String(localized: "Split Right"), "rectangle.split.2x1", 2),
            ("split.down", .down, String(localized: "Split Down"), "rectangle.split.1x2", 3),
            ("split.quad", .quad, String(localized: "Four Panes"), "rectangle.split.2x2", 4),
        ]
        for entry in layouts {
            app.commands.add(
                Command(
                    id: entry.id, order: 400 + entry.digit, title: entry.title, keys: KeyChord("ctrl+cmd+\(entry.digit)"),
                    menu: .view(35, order: entry.digit, submenu: submenu), symbol: entry.symbol,
                    checked: { $0.model.activeTab.layout == entry.layout },
                    run: { SplitActions.setLayout(entry.layout, in: $0.window) }))
        }

        // MARK: panes
        // (also while a text is being typed, X28: going to a pane ends it, as a press in the pane does — a rename is kept, the crumbs come back)
        let several: @MainActor (CommandContext) -> Bool = { $0.model.activeTab.panes.count > 1 }
        app.commands.add(
            Command(
                id: "split.next-pane", order: 410, title: String(localized: "Next Pane"), keys: KeyChord("cmd+opt+right"),
                menu: .view(35, order: 11, submenu: submenu), when: several, run: { SplitActions.goNext(in: $0.window) }))
        app.commands.add(
            Command(
                id: "split.previous-pane", order: 411, title: String(localized: "Previous Pane"), keys: KeyChord("cmd+opt+left"),
                menu: .view(35, order: 12, submenu: submenu), when: several, run: { SplitActions.goNext(in: $0.window, reverse: true) }))
        // Tab / ⇧Tab: no menu line (a menu key equivalent would take Tab from every text field), only with the keyboard in a pane, and
        // never with Full Keyboard Access on — there Tab walks every control of the window, and a pane that took it would be a trap
        let tabbing: @MainActor (CommandContext) -> Bool = {
            $0.model.activeTab.panes.count > 1 && !$0.isEditingText && $0.keyboardIsInPane && !SplitActions.tabWalksControls
        }
        app.commands.add(
            Command(
                id: "split.key-next", order: 412, title: String(localized: "Next Pane"), keys: KeyChord("tab"), when: tabbing,
                run: { SplitActions.goNext(in: $0.window) }))
        app.commands.add(
            Command(
                id: "split.key-previous", order: 413, title: String(localized: "Previous Pane"), keys: KeyChord("shift+tab"),
                extraKeys: [KeyChord(key: "\u{19}", modifiers: [.shift])], when: tabbing,
                run: { SplitActions.goNext(in: $0.window, reverse: true) }))
        for n in 1...4 {
            app.commands.add(
                Command(
                    id: "split.pane-\(n)", order: 420 + n, title: String(localized: "Go to Pane \(n)"), keys: KeyChord("cmd+opt+\(n)"),
                    menu: .view(35, order: 20 + n, submenu: submenu),
                    when: { SplitActions.pane(number: n, in: $0.window) != nil },
                    run: { SplitActions.goTo(number: n, in: $0.window) }))
        }
        app.commands.add(
            Command(
                id: "split.close-pane", order: 430, title: String(localized: "Close Pane"), menu: .view(36, order: 1, submenu: submenu),
                when: { $0.model.activeTab.panes.count > 1 }, run: { SplitActions.close($0.paneID, in: $0.window) }))

        // MARK: dividers
        let moves: [(id: String, title: String, key: String, axis: SplitActions.Axis, step: SplitRatio.Step)] = [
            ("split.divider-left", String(localized: "Move Divider Left"), "left", .column, .less),
            ("split.divider-right", String(localized: "Move Divider Right"), "right", .column, .more),
            ("split.divider-up", String(localized: "Move Divider Up"), "up", .row, .less),
            ("split.divider-down", String(localized: "Move Divider Down"), "down", .row, .more),
        ]
        for (i, move) in moves.enumerated() {
            app.commands.add(
                Command(
                    id: move.id, order: 440 + i, title: move.title, keys: KeyChord("ctrl+opt+cmd+\(move.key)"),
                    menu: .view(37, order: i + 1, submenu: submenu),
                    when: { SplitActions.hasDivider(move.axis, in: $0.window) && !$0.isEditingText },
                    run: { SplitActions.moveDivider(move.axis, move.step, in: $0.window) }))
        }
        app.commands.add(
            Command(
                id: "split.equalize", order: 450, title: String(localized: "Equalize Panes"), keys: KeyChord("ctrl+opt+cmd+="),
                menu: .view(37, order: 10, submenu: submenu),
                when: { $0.model.activeTab.panes.count > 1 && !$0.isEditingText }, run: { SplitActions.equalize(in: $0.window) }))

        // the toolbar's layout switch is part of the View and layout pull-down since X25 (`Features/ViewSwitch/ViewLayoutMenu`): these
        // commands are what its lines run

        // MARK: the pane strip, the test state, the click monitor
        app.paneTops.add(PaneTopContribution(id: "split.header", order: 0) { PaneHeaderView(context: $0) })
        app.testState.add(TestStateContribution(id: "split") { SplitProbe.snapshot() })
        // test handle: Full Keyboard Access is a system setting no launch argument reaches — this says it is on (or off again)
        if AppServices.shared.environment.isE2E {
            app.commands.add(
                Command(id: "split.e2e-full-keyboard-access", order: 911, title: "E2E Full Keyboard Access") { _ in
                    SplitActions.e2eFullKeyboardAccess.toggle()
                })
            // …and this walks the keyboard into the next pane the way its Tab does: the first responder moves, nothing is activated
            app.commands.add(
                Command(id: "split.e2e-keyboard-to-next-pane", order: 912, title: "E2E Keyboard to Next Pane") { ctx in
                    let tab = ctx.model.activeTab
                    guard let next = tab.shape.next(after: tab.activePaneID) else { return }
                    ctx.window.window?.contentViewController?.paneController(next)?.focusContent()
                })
            // …and lets go of the keyboard, as AppKit does when the view that has it leaves the window
            app.commands.add(
                Command(id: "split.e2e-keyboard-to-nobody", order: 915, title: "E2E Keyboard to Nobody") { ctx in
                    ctx.window.window?.makeFirstResponder(nil)
                })
            // …and moves the column divider 100 pt the way VoiceOver does, through the splitter's accessibility value
            app.commands.add(
                Command(id: "split.e2e-accessibility-divider", order: 913, title: "E2E Accessibility Divider") { ctx in
                    ctx.window.splitGrid?.e2eMoveDividerByAccessibility(by: 100)
                })
            // …and this is the moment AppKit can put a pane through while the window's chrome moves (a terminal opens as the preview
            // pane slides away): safe-area insets wider than the pane itself. Run it again and they are back to normal. A pane's
            // view must come out of it showing its files (the icon grid: `IconViewController.putBackOnAxis`)
            app.commands.add(
                Command(id: "split.e2e-impossible-insets", order: 914, title: "E2E Impossible Insets") { ctx in
                    ctx.window.splitGrid?.e2eToggleImpossibleInsets()
                })
        }
        PaneActivation.install()
    }
}

// MARK: a click in a pane makes it the active one

/// A mouse press anywhere in a pane — its list, its empty space, its header, the rim of a shell — makes it the active pane (Hap: any
/// click activates) and gives it the keyboard. The views activate their pane themselves when they select something; this covers the rest
/// (empty space, the header, a view that does not), also in the pane that is the active one already while the keyboard is somewhere else
/// (X28; who takes it from whom is Core's `PanePress`). The ✕ of a header is left alone: closing a pane that is not the active one keeps
/// the active one active.
@MainActor
enum PaneActivation {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { event in
            MainActor.assumeIsolated { handle(event) }
            return event
        }
    }

    private static func handle(_ event: NSEvent) {
        guard let window = event.window, let controller = window.windowController as? BrowserWindowController else { return }
        let context = controller.context
        if AppServices.shared.environment.isE2E { probe(event, window: window, context: context) }
        // a sheet owns its window, an alert the whole app: a press beside it changes nothing behind it
        guard window.attachedSheet == nil, NSApp.modalWindow == nil, let grid = context.splitGrid,
            let frameView = window.contentView?.superview
        else { return }
        // what is under the pointer in the whole window: the toolbar, the sidebar and the bars float over the panes and are not "in" one
        guard let hit = frameView.hitTest(frameView.convert(event.locationInWindow, from: nil)), hit.isDescendant(of: grid),
            let id = grid.paneID(containing: hit), !hit.isInside(PaneCloseButton.self)
        else { return }
        let onControl = hit.isPartOfControl
        // a press beside the name that is being typed ends it and keeps it, as in Finder — also where nothing takes the keyboard by itself (the
        // big picture of the gallery, the strips on top), and before a right-click builds its menu
        if !onControl, InlineRename.isEditing(in: grid), !InlineRename.isField(hit) { SplitActions.finishEditing(in: context) }
        let wasActive = id == context.model.activeTab.activePaneID
        if !wasActive { context.model.activatePane(id) }
        // the view that was pressed may take the keyboard by itself (a list, a name being edited): look once the press has been handled
        DispatchQueue.main.async { [weak window, weak hit] in
            window?.contentViewController?.paneController(id)?.takeKeyboard(pressed: hit, paneWasActive: wasActive, onControl: onControl)
        }
    }
}

extension PaneActivation {
    /// What was under the last press (the test driver reads it): the views from the one that was hit up to the pane, the pane's number
    /// and who had the keyboard before it.
    private(set) static var lastPress: [String: Any] = [:]

    private static func probe(_ event: NSEvent, window: NSWindow, context: WindowContext) {
        let tab = context.model.activeTab
        guard let frameView = window.contentView?.superview,
            let hit = frameView.hitTest(frameView.convert(event.locationInWindow, from: nil))
        else { return lastPress = [:] }
        var chain: [String] = []
        var view: NSView? = hit
        while let v = view, !(v is SplitGridView), chain.count < 12 {
            chain.append(String(describing: type(of: v)))
            view = v.superview
        }
        let pane = context.splitGrid.flatMap { hit.isDescendant(of: $0) ? $0.paneID(containing: hit) : nil }
        lastPress = [
            "hit": chain, "pane": pane.map { SplitPaneNumbering.number(of: $0, in: tab) } ?? 0,
            "wasActive": pane == tab.activePaneID, "keyboardWasIn": String(describing: type(of: window.firstResponder ?? window)),
        ]
    }
}

extension NSView {
    /// Is this view, or one of its ancestors, an instance of `type`?
    func isInside<T: NSView>(_ type: T.Type) -> Bool {
        var view: NSView? = self
        while let v = view {
            if v is T { return true }
            view = v.superview
        }
        return false
    }

    /// Is this view a control that is pressed for what it does (a button, a scroll bar, a segment, a field to type in), or a part of one?
    /// (A table or a label is an `NSControl` too, and is not meant.)
    var isPartOfControl: Bool {
        var view: NSView? = self
        while let v = view, !(v is SplitPaneContainer) {
            switch v {
            case is NSButton, is NSSegmentedControl, is NSScroller, is NSSlider, is NSStepper, is NSDatePicker, is NSSwitch: return true
            case let field as NSTextField where field.isEditable: return true
            default: view = v.superview
            }
        }
        return false
    }
}

// MARK: for the test driver

enum SplitProbe {
    @MainActor
    static func snapshot() -> [String: Any] {
        guard let controller = AppServices.shared.windows.focused else { return [:] }
        let context = controller.context
        let tab = context.model.activeTab
        let grid = context.splitGrid
        let frames = grid?.containerFrames() ?? [:]
        let visible = grid?.containerFrames(visible: true) ?? [:]
        var panes: [[String: Any]] = []
        for pane in tab.panes {
            let frame = frames[pane.id] ?? .zero, seen = visible[pane.id] ?? .zero
            panes.append([
                "number": SplitPaneNumbering.number(of: pane.id, in: tab),
                "id": pane.id.raw,
                "active": pane.id == tab.activePaneID,
                "path": pane.path.path,
                "frame": ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height],
                "visible": ["x": seen.minX, "y": seen.minY, "width": seen.width, "height": seen.height],
            ])
        }
        return [
            "layout": tab.layout.rawValue,
            "paneCount": tab.panes.count,
            "active": SplitPaneNumbering.number(of: tab.activePaneID, in: tab),
            "sizes": ["col": tab.split.col, "row": tab.split.row],
            "gridSizes": ["col": grid?.sizes.col ?? 0.5, "row": grid?.sizes.row ?? 0.5],
            "panes": panes,
            "dividers": grid?.dividerReport() ?? [],
            "layoutPasses": grid?.layoutPasses ?? 0,
            "windowMinSize": ["width": controller.window?.minSize.width ?? 0, "height": controller.window?.minSize.height ?? 0],
            "activeMarkVisible": grid?.activeMarkVisible ?? false,
            "activeMarkColor": ActivePaneMarker.color(windowIsKey: controller.window?.isKeyWindow ?? false).name,
            // the pane the keyboard is in (0 = none of them: the toolbar, the sidebar, a bar, nobody)
            "keyboardPane": grid?.keyboardPane.map { SplitPaneNumbering.number(of: $0, in: tab) } ?? 0,
            "fullKeyboardAccess": SplitActions.tabWalksControls,
            "firstResponder": controller.window.map { String(describing: type(of: $0.firstResponder ?? $0)) } ?? "",
            "keyboardMoves": grid?.keyboardMoves ?? 0,
            "keyboardRescues": grid?.keyboardRescues ?? 0,
            "lastPress": PaneActivation.lastPress,
        ]
    }
}
