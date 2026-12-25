import AppKit
import SuperExplorerCore

/// X10b — the window that took Finder's place keeps the focus.
///
/// The takeover asks for the activation at once (it is granted only while Finder is still in front), so it usually goes through
/// BEFORE the new window exists — measured on the installed build: Super Explorer in front 30 ms after Finder's window showed, our window
/// 270 ms later. With "When switching to an application, switch to a Space with open windows for the application" (macOS's default),
/// macOS then switches a display to the Space of the window that was key, and when that slide ends AppKit makes that OLD window key
/// again (measured: 180 ms after the taken window had become key): the taken window on the other display was left inactive, and on one
/// display the old window could come in front of it.
///
/// So for a moment after the takeover (`window`) the taken window is given the focus back whenever it loses it to something that is
/// not the user: it resigns key while the event being handled is no click and no key press (AppKit's own re-keying after a Space
/// switch or an activation), or the app becomes active / the active Space changes while it is not key. A window the user clicks, or
/// picks with the keyboard, is never taken back. Under e2e the app is never active, so this never acts there.
@MainActor
final class TakeoverFocus {
    /// The one in effect (a newer takeover replaces it).
    private static var current: TakeoverFocus?

    /// How long after the takeover a lost focus is still the takeover's business.
    static let window: TimeInterval = 2

    /// Keep `window` (just opened in Finder's window's place, or brought forward because it shows that folder) key while the
    /// activation and any Space switch it causes settle.
    static func keep(_ window: NSWindow) {
        guard !AppServices.shared.environment.isE2E else { return }   // e2e: never active, and a fake Finder; never acts there
        current?.stop()
        current = TakeoverFocus(window: window)
    }

    private weak var target: NSWindow?
    private let deadline: Date
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    /// When this app last got to a click or a key press of the user's: a busy main thread handles it well after it was made.
    private var lastHandled: TimeInterval?
    private var monitor: Any?

    private init(window: NSWindow) {
        target = window
        deadline = Date().addingTimeInterval(Self.window)
        // `queue: nil`: the block runs while the notification is posted, so `NSApp.currentEvent` is still the event that caused it
        let center = NotificationCenter.default
        observe(center, NSWindow.didResignKeyNotification, object: window) { [weak self] in
            guard let self else { return }
            isUserChoice(NSApp.currentEvent) ? stop() : refocusSoon()
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.lastHandled = ProcessInfo.processInfo.systemUptime }
            return event
        }
        observe(center, NSApplication.didBecomeActiveNotification, object: nil) { [weak self] in self?.refocusSoon() }
        observe(NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification, object: nil) { [weak self] in
            self?.refocusSoon()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.window) { [weak self] in self?.stop() }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name, object: AnyObject?, _ action: @escaping @MainActor () -> Void) {
        let token = center.addObserver(forName: name, object: object, queue: nil) { _ in
            MainActor.assumeIsolated { action() }
        }
        observers.append((center, token))
    }

    /// A click or a key press: the user picked another window (or ⌘` cycled to it, or chose it in the Window menu: the action then runs
    /// on the mouse-up) — theirs to keep. `NSApp.currentEvent` stays the last event AppKit handled when a notification is posted from
    /// outside the event loop (a Space switch), so an old click or key press does not count: it has to be made, or got to, a moment ago.
    private func isUserChoice(_ event: NSEvent?) -> Bool {
        guard let event, [.leftMouseDown, .rightMouseDown, .otherMouseDown, .leftMouseUp, .rightMouseUp, .otherMouseUp, .keyDown].contains(event.type)
        else { return false }
        return FocusGuardRules.isUsersDoing(madeAt: event.timestamp, handledAt: lastHandled, now: ProcessInfo.processInfo.systemUptime)
    }

    /// Next turn of the run loop: AppKit finishes handing the key window over first.
    private func refocusSoon() {
        DispatchQueue.main.async { [weak self] in self?.refocus() }
    }

    private func refocus() {
        guard Date() < deadline, NSApp.isActive, let target, target.isVisible, !target.isMiniaturized, !target.isKeyWindow else { return }
        // a sheet, an alert, a modal loop, Settings, a Quick Look panel: not another browser window, and the user's (or the app's)
        // own business — the guard only wins the focus back from an older browser window
        guard NSApp.modalWindow == nil, target.attachedSheet == nil else { return }
        if let key = NSApp.keyWindow, !(key.windowController is BrowserWindowController) { return }
        target.makeKeyAndOrderFront(nil)
        FinderTakeover.trace("the taken window had lost the focus to another of ours: made key again")
    }

    private func stop() {
        for (center, token) in observers { center.removeObserver(token) }
        observers = []
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if Self.current === self { Self.current = nil }
    }
}
