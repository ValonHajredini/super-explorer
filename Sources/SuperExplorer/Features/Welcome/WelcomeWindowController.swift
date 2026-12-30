import AppKit
import SuperExplorerCore
import SwiftUI

/// The Welcome window (ON1): a real titled window with a transparent title bar — no minimise or zoom, not resizable, not in the session, never
/// a tab — one per app, the same size on every step. Centred over the first browser window and in front of it; not modal.
@MainActor
final class WelcomeWindowController: NSWindowController, NSWindowDelegate, CloseableAuxiliaryWindow {
    static let shared = WelcomeWindowController()
    static let size = NSSize(width: 680, height: 620)
    /// Why the walks are held while the first-run window is open.
    static let holdReason = "welcome"
    /// Posted (main thread) when the window has closed: Getting Started opens its list after it.
    static let didClose = Notification.Name("SuperExplorer.Welcome.didClose")

    private let flow = WelcomeFlow.shared
    private(set) var isHoldingWalks = false

    private init() {
        let window = WelcomeWindow(
            contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = String(localized: "Welcome to Super Explorer")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenNone]
        window.setAccessibilityIdentifier("welcome-window")
        let hosting = NSHostingView(rootView: WelcomeRootView())
        hosting.sizingOptions = []
        window.contentView = hosting
        window.setContentSize(Self.size)
        super.init(window: window)
        window.delegate = self
        flow.close = { [weak self] in self?.window?.close() }
        (window as? WelcomeWindow)?.flow = flow
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    var isOpen: Bool { window?.isVisible == true }

    /// Show it (again): at the first step, centred over the first browser window. Opened by the first-run rule it holds the folder walks and
    /// writes the record that says "shown".
    func show(firstRun: Bool) {
        guard let window else { return }
        if isOpen {
            window.makeKeyAndOrderFront(nil)
            return
        }
        flow.begin(firstRun: firstRun)
        if firstRun {
            holdWalks()
            WelcomeStore.shared.recordFirstRunShown()
        }
        center(window)
        showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        if firstRun { guardKey(until: Date().addingTimeInterval(2)) }
    }

    /// While the guard is up (the first seconds of a first launch) a browser window that becomes key, or the end of the Welcome window's own
    /// key status, is answered by asking for the keyboard back. Ends for good at the deadline, at the first mouse-down or key-down of the
    /// user in any of our windows, when a menu opens, when the app resigns active, or when the window closes.
    private var keyRule = WelcomeKeyGuard(until: .distantPast)
    /// The guard is up (for the tests: the first seconds of a first launch, before any click or key of the user's).
    var isGuardingKey: Bool { keyRule.isUp }
    var keyReclaims: Int { keyRule.reclaims }
    private var guardTokens: [NSObjectProtocol] = []
    private var guardMonitor: Any?

    /// A real first launch is busy for a moment (the app activates, the first browser window is made key): for the first seconds a browser
    /// window that becomes key is made to give the keyboard back, so Return works at once and Continue is blue. It stops at the first real
    /// click or key press of the user's (anywhere in the app), when a menu opens and when the app is not the active one; after that nothing
    /// is taken from them, and the window never comes forward on its own.
    private func guardKey(until deadline: Date) {
        endGuard()
        keyRule = WelcomeKeyGuard(until: deadline)
        let center = NotificationCenter.default
        guardTokens.append(
            center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
                let other = note.object as? NSWindow
                MainActor.assumeIsolated {
                    guard let self, let window = self.window, let other, other !== window, other.windowController is BrowserWindowController
                    else { return }
                    self.reclaim(window)
                }
            })
        // the user took over: a click or a key in any window of the app, a menu, or another app coming forward
        guardMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.endGuard(userActed: true) }
            return event
        }
        guardTokens.append(
            center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.keyRule.appResignedActive()
                    self?.endGuard(userActed: true)
                }
            })
        guardTokens.append(
            center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.endGuard(userActed: true) }
            })
        // the app may only become active a moment later: then it is this window that comes forward
        NSApp.activate()
        let delay = max(0, deadline.timeIntervalSinceNow)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay + 0.05))
            if self?.keyRule.deadline == deadline { self?.endGuard() }
        }
    }

    /// `userActed`: the user's own click, key or menu (not the guard's own end: closing, the deadline, leaving the app).
    private func endGuard(userActed: Bool = false) {
        if userActed { keyRule.userActed() } else { keyRule.end() }
        guardTokens.forEach { NotificationCenter.default.removeObserver($0) }
        guardTokens = []
        if let guardMonitor { NSEvent.removeMonitor(guardMonitor) }
        guardMonitor = nil
    }

    /// Ask for the keyboard back, only while the guard is up and this app is the active one (checked again when it runs).
    private func reclaim(_ window: NSWindow) {
        guard window.isVisible, keyRule.mayReclaim(now: Date(), appIsActive: NSApp.isActive) else { return }
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, window.isVisible, self.keyRule.stillAllowed(now: Date(), appIsActive: NSApp.isActive) else { return }
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Nothing walks the home folder while the first-run window is open. Taken at launch, before the first window asks for a size, and
    /// let go when the window closes.
    func holdWalks() {
        guard !isHoldingWalks else { return }
        FolderSizeWalkGate.shared.hold(reason: Self.holdReason)
        FolderIcons.shared.setHoldsPrivacyGuarded(true, home: AppServices.shared.environment.home)
        isHoldingWalks = true
    }

    func releaseWalks() {
        guard isHoldingWalks else { return }
        isHoldingWalks = false
        FolderSizeWalkGate.shared.release(reason: Self.holdReason)
        FolderIcons.shared.setHoldsPrivacyGuarded(false, home: AppServices.shared.environment.home)
    }

    /// Over the first browser window (the one in front); on the main screen when there is none.
    private func center(_ window: NSWindow) {
        let anchor = AppServices.shared.windows.focused?.window ?? AppServices.shared.windows.controllers.first?.window
        guard let frame = anchor?.frame, anchor?.isVisible == true else {
            window.center()
            return
        }
        var origin = NSPoint(x: frame.midX - Self.size.width / 2, y: frame.midY - window.frame.height / 2)
        // never off the display it is on
        if let visible = (anchor?.screen ?? NSScreen.main)?.visibleFrame {
            origin.x = min(max(origin.x, visible.minX), visible.maxX - window.frame.width)
            origin.y = min(max(origin.y, visible.minY), visible.maxY - window.frame.height)
        }
        window.setFrameOrigin(origin)
    }

    /// During the first seconds of a first launch the window gives up the keyboard only because AppKit does at its first event (a launch in the
    /// background ends every window's key status there): ask for it back, while the guard is up.
    func windowDidResignKey(_ notification: Notification) {
        guard let window else { return }
        reclaim(window)
    }

    func windowWillClose(_ notification: Notification) {
        endGuard()
        flow.windowClosed()
        // the question about Finder's favorites comes next: macOS's own questions wait until that is answered too
        if !FinderImport.shared.followsWelcome { releaseWalks() }
        NotificationCenter.default.post(name: Self.didClose, object: self)
    }
}

/// Return continues (the default button), Esc and ⌘W close, ← and → step.
private final class WelcomeWindow: NSWindow {
    weak var flow: WelcomeFlow?

    override var canBecomeKey: Bool { true }

    override func cancelOperation(_ sender: Any?) { performClose(nil) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, event.modifierFlags.intersection(KeyChord.relevantModifiers) == .command,
            event.charactersIgnoringModifiers?.lowercased() == "w"
        {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.modifierFlags.intersection(KeyChord.relevantModifiers).isEmpty, !event.isARepeat {
            switch event.keyCode {
            case 123: flow?.back(); return  // ←
            case 124: flow?.next(); return  // →
            case 53: performClose(nil); return  // Esc
            default: break
            }
        }
        super.sendEvent(event)
    }
}
