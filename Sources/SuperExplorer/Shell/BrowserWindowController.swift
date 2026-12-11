import AppKit
import SuperExplorerCore

/// One Super Explorer window: a unified title bar + toolbar over a split view (sidebar | content), with its own
/// `BrowserModel`. Every window is a full browser — tabs, panes, selection and view state are per window.
final class BrowserWindowController: NSWindowController, NSWindowDelegate {
    static let windowIdentifier = NSUserInterfaceItemIdentifier("app.superexplorer.browser-window")
    static let tabbingIdentifier = "app.superexplorer.browser"
    static let frameAutosaveName = "app.superexplorer.browser-window"

    let context: WindowContext
    private let toolbarController: ToolbarController
    private var chromeLoop: ObservationLoop?

    init(startPath: URL, services: AppServices = .shared) {
        let model = BrowserModel(startPath: startPath)
        let context = WindowContext(model: model, registry: services.registry, services: services)
        self.context = context

        let window = BrowserWindow(
            contentRect: NSRect(origin: .zero, size: Metrics.windowSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.minSize = Metrics.windowMinSize
        window.isReleasedWhenClosed = false
        // native window tabs (N2): windows join one tab group when the user's setting (System Settings ▸ Desktop & Dock ▸
        // "Prefer tabs when opening documents") says so
        window.tabbingMode = .automatic
        window.tabbingIdentifier = BrowserWindowController.tabbingIdentifier
        window.titleVisibility = .visible
        window.toolbarStyle = .unified
        window.identifier = BrowserWindowController.windowIdentifier

        let split = MainSplitViewController(context: context)
        window.contentViewController = split
        window.setContentSize(Metrics.windowSize)

        toolbarController = ToolbarController(context: context)
        window.toolbar = toolbarController.toolbar

        super.init(window: window)
        context.controller = self
        window.browser = self
        window.delegate = self
        // State restoration + frame autosave, the standard way (an e2e app opts out unless a test asks, see AppEnvironment)
        window.isRestorable = services.environment.restoresWindows
        window.restorationClass = AppDelegate.self
        if services.environment.restoresWindows {
            if !window.setFrameUsingName(BrowserWindowController.frameAutosaveName) { window.center() }
            window.setFrameAutosaveName(BrowserWindowController.frameAutosaveName)
        } else {
            window.center()
        }
        window.setAccessibilityIdentifier("window")
        services.windows.add(self)
        installChromeLoop()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// Title, proxy icon and toolbar state follow the active pane; one observation loop reads everything they depend on.
    private func installChromeLoop() {
        chromeLoop = ObservationLoop { [weak self] in
            guard let self, let window else { return }
            let path = context.model.activePane.path
            window.title = FileManager.default.displayName(atPath: path.path)
            window.representedURL = path
            window.invalidateRestorableState()  // the folder changed: AppKit saves the window's state again
            toolbarController.refresh()
        }
    }

    /// Show the window. Under e2e the app is never activated: the window is ordered front without taking focus.
    func present() {
        guard let window else { return }
        if AppServices.shared.environment.isE2E {
            window.orderFront(nil)
        } else {
            showWindow(nil)
            window.makeKeyAndOrderFront(nil)
        }
        (window.contentViewController as? MainSplitViewController)?.focusActivePane()
        toolbarController.refresh()  // the toolbar's items exist now: give them their first enabled / selected state
    }

    // MARK: NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) { AppServices.shared.windows.markFocused(self) }
    func windowDidBecomeMain(_ notification: Notification) { AppServices.shared.windows.markFocused(self) }

    func windowWillClose(_ notification: Notification) {
        chromeLoop?.cancel()
        AppServices.shared.windows.remove(self)
    }
}

/// The browser window. It adds the folder it shows to the state AppKit saves for it (State restoration); `AppDelegate`
/// (`NSWindowRestoration`) opens the window again at that folder after a relaunch.
final class BrowserWindow: NSWindow {
    static let folderKey = "app.superexplorer.folder"
    weak var browser: BrowserWindowController?

    override func encodeRestorableState(with coder: NSCoder) {
        super.encodeRestorableState(with: coder)
        if let path = browser?.context.model.activePane.path.path { coder.encode(path as NSString, forKey: Self.folderKey) }
    }
}
