import AppKit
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

    private var keyGuard: NSObjectProtocol?
    private(set) var keyReclaims = 0
    private var keyDeadline = Date.distantPast

    /// A real first launch is busy for a moment (the app activates, the first browser window is made key): for the first seconds a browser
    /// window that becomes key is made to give the keyboard back, so Return works at once and Continue is blue. After that — or after any
    /// click of the user's — nothing is taken from them.
    private func guardKey(until deadline: Date) {
        keyDeadline = deadline
        if let keyGuard { NotificationCenter.default.removeObserver(keyGuard) }
        keyGuard = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            let other = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, let window = self.window, window.isVisible, Date() < deadline,
                    let other, other !== window, other.windowController is BrowserWindowController
                else { return }
                self.keyReclaims += 1
                DispatchQueue.main.async { window.makeKeyAndOrderFront(nil) }
            }
        }
        // the app may only become active a moment later: then it is this window that comes forward
        NSApp.activate()
    }

    /// Nothing walks the home folder while the first-run window is open. Taken at launch, before the first window asks for a size, and
    /// let go when the window closes.
    func holdWalks() {
        guard !isHoldingWalks else { return }
        FolderSizeWalkGate.shared.hold(reason: Self.holdReason)
        isHoldingWalks = true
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
    /// background ends every window's key status there): ask for it back. Not after that, and not more than a few times.
    func windowDidResignKey(_ notification: Notification) {
        guard keyGuard != nil, Date() < keyDeadline, keyReclaims < 6, let window, window.isVisible else { return }
        keyReclaims += 1
        DispatchQueue.main.async { window.makeKeyAndOrderFront(nil) }
    }

    func windowWillClose(_ notification: Notification) {
        if let keyGuard {
            NotificationCenter.default.removeObserver(keyGuard)
            self.keyGuard = nil
        }
        flow.windowClosed()
        if isHoldingWalks {
            isHoldingWalks = false
            FolderSizeWalkGate.shared.release(reason: Self.holdReason)
        }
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
