import AppKit
import SuperExplorerCore
import SwiftUI

/// **Getting Started (ON2)**: the watcher that ticks the six lines, the checklist popover, and the tips "Show Me" puts on the real controls.
///
/// - **The watcher** runs only while the checklist is in use (`GettingStartedState.isTicking`): a short timer reads the few facts the six
///   lines are about (an address bar being edited, a search showing, the Quick Look panel on screen, a second pane, a Drop Stack that grew, the
///   palette open) and ticks a line on a TRANSITION (`GettingStartedWatch`). What was already so when it started — a window restored with
///   two panes — never ticks by itself. The user does the thing by any route (a click, a shortcut, a menu line, the palette) and it ticks.
/// - **The popover** is the list itself: "Getting Started · 2 of 6 done", six lines, "Hide Getting Started"; all six done it says "You know
///   your way around." and offers "Done".
/// - **Show Me** closes the list and puts a tip (a title, one sentence, "Got It") on the real control. A line done while its tip shows closes it.
@MainActor
final class GettingStartedController: NSObject, NSPopoverDelegate {
    static let shared = GettingStartedController()
    static let command = "welcome.getting-started"

    private var timer: Timer?
    private var previous: GettingStartedSignals?
    private var loop: ObservationLoop?
    private var wasTicking = false
    private var listClosedAt = Date.distantPast

    private let listPopover = NSPopover()
    private let tipPopover = NSPopover()
    private(set) var tipItem: GettingStartedItem?
    /// The lines ticked since launch, in order (the test driver: `ticks`).
    private(set) var ticks: [String] = []
    private weak var tipController: BrowserWindowController?
    /// Where the tip points, in screen coordinates (the test driver compares it with the real control).
    private var tipAnchorScreen: NSRect?

    private override init() {
        super.init()
        let animates = !AppServices.shared.environment.isE2E
        let list = NSHostingController(
            rootView: GettingStartedListView(
                show: { [weak self] in self?.showMe($0) }, hide: { [weak self] in self?.hide() }, finish: { [weak self] in self?.finish() },
                close: { [weak self] in self?.closeList() }))
        list.sizingOptions = .preferredContentSize
        listPopover.contentViewController = list
        listPopover.behavior = .transient
        listPopover.animates = animates
        listPopover.delegate = self
        tipPopover.behavior = .transient
        tipPopover.animates = animates
        tipPopover.delegate = self
        E2EAuxiliaryWindows.register("gettingstarted-list") { GettingStartedController.shared.listWindow }
        E2EAuxiliaryWindows.register("gettingstarted-tip") { GettingStartedController.shared.tipWindow }
    }

    // MARK: start and stop

    /// Called once the app is up: follows the checklist's phase (a timer only while it is in use) and opens the list by itself once, after
    /// Welcome's "Start Exploring".
    func activate() {
        loop = ObservationLoop { [weak self] in
            let ticking = WelcomeStore.shared.checklist.isTicking
            self?.phaseChanged(ticking: ticking)
        }
        NotificationCenter.default.addObserver(forName: WelcomeWindowController.didClose, object: nil, queue: .main) { [weak self] _ in
            // the question about Finder's favorites comes first, the list after it
            MainActor.assumeIsolated { if !FinderImport.shared.followsWelcome { self?.welcomeClosed() } }
        }
        NotificationCenter.default.addObserver(forName: FinderImport.didClose, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.welcomeClosed() }
        }
    }

    private func phaseChanged(ticking: Bool) {
        guard ticking != wasTicking else { return }
        wasTicking = ticking
        if ticking {
            // what is so when the watching begins never ticks: the first look only takes note (at once when the windows are there — a
            // Start Exploring — otherwise at the first look, once a restored window has appeared)
            previous = AppServices.shared.windows.controllers.isEmpty ? nil : currentSignals()
            let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
            timer.tolerance = 0.05  // a checklist can stay up for weeks: let the system batch the wake-ups
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        } else {
            timer?.invalidate()
            timer = nil
            previous = nil
            closeList()
            closeTip()
        }
    }

    /// Welcome closed: if "Start Exploring" began the checklist and it has not shown itself yet, its list opens once under the capsule.
    private func welcomeClosed() {
        let state = WelcomeStore.shared.checklist
        guard state.isTicking, !state.introduced else { return }
        WelcomeStore.shared.updateChecklist { $0.markIntroduced() }
        // next turn: the capsule has its place in the title bar by then
        DispatchQueue.main.async { [weak self] in self?.showList(in: AppServices.shared.windows.focused) }
    }

    // MARK: watching

    private func currentSignals() -> GettingStartedSignals {
        let controllers = AppServices.shared.windows.controllers
        var signals = GettingStartedSignals()
        signals.isEditingPath = controllers.contains { $0.window.flatMap(PathBarView.find(in:))?.isEditing == true }
        signals.isSearching = controllers.contains { $0.context.model.activeTab.panes.contains { $0.isSearching } }
        signals.paneCount = controllers.map { $0.context.model.activeTab.panes.count }.max() ?? 1
        signals.isQuickLookOpen = QuickLookCoordinator.isOpen
        signals.dropStackCount = DropStackStore.shared.count
        signals.isPaletteOpen = Palette.isOpen
        return signals
    }

    private func look() {
        guard WelcomeStore.shared.checklist.isTicking else { return }
        // a window that is not there yet (the app is still starting) has nothing to compare
        guard !AppServices.shared.windows.controllers.isEmpty else {
            previous = nil
            return
        }
        let now = currentSignals()
        defer { previous = now }
        guard let before = previous else { return }
        for item in GettingStartedWatch.done(from: before, to: now) { tick(item) }
    }

    private func tick(_ item: GettingStartedItem) {
        var changed = false
        WelcomeStore.shared.updateChecklist { changed = $0.tick(item) }
        guard changed else { return }
        ticks.append(item.rawValue)
        if tipItem == item { closeTip() }
    }

    // MARK: the list

    var listWindow: NSWindow? { listPopover.isShown ? listPopover.contentViewController?.view.window : nil }
    var tipWindow: NSWindow? { tipPopover.isShown ? tipPopover.contentViewController?.view.window : nil }

    /// Help ▸ Getting Started and a click on the capsule: bring the list back if it was hidden, and show it — or take it down when it is up.
    func toggleList(in controller: BrowserWindowController?) {
        // a click on the capsule while the list is up first dismisses the (transient) list, then arrives here: that click meant "put it away"
        if listPopover.isShown || Date().timeIntervalSince(listClosedAt) < 0.3 {
            closeList()
            return
        }
        bringBackIfNeeded()
        showList(in: controller)
    }

    /// Help ▸ Getting Started with no window open: the capsule comes back, there is nothing to point at yet.
    func bringBackIfNeeded() {
        if !WelcomeStore.shared.checklist.isTicking { WelcomeStore.shared.updateChecklist { $0.bringBack() } }
    }

    func showList(in controller: BrowserWindowController?) {
        guard let controller, let window = controller.window, window.isVisible, WelcomeStore.shared.checklist.isTicking else { return }
        closeTip()
        guard let (view, rect) = capsuleAnchor(in: controller) else { return }
        listPopover.show(relativeTo: rect, of: view, preferredEdge: .minY)
    }

    /// Under the capsule; when the window is too narrow for it, at the right end of the tab strip.
    private func capsuleAnchor(in controller: BrowserWindowController) -> (NSView, NSRect)? {
        guard let strip = controller.tabStrip else { return nil }
        // a capsule that has just appeared has no place until the strip has laid itself out
        strip.layoutSubtreeIfNeeded()
        if let capsule = strip.trailingItems.first(where: { $0 is GettingStartedCapsuleView }) as? GettingStartedCapsuleView,
            capsule.fit != .none, !capsule.isHidden, capsule.window != nil, capsule.bounds.width > 1
        {
            return (capsule, capsule.bounds)
        }
        return (strip, NSRect(x: strip.bounds.maxX - 24, y: 0, width: 24, height: strip.bounds.height))
    }

    func closeList() { if listPopover.isShown { listPopover.close() } }

    private func hide() {
        closeList()
        WelcomeStore.shared.updateChecklist { $0.hide() }
    }

    private func finish() {
        closeList()
        WelcomeStore.shared.updateChecklist { $0.finish() }
    }

    // MARK: Show Me

    func showMe(_ item: GettingStartedItem) {
        closeList()
        guard let controller = AppServices.shared.windows.focused, controller.window?.isVisible == true else { return }
        switch item {
        case .palette:
            // nothing to point at: it opens, which is the whole answer
            CommandDispatcher.shared.run(commandID: PaletteCatalog.openCommandID)
        case .typePath: tip(item, target: .addressBar, in: controller)
        case .search: tip(item, target: .search, in: controller)
        case .quickLook: tip(item, target: .fileList, in: controller)
        case .twoPanes: tip(item, target: .layoutSwitch, in: controller)
        case .dropStack:
            // the card must be there to point at: a hidden card comes back, a collapsed sidebar opens
            if DropStackVisibility.shared.isHidden { DropStackVisibility.shared.toggle() }
            if let split = controller.window?.contentViewController as? MainSplitViewController, split.isSidebarCollapsed {
                split.toggleSidebar(nil)
            }
            tip(item, target: .dropStack, in: controller, retries: 6)
        }
    }

    private func tip(_ item: GettingStartedItem, target: TipTarget, in controller: BrowserWindowController, retries: Int = 0) {
        guard let (view, rect) = TipAnchors.locate(target, in: controller) else {
            // not laid out yet (a sidebar that is opening): look again shortly; otherwise the window itself is the anchor
            if retries > 0 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak controller] in
                    guard let self, let controller else { return }
                    self.tip(item, target: target, in: controller, retries: retries - 1)
                }
                return
            }
            if let content = controller.window?.contentView {
                present(item, relativeTo: NSRect(x: content.bounds.midX - 1, y: content.bounds.maxY - 40, width: 2, height: 2), of: content, in: controller)
            }
            return
        }
        present(item, relativeTo: rect, of: view, in: controller)
    }

    private func present(_ item: GettingStartedItem, relativeTo rect: NSRect, of view: NSView, in controller: BrowserWindowController) {
        closeTip()
        tipItem = item
        tipController = controller
        if let window = view.window { tipAnchorScreen = window.convertToScreen(view.convert(rect, to: nil)) }
        let host = NSHostingController(rootView: GettingStartedTipView(item: item, gotIt: { [weak self] in self?.closeTip() }))
        host.sizingOptions = .preferredContentSize
        tipPopover.contentViewController = host
        tipPopover.show(relativeTo: rect, of: view, preferredEdge: .minY)
    }

    func closeTip() {
        tipItem = nil
        if tipPopover.isShown { tipPopover.close() }
    }

    func popoverDidClose(_ notification: Notification) {
        if (notification.object as? NSPopover) === tipPopover { tipItem = nil }
        if (notification.object as? NSPopover) === listPopover { listClosedAt = Date() }
    }

    // MARK: the test driver

    func snapshot() -> [String: Any] {
        let state = WelcomeStore.shared.checklist
        var result: [String: Any] = [
            "phase": state.phase.rawValue, "ticked": GettingStartedItem.allCases.filter(state.isDone).map(\.rawValue),
            "doneCount": state.doneCount, "introduced": state.introduced, "ticks": ticks, "watching": timer != nil,
            "progress": state.progressText,
        ]
        var capsules: [[String: Any]] = []
        for controller in AppServices.shared.windows.controllers {
            if let capsule = controller.tabStrip?.trailingItems.first(where: { $0 is GettingStartedCapsuleView }) as? GettingStartedCapsuleView {
                capsules.append(capsule.report)
            }
        }
        result["capsules"] = capsules
        result["capsule"] = AppServices.shared.windows.focused?.tabStrip?.trailingItems
            .compactMap { ($0 as? GettingStartedCapsuleView)?.report }.first ?? NSNull()
        if let window = listWindow { result["popover"] = Self.describe(window) } else { result["popover"] = NSNull() }
        if let window = tipWindow, let item = tipItem {
            var tip = Self.describe(window)
            tip["item"] = item.rawValue
            if let a = tipAnchorScreen { tip["anchor"] = ["x": a.minX, "y": a.minY, "width": a.width, "height": a.height] }
            result["tip"] = tip
        } else {
            result["tip"] = NSNull()
        }
        return result
    }

    private static func describe(_ window: NSWindow) -> [String: Any] {
        let f = window.frame
        return ["windowNumber": window.windowNumber, "frame": ["x": f.minX, "y": f.minY, "width": f.width, "height": f.height]]
    }
}
