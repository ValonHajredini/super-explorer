import AppKit
import SuperExplorerCore

/// Opens windows and tabs, and puts a saved session back. The API other stories call is on `WindowContext`:
///
///     ctx.window.openInNewTab(url)       // a native window tab right after the current one, on `url`
///     ctx.window.openInNewWindow(url)    // a window of its own, cascaded from the current one
///
/// (both copy the view mode, sort and hidden-files flag of the pane they are opened from, like Hap's `openTab`).
/// **A tab is a window controller with its own `BrowserModel`**; the system draws the tab bar (`NSWindow` tabbing).
enum WindowManager {
    // MARK: opening

    /// A model for a new tab / window on `url` that looks like `pane` (view, sort, hidden files) and has `select` selected.
    static func model(at url: URL, like pane: PaneState?, select: [URL] = []) -> BrowserModel {
        // the view: the Settings' default (K2), else the one of the pane it is opened from; a window or tab opened
        // from a terminal pane shows files, not another terminal (TM1)
        let preferences = PreferencesStore.shared
        let inherited = pane.flatMap { $0.listsFolder ? $0.viewMode : nil }
        var state = BrowserState(startPath: url, viewMode: preferences.viewMode(inheriting: inherited))
        let id = state.activePane.id
        if let pane { state.setSort(id, pane.sort) }
        state.setShowHidden(id, pane?.showHidden ?? preferences.preferences.showHidden)
        if !select.isEmpty { state.navigate(id, to: url, select: select) }
        return BrowserModel(state: state)
    }

    /// A native tab right after `source`'s (Finder's place for it), on `url` — or, with `last`, after every tab of that window (⌘T and
    /// "+", TB4). Without a window to join it opens a window.
    @discardableResult
    static func openTab(
        at url: URL, from source: BrowserWindowController?, select: [URL] = [], activate: Bool = true, last: Bool = false
    ) -> BrowserWindowController {
        let neighbour = last ? source.flatMap { AppServices.shared.windows.tabs(of: $0).last } ?? source : source
        return openTab(model: model(at: url, like: source?.context.model.activePane, select: select), from: neighbour, activate: activate)
    }

    /// A native tab right after `source`'s showing `model`'s state (a new folder, or a saved terminal setup's tab, TM5).
    @discardableResult
    static func openTab(model: BrowserModel, from source: BrowserWindowController?, activate: Bool = true) -> BrowserWindowController {
        guard let host = source?.window, host.tabbingMode != .disallowed else {
            return openWindow(model: model, from: source)
        }
        let controller = BrowserWindowController(model: model, services: AppServices.shared)
        guard let tab = controller.window else { return controller }
        // a tab opened in the background leaves the tab that shows showing — which need not be `host` (several folders opened
        // as tabs go one after the other, each behind the one before)
        let showing = host.tabGroup?.selectedWindow ?? host
        host.addTabbedWindow(tab, ordered: .above)
        if activate { show(controller) } else if host.tabGroup?.selectedWindow !== showing { host.tabGroup?.selectedWindow = showing }
        SessionRecorder.shared.scheduleSave()
        return controller
    }

    /// A saved terminal setup (TM5) in a tab of its own right after `source`'s: its panes and terminals in their folders, new shells
    /// (nothing is run). `nil` when the setup holds nothing to open.
    @discardableResult
    static func openSetup(_ setup: TerminalSetup, from source: BrowserWindowController?) -> BrowserWindowController? {
        guard let tab = TabState(restoringSetup: setup) else { return nil }
        let controller = openTab(model: BrowserModel(state: BrowserState(tab: tab)), from: source)
        resolveVanishedFolders(of: controller, saved: setup.tab)
        return controller
    }

    /// A window of its own on `url`: the size of `source`'s window and cascaded down and to the right from it — or, when that window
    /// fills the screen, a new window's size centred over it (`WindowPlacement.newWindow`). `replacing`: another app's window this one
    /// takes the place of (X10, Finder's for a taken folder) — the new window gets its frame and goes right above it, see `takePlace`.
    @discardableResult
    static func openWindow(
        at url: URL, from source: BrowserWindowController?, select: [URL] = [], replacing: ReplacedWindow? = nil
    ) -> BrowserWindowController {
        openWindow(model: model(at: url, like: source?.context.model.activePane, select: select), from: source, replacing: replacing)
    }

    /// A window of its own showing `model`'s state (see `openWindow(at:…)`).
    @discardableResult
    static func openWindow(model: BrowserModel, from source: BrowserWindowController?, replacing: ReplacedWindow? = nil) -> BrowserWindowController {
        let services = AppServices.shared
        let controller = BrowserWindowController(model: model, services: services)
        if let window = controller.window {
            if let frame = replacing?.frame {
                let placed = WindowPlacement.replacing(
                    frame, screens: screens, minSize: (Double(Metrics.windowMinSize.width), Double(Metrics.windowMinSize.height)))
                window.setFrame(NSRect(placed), display: false)
                // it replaces a window already on screen: no "new window" zoom from 98 % with a spring past 100 % on top of it
                window.animationBehavior = .none
            } else if let host = source?.window {
                let hostFrame = host.styleMask.contains(.fullScreen) ? (source?.frameBeforeFullScreen ?? host.frame) : host.frame
                let screen = host.screen?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? hostFrame
                let frame = WindowPlacement.newWindow(
                    beside: SessionFrame(hostFrame), in: SessionFrame(screen),
                    preferred: (Double(Metrics.windowSize.width), Double(Metrics.windowSize.height)),
                    minSize: (Double(Metrics.windowMinSize.width), Double(Metrics.windowMinSize.height)))
                window.setFrame(NSRect(frame), display: false)
            } else {
                window.center()
            }
        }
        show(controller)
        if let replacing { takePlace(of: replacing, with: controller) }
        SessionRecorder.shared.scheduleSave()
        return controller
    }

    /// X10: the window that takes the place of another app's window goes right above it. An app in the background orders a window in
    /// BEHIND the front app's windows (measured: index 4 under the front app's 2), so without this it would wait under Finder's
    /// window until the activation, ~0.5 s later; `order(.above, relativeTo:)` works across apps. With Super Explorer already in front
    /// the window is on top anyway (and ordering it under a window of our own that is above Finder's would bury it). Under e2e the
    /// numbers are a fake Finder's, not windows. The window gets its open animation back once it is on screen.
    private static func takePlace(of replaced: ReplacedWindow, with controller: BrowserWindowController) {
        guard let window = controller.window else { return }
        if !NSApp.isActive, !AppServices.shared.environment.isE2E {
            // 0 = no window was there (X20, a Desktop folder opened before Finder could): above everything, not behind the front app
            if replaced.number > 0 { window.order(.above, relativeTo: replaced.number) } else { window.orderFrontRegardless() }
        }
        TakeoverFocus.keep(window)   // X10b: the activation must not hand the focus back to an older window of ours
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak window] in window?.animationBehavior = .default }
    }

    /// Bring `controller` to the front and make it the tab that shows. Under e2e the app is never active: the window is
    /// ordered front and selected in its tab group without taking focus.
    static func show(_ controller: BrowserWindowController) {
        WindowKeeper.shared.release(controller)  // TM9: a put-away window is brought back by this
        controller.present()
        // ordering a tab's window front shows that tab; select it explicitly only if that did not (setting it needlessly
        // makes the group re-order itself a turn later and could bury a window we had just brought forward)
        if let window = controller.window, let group = window.tabGroup, group.windows.count > 1, group.selectedWindow !== window {
            group.selectedWindow = window
        }
        // an e2e app is never active, so no window becomes key by itself and AppKit alone decides which one is "main": say it
        if AppServices.shared.environment.isE2E { controller.window?.makeMain() }
        AppServices.shared.windows.markFocused(controller)
    }

    /// Close the window and every tab in it (⇧⌘W). Closing the last window keeps the session as it was just before, so the next
    /// launch brings that window back (Hap's E14.4) — without this the tabs would leave the file one after the other.
    static func closeWindow(of context: WindowContext) {
        guard let controller = context.controller else { return }
        // a program running in a terminal of one of its tabs: the window is put away instead (TM9)
        TerminalCloseGuard.shared.closeWindow(of: controller) { closeApprovedWindow(of: context) }
    }

    static func closeApprovedWindow(of context: WindowContext) {
        guard let controller = context.controller, let window = controller.window else { return }
        let tabs = AppServices.shared.windows.tabs(of: controller)
        SessionRecorder.shared.whilePaused {
            // the selected tab goes last, so the tab bar does not select another one between closes
            for tab in tabs where tab !== controller { tab.window?.performClose(nil) }
            window.performClose(nil)
        }
    }

    // MARK: restoring

    /// The visible frames of the connected displays, the primary one first.
    static var screens: [SessionFrame] { NSScreen.screens.map { SessionFrame($0.visibleFrame) } }

    /// Put the saved session back (windows back to front, every window with its tabs in order, frame and full screen).
    /// Returns whether any window came back; `false` means the caller opens its normal first window.
    @discardableResult
    static func restore(_ session: SessionSnapshot) -> Bool {
        let saved = session.restorableWindows
        guard !saved.isEmpty else { return false }
        let recorder = SessionRecorder.shared
        recorder.isRestoring = true
        defer {
            recorder.isRestoring = false
            recorder.scheduleSave()
        }

        /// One restored window: its tab controllers (in tab-bar order) with the saved tab each came from, and where it sits.
        struct Restored {
            var tabs: [(controller: BrowserWindowController, saved: SessionTab)]
            var window: SessionWindow
            var frame: SessionFrame
            var selected: BrowserWindowController { tabs[min(window.validSelectedTab, tabs.count - 1)].controller }
        }

        let screens = Self.screens
        var movedCount = 0
        var restored: [Restored] = []
        for window in saved {
            let tabs: [(controller: BrowserWindowController, saved: SessionTab)] = window.tabs.compactMap { tab in
                BrowserState(restoring: tab).map { (BrowserWindowController(model: BrowserModel(state: $0)), tab) }
            }
            guard let firstWindow = tabs.first?.controller.window else { continue }

            // a frame on an unplugged display lands on a visible screen; several such windows cascade
            let frame = WindowPlacement.place(
                window.frame, screens: screens, minSize: (Metrics.windowMinSize.width, Metrics.windowMinSize.height),
                cascadeIndex: movedCount)
            if frame != window.frame { movedCount += 1 }
            firstWindow.setFrame(NSRect(frame), display: false)

            // A window of its own, whatever System Settings ▸ Desktop & Dock ▸ "Prefer tabs when opening documents" says: with
            // "Always", AppKit puts a window that comes on screen into the tab bar of the one in front — every saved window
            // would come back as a tab of the first. That setting is about NEW windows; these are the user's own arrangement.
            firstWindow.tabbingMode = .disallowed
            firstWindow.orderFront(nil)
            firstWindow.tabbingMode = .automatic
            // the tabs, in tab-bar order: each one goes right after the previous
            var previous = firstWindow
            for tab in tabs.dropFirst() {
                guard let tabWindow = tab.controller.window else { continue }
                previous.addTabbedWindow(tabWindow, ordered: .above)
                previous = tabWindow
            }
            restored.append(Restored(tabs: tabs, window: window, frame: frame))
        }
        guard !restored.isEmpty else { return false }

        // now show them, back to front: the window that was in front is ordered last, with the tab that was showing. Every
        // tab is ordered in once first — AppKit's Show Next / Previous Tab skips a tab window that never was on screen
        for item in restored { show(item.selected) }

        // AppKit picks a key window by itself once launching is over, which can be a window that was further back: once that
        // has happened, the window that was in front is in front again
        if let front = restored.last?.selected {
            DispatchQueue.main.async { if front.window?.isVisible == true { show(front) } }
        }

        // folders that vanished while the app was closed reopen at their nearest existing parent (off the main thread)
        for item in restored {
            for (controller, saved) in item.tabs { resolveVanishedFolders(of: controller, saved: saved) }
        }

        // full screen last: toggling it before the other windows exist would pull them in as tabs of the full-screen one
        for item in restored where item.window.isFullScreen {
            // the frame the window comes back to when full screen ends is the one it had before (the placed one)
            for tab in item.tabs { tab.controller.frameBeforeFullScreen = NSRect(item.frame) }
            item.selected.window?.toggleFullScreen(nil)
        }
        return true
    }

    /// Check (off the main thread) that the folders a restored tab names still exist; a pane whose folder is gone is moved to the
    /// nearest existing parent and loses history entries that are gone too.
    static func resolveVanishedFolders(of controller: BrowserWindowController, saved: SessionTab) {
        let model = controller.context.model
        let paneIDs = model.state.activeTab.panes.map(\.id)
        guard paneIDs.count == saved.panes.count else { return }
        let jobs = Array(zip(paneIDs, saved.panes))
        let environment = AppServices.shared.environment
        // a folder on a disk that is no longer mounted reopens at home, not at "/Volumes" (under e2e: the fixture that stands for it)
        let mountRoots = SessionSanitizer.mountRoots + [environment.volumesDir].compactMap { $0 }
        Task { @MainActor [weak model] in
            let resolved = await SessionFolders.sanitize(jobs.map { $0.1 }, home: environment.home, mountRoots: mountRoots)
            guard let model else { return }
            for ((id, original), sanitized) in zip(jobs, resolved) {
                model.applyRestoredPane(id, from: original, sanitized: sanitized)
            }
        }
    }
}

/// The file-system part of restoring: which of the saved folders still exist. Off the main thread — a folder on a network
/// volume that went away can make a `stat` wait.
enum SessionFolders {
    @concurrent
    static func sanitize(_ panes: [SessionPane], home: URL?, mountRoots: [URL]) async -> [SessionPane] {
        panes.map { SessionSanitizer.sanitize($0, home: home, mountRoots: mountRoots, isFolder: isFolder) }
    }

    nonisolated static func isFolder(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}

// MARK: - the API other features call

extension WindowContext {
    /// Open `url` in a new native tab right after this one (⌘-double-click on a folder, "Open in New Tab").
    @discardableResult
    func openInNewTab(_ url: URL, select: [URL] = [], activate: Bool = true) -> BrowserWindowController {
        WindowManager.openTab(at: url, from: controller, select: select, activate: activate)
    }

    /// Open `url` in a window of its own ("Open in New Window", ⌘N).
    @discardableResult
    func openInNewWindow(_ url: URL, select: [URL] = []) -> BrowserWindowController {
        WindowManager.openWindow(at: url, from: controller, select: select)
    }
}

extension SessionFrame {
    init(_ rect: NSRect) { self.init(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height) }
}

extension NSRect {
    init(_ frame: SessionFrame) { self.init(x: frame.x, y: frame.y, width: frame.width, height: frame.height) }
}
