import AppKit
import QuickLookUI
import SuperExplorerCore

/// The tabs of a window that was put away, in tab-bar order, the one that showed and the window's frame.
final class PutAwayRecord {
    let tabs: [BrowserWindowController]
    let selected: BrowserWindowController
    let frame: NSRect
    init(tabs: [BrowserWindowController], selected: BrowserWindowController, frame: NSRect) {
        self.tabs = tabs; self.selected = selected; self.frame = frame
    }
}

/// TM9: closing a window that still has a program running in a terminal (Claude Code working, a server, a build) puts the window
/// AWAY instead — ordered out, never closed. No `windowWillClose` is sent, so `TerminalHostController` keeps every shell, its screen and
/// its scrollback alive and reading output; the Dock icon, the Dock menu and `WindowManager.show` bring it back as it was.
///
/// A put-away window is still an open window: it stays in the registry and in the session file, but is not "the window" any command,
/// menu or open-from-outside acts on (`WindowRegistry.focused` / `tabGroups` leave it out). The state is one flag per tab
/// (`BrowserWindowController.isPutAway`, every tab of the group at once); the rest is derived from it, so there is no list to keep in step.
final class WindowKeeper {
    static let shared = WindowKeeper()

    /// How many windows were brought back (the test driver) and how many put away.
    private(set) var reopened = 0
    private(set) var putAwayCount = 0
    /// Groups waiting for full screen to end before they are ordered out (the group's first tab).
    private var waitingForFullScreen: Set<ObjectIdentifier> = []

    private var registry: WindowRegistry { AppServices.shared.windows }

    // MARK: what is running

    /// The shells of these tabs that have a program in the foreground — Claude Code, a server, a build; a shell resting at its prompt
    /// does not count (`TerminalSession.isBusy`: exactly what the question before closing a terminal asks).
    static func runningPrograms(in tabs: [BrowserWindowController]) -> Int {
        let models = tabs.map(\.context.model)
        return TerminalSession.all.values.filter { session in session.isBusy && models.contains { $0 === session.model } }.count
    }

    // MARK: putting away

    /// Put the whole window `controller` belongs to away: every tab, the showing one last. Idempotent.
    func putAway(_ controller: BrowserWindowController) {
        let tabs = registry.tabs(of: controller)
        guard let first = tabs.first, !first.isPutAway else { return }
        let shown = registry.selectedTab(of: controller)
        // a window in full screen leaves it first (ordering a full-screen window out would leave its Space empty behind): it comes back
        // windowed, at the frame it had before — `didExitFullScreen` finishes
        if let window = shown.window, window.styleMask.contains(.fullScreen) {
            // AppKit ignores a toggle in the middle of a full-screen transition: waiting for an exit that never starts would leave the
            // window impossible to close, so such a close is dropped and the user's next one is the one that counts
            guard !shown.isChangingFullScreen, waitingForFullScreen.insert(ObjectIdentifier(first)).inserted else { return }
            window.toggleFullScreen(nil)
            return
        }
        finishPuttingAway(tabs, shown: shown)
    }

    /// `windowDidExitFullScreen` of a tab: a put-away that waited for it goes on.
    func didExitFullScreen(_ controller: BrowserWindowController) {
        let tabs = registry.tabs(of: controller)
        guard let first = tabs.first, waitingForFullScreen.remove(ObjectIdentifier(first)) != nil else { return }
        // AppKit has not finished with the window yet in this very callback: the next turn
        DispatchQueue.main.async { [self] in finishPuttingAway(registry.tabs(of: controller), shown: registry.selectedTab(of: controller)) }
    }

    /// `windowDidFailToExitFullScreen` of a tab: the window stays as it is and a later close tries again.
    func didFailToExitFullScreen(_ controller: BrowserWindowController) {
        guard let first = registry.tabs(of: controller).first else { return }
        waitingForFullScreen.remove(ObjectIdentifier(first))
    }

    private func finishPuttingAway(_ tabs: [BrowserWindowController], shown: BrowserWindowController) {
        // the session notes the window as it stands now (a relaunch brings it back visible, its shells fresh)
        SessionRecorder.shared.saveNow()
        // ordering a tab window out takes it out of its tab group, so the group is remembered here and made again on the way back
        let record = PutAwayRecord(tabs: tabs, selected: shown, frame: shown.window?.frame ?? .zero)
        // the system's Quick Look panel belongs to a window that is going off screen: it goes with it, as it does when the window closes
        if QuickLookCoordinator.isOpen, let holder = QuickLookCoordinator.shared.controller, tabs.contains(where: { $0 === holder }) {
            QLPreviewPanel.shared()?.orderOut(nil)
        }
        for tab in tabs { tab.putAwayRecord = record }
        for tab in tabs where tab !== shown { tab.window?.orderOut(nil) }
        shown.window?.orderOut(nil)
        putAwayCount += 1
        afterChange()
    }

    // MARK: bringing back

    /// The put-away windows, each as its tabs in tab-bar order.
    var putAwayGroups: [[BrowserWindowController]] { registry.allTabGroups.filter { $0.first?.isPutAway == true } }

    var hasPutAway: Bool { !putAwayGroups.isEmpty }

    /// `controller`'s window if it is put away: out of the "put away" state — the caller then orders it in (`WindowManager.show`).
    /// Returns whether it was.
    @discardableResult
    func release(_ controller: BrowserWindowController) -> Bool {
        guard let record = controller.putAwayRecord else { return false }
        for tab in record.tabs { tab.putAwayRecord = nil }
        reassemble(record)
        reopened += 1
        afterChange()
        return true
    }

    /// The tab group again, as it was: the first tab's window at the frame it had, the others as tabs right after each other (the way
    /// `WindowManager.restore` builds a window); the caller shows the tab that is wanted.
    private func reassemble(_ record: PutAwayRecord) {
        // a tab that was closed meanwhile (by code: the registry no longer has it) is not put back
        let tabs = record.tabs.filter { registry.controllers.contains($0) }
        guard let first = tabs.first?.window else { return }
        first.setFrame(record.frame, display: false)
        // a window of its own whatever "Prefer tabs when opening documents" says (as `restore` does)
        first.tabbingMode = .disallowed
        first.orderFront(nil)
        first.tabbingMode = .automatic
        var previous = first
        for tab in tabs.dropFirst() {
            guard let window = tab.window else { continue }
            previous.addTabbedWindow(window, ordered: .above)
            previous = window
        }
    }

    /// The Dock icon: every put-away window comes back, in the order they were in — the one that was in front last is in front.
    func bringBackAll() {
        let groups = putAwayGroups
        var list = PutAwayList()
        var byID: [Int: BrowserWindowController] = [:]
        for (index, group) in groups.enumerated() {
            guard let shown = group.first(where: { registry.selectedTab(of: $0) === $0 }) ?? group.first else { continue }
            list.put(index, recency: registry.recency(of: group))
            byID[index] = shown
        }
        for id in list.backToFront { if let shown = byID[id] { WindowManager.show(shown) } }
    }

    // MARK: the Dock menu

    /// The put-away windows, the most recent first — what the Dock icon's menu lists.
    var dockEntries: [BrowserWindowController] {
        let groups = putAwayGroups
        var list = PutAwayList()
        for (index, group) in groups.enumerated() { list.put(index, recency: registry.recency(of: group)) }
        return list.menuOrder.compactMap { index in
            let group = groups[index]
            return group.first(where: { registry.selectedTab(of: $0) === $0 }) ?? group.first
        }
    }

    /// The line for a put-away window: its title (the folder it shows) — and, when it holds several tabs, how many.
    static func dockTitle(of shown: BrowserWindowController) -> String {
        let title = shown.window?.title ?? ""
        let tabs = AppServices.shared.windows.tabs(of: shown).count
        return tabs > 1 ? String(localized: "\(title) (\(tabs) tabs)") : title
    }

    // MARK: after a change

    private func afterChange() {
        TabStrips.setNeedsReload()
        SessionRecorder.shared.scheduleSave()
        TerminalSetupsModel.shared.refresh()
    }

    // MARK: test driver

    var testState: [String: Any] {
        let model = TerminalSetupsModel.shared
        let groups = putAwayGroups
        let windows: [[String: Any]] = groups.map { group in
            let shown = group.first(where: { registry.selectedTab(of: $0) === $0 }) ?? group[0]
            let frame = shown.window?.frame ?? .zero
            return [
                "title": shown.window?.title ?? "", "dockTitle": Self.dockTitle(of: shown), "tabs": group.count,
                "windowNumber": shown.window?.windowNumber ?? 0, "visible": group.contains { $0.window?.isVisible == true },
                "running": Self.runningPrograms(in: group),
                "frame": ["x": frame.minX, "y": frame.minY, "width": frame.width, "height": frame.height],
                "activity": TerminalActivity.combined(group.map { model.activity(ofTab: $0).state }).rawValue,
                "tabActivity": group.map { model.activity(ofTab: $0).state.rawValue },
            ]
        }
        return [
            "putAway": windows, "count": windows.count, "puts": putAwayCount, "reopened": reopened,
            "dockMenu": dockEntries.map(Self.dockTitle(of:)),
            "waitingForFullScreen": !waitingForFullScreen.isEmpty,
        ]
    }
}
