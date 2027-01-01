import AppKit
import SuperExplorerCore

/// What the Save Setup button, the chips and View ▸ Terminal ▸ Save Setup… do (TM5). The sheets are `NSAlert`s; the rules are Core's.
@MainActor
enum TerminalSetupActions {
    private static var model: TerminalSetupsModel { .shared }

    // MARK: saving

    /// The tab has a terminal and is not a saved setup (any more): the footer offers to save it.
    static func canSave(_ tab: TabState, setups: TerminalSetups) -> Bool {
        tab.hasTerminal && setups.live(tab.setupID) == nil
    }

    static func canSave(in context: WindowContext) -> Bool { canSave(context.model.activeTab, setups: model.setups) }

    /// "Save Setup…": ask for a name (the first file pane's folder, by default), then keep the tab as a setup and remember it is one.
    static func save(in context: WindowContext) {
        guard canSave(in: context), let window = context.window else { return }
        let tab = context.model.activeTab
        let folder = (tab.filePanes.first ?? tab.activePane).path
        let suggested = model.setups.suggestedName(for: FileManager.default.displayName(atPath: folder.path))
        askName(
            kind: "save", title: String(localized: "Save terminal setup"),
            message: String(localized: "Name this arrangement of panes and terminals. Opening it brings back the layout and the folders, and starts again what is known to be safe: dev servers, Claude Code and Codex."),
            initial: suggested, confirm: String(localized: "Save"), on: window
        ) { name in
            // the tab may have changed while the sheet was up: what it is now is what is saved — if it still can be
            guard canSave(in: context) else { return }
            var made: TerminalSetup?
            let now = context.model.activeTab
            let running = RunningPrograms.fill(now.setupSnapshot, from: now)
            model.change {
                made = $0.add(name: name, tab: now)
                if let made { $0.remember(id: made.id, running: running, forgets: true) }
                return made != nil
            }
            if let made { context.model.setSetupID(made.id) }
            model.refresh()
        }
    }

    // MARK: updating (TM8)

    /// The saved setup this tab is, when it has a terminal and has moved away from what was saved (a split, a closed shell, a `cd`, a
    /// divider): the footer then offers "Update Setup". `nil` while the tab is no setup or is exactly it.
    static func pendingUpdate(_ tab: TabState, setups: TerminalSetups) -> TerminalSetup? {
        guard tab.hasTerminal, let id = setups.live(tab.setupID), let setup = setups.setup(id: id), setup.differs(from: tab) else { return nil }
        return setup
    }

    static func pendingUpdate(in context: WindowContext) -> TerminalSetup? { pendingUpdate(context.model.activeTab, setups: model.setups) }

    /// "Update Setup": the setup now holds this tab's arrangement — no sheet, nothing else is touched.
    static func updateThisTab(in context: WindowContext) {
        guard let setup = pendingUpdate(in: context) else { return }
        update(setup.id, from: context)
    }

    // MARK: the chips

    /// A click on a chip.
    static func choose(_ id: String, in context: WindowContext) {
        guard let setup = model.setups.setup(id: id), let window = context.window else { return }
        // open in THIS tab: only the keyboard goes to its terminal
        if context.model.activeTab.setupID == id {
            giveKeyboardToTerminal(of: context)
            return
        }
        let name = setup.name
        // TM7: a setup that is open in another tab is only switched to — no question; "Open in New Tab" in the chip's menu opens it again
        if let target = openTab(of: id, preferring: context.controller) {
            goTo(target)
            return
        }
        ask(
            kind: "open", title: String(localized: "Open “\(name)”?"),
            message: openMessage(setup.tab.programs),
            buttons: [
                (String(localized: "Open in New Tab"), "terminal-setup.open-tab"),
                (String(localized: "Open Here"), "terminal-setup.open-here"),
                (String(localized: "Cancel"), "terminal-setup.cancel"),
            ], on: window
        ) { answer in
            switch answer {
            case 0: openInNewTab(setup, from: context)
            case 1: openHere(setup, in: context)
            default: break
            }
        }
    }

    private static func openMessage(_ programs: [ShellProgram]) -> String {
        guard !programs.isEmpty else { return String(localized: "It brings back its panes and its terminals in their folders. Nothing is run.") }
        let names = programs.map(\.title).formatted(.list(type: .and))
        return String(localized: "It brings back its panes and its terminals in their folders, and starts \(names) again.")
    }

    /// The tab a click on the chip of `id` goes to, from `source`'s window: one in that window (the one shown most recently), else the
    /// one in the window that was in front most recently. `nil` = the setup is open in no other tab.
    static func openTab(of id: String, preferring source: BrowserWindowController?) -> BrowserWindowController? {
        let elsewhere = model.tabs(of: id).filter { $0 !== source }  // most recently in front first
        let group = source.map { AppServices.shared.windows.tabs(of: $0) } ?? []
        return elsewhere.first { tab in group.contains { $0 === tab } } ?? elsewhere.first
    }

    /// Bring the window of `target` forward and make its tab the one that shows.
    /// The terminal of that tab has the keyboard afterwards (TM7): the tab is on screen first, a turn later its views are in the window.
    static func goTo(_ target: BrowserWindowController) {
        WindowManager.show(target)
        giveKeyboardToTerminal(of: target.context)
        Task { @MainActor in giveKeyboardToTerminal(of: target.context) }
    }

    /// "Open in New Tab" in a chip's menu: the setup again in a tab of its own, even where it is already open.
    static func openInNewTab(_ id: String, from context: WindowContext) {
        guard var setup = model.setups.setup(id: id) else { return }
        // a second copy starts nothing: the first one has the port and the conversation
        if !model.tabs(of: id).isEmpty { setup.tab = setup.tab.withoutPrograms() }
        openInNewTab(setup, from: context)
    }

    static func openInNewTab(_ setup: TerminalSetup, from context: WindowContext) {
        guard WindowManager.openSetup(setup, from: context.controller) != nil else { return }
        model.refresh()
    }

    /// "Open Here": this tab turns into the setup. Any shell that would end goes through `TerminalCloseGuard` first, which asks when one is busy.
    static func openHere(_ setup: TerminalSetup, in context: WindowContext) {
        guard let next = context.model.activeTab.becoming(setup) else { return }
        let ended = context.model.activeTab.panesEnded(becoming: next)
        SplitActions.finishEditing(in: context)
        TerminalCloseGuard.shared.whenAllowed(ending: ended, on: context.window) {
            // the question was up for a while: the setup may have been removed, or the tab may be another one now
            guard let fresh = context.model.activeTab.becoming(setup), model.setups.contains(id: setup.id) else { return }
            // a terminal that came into the tab while the question was up was not asked about: ask again, about all of them
            guard Set(context.model.activeTab.panesEnded(becoming: fresh)).isSubset(of: Set(ended)) else { return openHere(setup, in: context) }
            guard context.model.becomeSetup(setup) != nil else { return }
            if let controller = context.controller { WindowManager.resolveVanishedFolders(of: controller, saved: setup.tab) }
            model.refresh()
            Task { SplitActions.focusActivePane(in: context) }
        }
    }

    static func giveKeyboardToTerminal(of context: WindowContext) {
        let tab = context.model.activeTab
        guard let pane = tab.terminalPanes.first(where: { $0.id == tab.activePaneID }) ?? tab.terminalPanes.first else { return }
        TerminalActions.focus(shell: pane.focusedShell, in: pane.id, window: context)
    }

    // MARK: the chip's menu

    static func rename(_ id: String, in context: WindowContext) {
        guard let setup = model.setups.setup(id: id), let window = context.window else { return }
        askName(
            kind: "rename", title: String(localized: "Rename “\(setup.name)”"), message: String(localized: "Choose a new name for this setup."),
            initial: setup.name, confirm: String(localized: "Rename"), on: window
        ) { name in model.change { $0.rename(id: id, to: name) } }
    }

    /// "Update with This Tab": the setup now holds this tab's arrangement, and this tab is the setup.
    static func update(_ id: String, from context: WindowContext) {
        let tab = context.model.activeTab
        guard tab.hasTerminal, model.setups.contains(id: id) else { return }
        let running = RunningPrograms.fill(tab.setupSnapshot, from: tab)
        model.change {
            let before = $0.setup(id: id)
            $0.update(id: id, from: tab)
            $0.remember(id: id, running: running, forgets: true)
            return $0.setup(id: id) != before
        }
        context.model.setSetupID(id)
        model.refresh()
    }

    /// "Remove": the setup is gone from every footer. Nothing that is open is closed; the tabs that were it are plain tabs again (and offer
    /// to save themselves).
    static func remove(_ id: String) { model.change { $0.remove(id: id) } }

    // MARK: sheets

    /// A sheet with a text field, the name being asked for. `done` gets the name as typed (Core cleans it); not called on Cancel.
    private static func askName(
        kind: String, title: String, message: String, initial: String, confirm: String, on window: NSWindow,
        done: @escaping @MainActor (String) -> Void
    ) {
        guard window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        let field = NSTextField(string: initial)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        field.placeholderString = String(localized: "Name")
        field.setAccessibilityIdentifier("terminal-setup.sheet.name")
        field.cell?.setAccessibilityIdentifier("terminal-setup.sheet.name")
        field.setAccessibilityLabel(String(localized: "Name"))
        alert.accessoryView = field
        let ok = alert.addButton(withTitle: confirm)
        let cancel = alert.addButton(withTitle: String(localized: "Cancel"))
        identify(ok, "terminal-setup.sheet.confirm")
        identify(cancel, "terminal-setup.sheet.cancel")
        // a blank name cannot be saved
        let watcher = NameWatcher(field: field, button: ok)
        alert.window.initialFirstResponder = field
        model.lastQuestion = ["kind": kind, "title": title, "message": message, "buttons": [confirm, cancel.title], "name": initial]
        alert.beginSheetModal(for: window) { response in
            withExtendedLifetime(watcher) {}
            alert.window.orderOut(nil)  // the window can take its next sheet only once this one is gone
            guard response == .alertFirstButtonReturn else { return }
            let name = field.stringValue
            Task { done(name) }
        }
        DispatchQueue.main.async {
            alert.window.makeFirstResponder(field)
            field.selectText(nil)
        }
    }

    /// A question with buttons; `answer` gets the index of the one pressed (the last one is Cancel and is not an answer).
    private static func ask(
        kind: String, title: String, message: String, buttons: [(title: String, id: String)], on window: NSWindow,
        answer: @escaping @MainActor (Int) -> Void
    ) {
        guard window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        for button in buttons { identify(alert.addButton(withTitle: button.title), button.id) }
        model.lastQuestion = ["kind": kind, "title": title, "message": message, "buttons": buttons.map(\.title)]
        alert.beginSheetModal(for: window) { response in
            alert.window.orderOut(nil)
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard index >= 0, index < buttons.count - 1 else { return }  // Cancel (the last button) answers nothing
            Task { answer(index) }
        }
    }

    private static func identify(_ button: NSButton, _ identifier: String) {
        button.setAccessibilityIdentifier(identifier)
        button.cell?.setAccessibilityIdentifier(identifier)
    }
}

/// Keeps a sheet's default button disabled while its name field is blank.
private final class NameWatcher: NSObject {
    private let field: NSTextField
    private let button: NSButton

    init(field: NSTextField, button: NSButton) {
        self.field = field
        self.button = button
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(changed), name: NSControl.textDidChangeNotification, object: field)
        changed()
    }

    @objc private func changed() { button.isEnabled = TerminalSetups.cleaned(field.stringValue) != nil }
}
