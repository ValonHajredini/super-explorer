import AppKit
import SuperExplorerCore
import os

/// The mouse's Back / Forward buttons, however the mouse reports them (MS1). One local event monitor — it sees an event before
/// any window does, so no view can swallow it and it works with the pointer over the sidebar, the toolbar, the path bar, the
/// status bar or the preview as well as over the files.
///
/// **What a side button sends depends on who drives the mouse:**
/// - *No driver* (most mice, a Razer, a Logitech without its software): `otherMouseDown` / `otherMouseUp` with button number
///   3 (back) and 4 (forward). We act on the release, like Safari, and take the press too so that no view reacts to it.
/// - *Logi Options+* (its "Back" / "Forward" assignment, the default of an MX Master), *Mac Mouse Fix*, *LinearMouse*,
///   *SensibleSideButtons*: the driver keeps the button for itself and posts a **navigation swipe gesture** instead — an
///   `NSEvent` of type `.swipe`, `deltaX` +1 (left) for Back and −1 (right) for Forward, the very event a three-finger
///   trackpad swipe makes. The app never sees a button 3 / 4 from such a mouse. (This is why the buttons did nothing in
///   build 135: the swipe rule had the sign backwards — Back asked for Forward — and only a pane's own view heard a swipe.)
/// - *A driver set to a keystroke* (⌘[ / ⌘]): the Go menu's key equivalents, nothing to do here.
///
/// **Which pane:** the one under the pointer (with a split view a back-click over the second pane goes Back there and makes
/// it the active one), else the window's active pane. Only browser windows: a press in Settings, Get Info or a sheet is theirs.
///
/// Button numbers other than 3 / 4 are never guessed at (`SwipeNavigation.direction(mouseButton:)`); every extra-button event
/// and swipe is written to the unified log at debug level (`log stream --level debug --predicate 'category == "mouse"'`) and,
/// under e2e, kept in `features.navigation.mouse.log` — a mouse that reports 5 / 6 shows up there.
enum MouseNavigation {
    @MainActor private static var monitor: Any?
    /// Under e2e: what arrived and what was done about it, the last `logLimit` events.
    @MainActor private(set) static var log: [[String: Any]] = []
    private static let logLimit = 60
    private nonisolated static let logger = Logger(subsystem: "app.superexplorer.SuperExplorer", category: "mouse")

    @MainActor
    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.otherMouseDown, .otherMouseUp, .swipe]) { event in
            handle(event) ? nil : event
        }
    }

    /// Returns whether the event was taken (it then reaches no view).
    @MainActor
    static func handle(_ event: NSEvent) -> Bool {
        switch event.type {
        case .otherMouseDown, .otherMouseUp:
            let button = event.buttonNumber
            let isUp = event.type == .otherMouseUp
            guard let direction = SwipeNavigation.direction(mouseButton: button), let target = target(of: event) else {
                note(isUp ? "otherMouseUp" : "otherMouseDown", button: button, action: nil, performed: false, target: nil)
                return false
            }
            // act on the release; the press is taken as well, so nothing under the pointer starts tracking it
            let performed = isUp && go(direction, target)
            note(isUp ? "otherMouseUp" : "otherMouseDown", button: button, action: direction, performed: performed, target: target)
            return true
        case .swipe:
            // a driver's gesture is two events: "began" with no direction, then the one that says left or right
            guard let direction = SwipeNavigation.direction(swipeDeltaX: Double(event.deltaX)), let target = target(of: event) else {
                note("swipe", deltaX: Double(event.deltaX), action: nil, performed: false, target: nil)
                return false
            }
            let performed = go(direction, target)
            note("swipe", deltaX: Double(event.deltaX), action: direction, performed: performed, target: target)
            // one that went nowhere (no history that way) goes on to the views, as before
            return performed
        default:
            return false
        }
    }

    // MARK: where

    struct Target {
        let window: WindowContext
        let paneID: PaneID
        /// Was the pointer over that pane (else it is the window's active pane)?
        let underPointer: Bool
    }

    /// The browser window the event belongs to and the pane it means; nil for any other window.
    @MainActor
    static func target(of event: NSEvent) -> Target? {
        guard let window = window(of: event), let controller = window.windowController as? BrowserWindowController else { return nil }
        let context = controller.context
        let point = event.window === window ? event.locationInWindow : window.convertPoint(fromScreen: screenLocation(of: event))
        if let paneID = pane(under: point, in: context), context.model.pane(paneID) != nil {
            return Target(window: context, paneID: paneID, underPointer: true)
        }
        return Target(window: context, paneID: context.model.activePane.id, underPointer: false)
    }

    /// A gesture event does not always name its window (one built by a driver may carry only a place on screen): then it is
    /// the frontmost of OUR windows at that place — the system sent the event to this app, so no other app's window is meant.
    @MainActor
    private static func window(of event: NSEvent) -> NSWindow? {
        if let window = event.window { return window }
        if event.windowNumber > 0, let window = NSApp.window(withWindowNumber: event.windowNumber) { return window }
        let spot = screenLocation(of: event)
        return NSApp.orderedWindows.first { $0.isVisible && $0.frame.contains(spot) }
    }

    /// Where the event happened on screen (`locationInWindow` is a screen point when the event has no window).
    @MainActor
    private static func screenLocation(of event: NSEvent) -> NSPoint {
        if let window = event.window { return window.convertPoint(toScreen: event.locationInWindow) }
        return event.locationInWindow
    }

    /// The pane under `point` (window coordinates), by the split view's own rule (SP1): what is under the pointer in the whole
    /// window, so the toolbar, the sidebar, the preview pane and the bars — which float over the panes — are not "in" one.
    @MainActor
    static func pane(under point: NSPoint, in context: WindowContext) -> PaneID? {
        guard let grid = context.splitGrid, let frameView = context.window?.contentView?.superview,
            let hit = frameView.hitTest(frameView.convert(point, from: nil)), hit.isDescendant(of: grid)
        else { return nil }
        return grid.paneID(containing: hit)
    }

    // MARK: doing it

    @MainActor
    private static func go(_ direction: SwipeNavigation.Direction, _ target: Target) -> Bool {
        PaneSwipe.go(direction, in: PaneContext(window: target.window, paneID: target.paneID))
    }

    // MARK: the record

    @MainActor
    private static func note(
        _ event: String, button: Int? = nil, deltaX: Double? = nil, action: SwipeNavigation.Direction?, performed: Bool, target: Target?
    ) {
        logger.debug(
            "\(event, privacy: .public) button \(button ?? -1) deltaX \(deltaX ?? 0) → \(action?.rawValue ?? "none", privacy: .public) performed \(performed)")
        guard AppServices.shared.environment.isE2E else { return }
        var entry: [String: Any] = ["event": event, "action": action?.rawValue ?? "none", "performed": performed]
        if let button { entry["button"] = button }
        if let deltaX { entry["deltaX"] = deltaX }
        if let target {
            entry["pane"] = target.paneID.raw
            entry["underPointer"] = target.underPointer
        }
        log.append(entry)
        if log.count > logLimit { log.removeFirst(log.count - logLimit) }
    }

    /// `features.navigation.mouse`: the buttons that mean Back / Forward and what arrived.
    @MainActor
    static var testState: [String: Any] {
        ["backButton": SwipeNavigation.backMouseButton, "forwardButton": SwipeNavigation.forwardMouseButton, "log": log]
    }
}
