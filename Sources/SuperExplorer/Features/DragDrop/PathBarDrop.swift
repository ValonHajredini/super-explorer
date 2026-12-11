import AppKit
import SuperExplorerCore

/// **A path bar that takes drops (D1)** — the `NSPathControlDelegate` for the path bar's `NSPathControl` (N1). Dropping on a crumb moves /
/// copies into that crumb's folder, by the same rules as every other target (`FileDrop`): a crumb that would take nothing (the folder the
/// items are already in, a folder onto itself or onto one of its ancestors' crumbs below it) says no, and a drag resting on a crumb opens
/// that folder in the active pane (spring-loading).
///
/// The bar adopts it in one line, once the control exists, and keeps what it returns (the control's `delegate` is weak):
/// `dropAdapter = PathBarDrop.install(on: control, window: context)`. For a precise end of the countdown the control may also forward
/// `draggingExited(_:)` to `dropAdapter?.draggingExited()` — an `NSPathControlDelegate` hears of no exit, so without it the countdown is
/// cancelled when the drag stops being updated over the bar and the pointer is not on that crumb any more (`stillOver`).
@MainActor
final class PathBarDrop: NSObject, NSPathControlDelegate {
    private weak var control: NSPathControl?
    private let window: WindowContext
    /// When the control last asked about a drag (an `NSPathControlDelegate` is told nothing when the drag leaves).
    private var lastAsked = Date.distantPast
    private var springFolder: URL?
    private var timer: Timer?

    /// How long after the last question a drag still counts as over the bar (AppKit asks again every ~0.1 s while it rests there).
    private static let stillOver: TimeInterval = 0.6

    private init(control: NSPathControl, window: WindowContext) {
        self.control = control
        self.window = window
    }

    @discardableResult
    static func install(on control: NSPathControl, window: WindowContext) -> PathBarDrop {
        let drop = PathBarDrop(control: control, window: window)
        control.delegate = drop
        return drop
    }

    /// The folder of the crumb under a dragging location (window coordinates); nil between crumbs.
    func folder(at info: NSDraggingInfo) -> URL? {
        guard let control, let cell = control.cell as? NSPathCell else { return nil }
        let point = control.convert(info.draggingLocation, from: nil)
        return cell.pathComponentCell(at: point, withFrame: control.bounds, in: control)?.url
    }

    // MARK: NSPathControlDelegate

    func pathControl(_ pathControl: NSPathControl, validateDrop info: NSDraggingInfo) -> NSDragOperation {
        lastAsked = Date()
        guard let folder = folder(at: info) else {
            cancelSpring()
            return []
        }
        let decision = FileDrop.shared.decide(info, into: folder)
        guard case .accept = decision else {
            cancelSpring()
            return []
        }
        startSpring(folder, info: info)
        return FileDrop.shared.operation(for: decision)
    }

    func pathControl(_ pathControl: NSPathControl, acceptDrop info: NSDraggingInfo) -> Bool {
        cancelSpring()
        guard let folder = folder(at: info) else { return false }
        return FileDrop.shared.perform(FileDrop.shared.decide(info, into: folder), into: folder, in: window)
    }

    /// The drag left the bar (the control forwards its `draggingExited`).
    func draggingExited() { cancelSpring() }

    // MARK: spring-loading

    private func startSpring(_ folder: URL, info: NSDraggingInfo) {
        guard springFolder != folder else { return }
        cancelSpring()
        guard SpringLoading.isEnabled, FileDrop.shared.canSpring(info, into: folder) else { return }
        springFolder = folder
        // a drag runs the run loop in its tracking mode: a timer in the default mode would never fire until the drop
        let timer = Timer(timeInterval: SpringLoading.delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func fire() {
        defer { cancelSpring() }
        guard let folder = springFolder, stillOver(folder) else { return }
        FileDrop.shared.springOpened(folder)
        window.model.navigate(window.model.activePane.id, to: folder)
    }

    /// Does the drag still rest on `folder`'s crumb? AppKit asks again while it rests there (`lastAsked`); should it not (a delay longer
    /// than `stillOver`), the pointer says: the button still down, over this window, on that crumb.
    private func stillOver(_ folder: URL) -> Bool {
        if Date().timeIntervalSince(lastAsked) < Self.stillOver { return true }
        guard let control, let window = control.window, let cell = control.cell as? NSPathCell, NSEvent.pressedMouseButtons & 1 != 0 else {
            return false
        }
        let screen = NSEvent.mouseLocation
        guard NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0) == window.windowNumber else { return false }
        let point = control.convert(window.convertPoint(fromScreen: screen), from: nil)
        return cell.pathComponentCell(at: point, withFrame: control.bounds, in: control)?.url == folder
    }

    private func cancelSpring() {
        timer?.invalidate()
        timer = nil
        springFolder = nil
    }
}
