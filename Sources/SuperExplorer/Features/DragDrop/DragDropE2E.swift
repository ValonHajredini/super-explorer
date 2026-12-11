import AppKit
import SuperExplorerCore

/// **e2e only** (`SE_E2E=1`): performs a drag onto a pane's list or grid without a real mouse. A test cannot start a native drag session
/// (the window server drives that), so this hands the real destination — the `NSTableView` / `NSCollectionView` itself — what AppKit hands
/// it during a drag, in the same order: `draggingEntered:`, `draggingUpdated:` (which run its own hit-testing, its own `validateDrop`
/// call on our data source and its own highlight), then `prepareForDragOperation:`, `performDragOperation:` (our `acceptDrop`) and
/// `concludeDragOperation:` — or `draggingExited:`. Spring-loading is the calls AppKit makes when its countdown runs out
/// (`springLoadingEntered:`, `…HighlightChanged:`, `…Activated:`).
///
/// Driven through the command `dragdrop.e2e-drop`, which reads its job from `<SE_USER_DATA>/e2e-drop.json`:
///
/// ```json
/// { "urls": ["/path/a.txt"],            // what is dragged (file URLs on the drag pasteboard)
///   "target": {"entry": "/path/Beta"},   // the entry under the pointer — or {"background": true}, or {"point": [x, y]}
///   "source": "own" | "foreign",         // own = the pane's own list started it (Finder / Mail = foreign); default own
///   "modifiers": ["opt"],                // ⌥ ⌘ ⌃ narrow the mask the way the system does; also what the sidebar reads
///   "phase": "drop" | "hover" | "exit",  // hover keeps the highlight so a screenshot can show it; exit lets it go
///   "spring": "blink" | "open",          // with hover: the spring-loading blink / the activation after the countdown
///   "pane": "<pane id>" }
/// ```
///
/// `point` (window coordinates, top-left, like the driver's) drops through whatever view is there — the sidebar's rows, a crumb, a tab —
/// found the way AppKit finds a drop destination: the deepest view under the point, then up to the first that registered for dragged types.
/// The outcome is `features.dragdrop.e2e` in the driver's state. It is not a second drag helper: moving the mouse with the button down is the
/// driver's `drag`; this stands in for the DROP of a native drag session (D1 owns the code it calls — `FileDrop`).
@MainActor
enum DragDropE2E {
    struct Job: Decodable {
        struct Target: Decodable {
            var entry: String?
            var background: Bool?
            var point: [Double]?
        }
        var urls: [String]
        var target: Target
        var source: String?
        var modifiers: [String]?
        var phase: String?
        var spring: String?
        var pane: String?
    }

    private(set) static var lastOutcome: [String: Any] = [:]

    // MARK: a stand-in path bar
    // The path bar (N1) is not part of this branch: this hosts a stock `NSPathControl` at the bottom of the window, adopting `PathBarDrop`
    // the one-line way N1's bar does, so the adapter is proved against the real control. `pathControlState` says where its crumbs are.
    private static var hosted: (control: HostedPathControl, adapter: PathBarDrop)?

    /// The stand-in for N1's `PathBarControl`: a stock control that forwards `draggingExited` to the adapter, as the adapter's doc says.
    private final class HostedPathControl: NSPathControl {
        var adapter: PathBarDrop?
        override func draggingExited(_ sender: NSDraggingInfo?) {
            super.draggingExited(sender)
            adapter?.draggingExited()
        }
    }

    static func hostPathControl(in context: WindowContext) {
        hosted?.control.removeFromSuperview()
        guard let content = context.window?.contentView else { return }
        let control = HostedPathControl(frame: NSRect(x: 0, y: 60, width: 560, height: 26))
        control.pathStyle = .standard
        control.isEditable = false
        control.controlSize = .small
        control.url = context.model.activePane.path
        control.setAccessibilityIdentifier("e2e.pathcontrol")
        content.addSubview(control, positioned: .above, relativeTo: nil)
        let adapter = PathBarDrop.install(on: control, window: context)
        control.adapter = adapter
        hosted = (control, adapter)
    }

    /// Where each crumb of the hosted control is, in window coordinates with the origin at the top-left (the driver's).
    static var pathControlState: [String: Any] {
        guard let (control, adapter) = hosted, let window = control.window, let cell = control.cell as? NSPathCell else { return [:] }
        var crumbs: [[String: Any]] = []
        for component in cell.pathComponentCells {
            let frame = cell.rect(of: component, withFrame: control.bounds, in: control)
            let inWindow = control.convert(frame, to: nil)
            crumbs.append([
                "path": component.url?.path ?? "", "x": inWindow.midX, "y": window.frame.height - inWindow.midY,
            ])
        }
        _ = adapter
        return ["crumbs": crumbs, "registered": control.registeredDraggedTypes.map(\.rawValue), "highlighted": control.needsDisplay]
    }
    /// The drag a `hover` left in flight (so `exit` / `drop` can finish the same drag).
    private static var held: Held?
    private static var sequence = 1000

    private struct Held {
        let info: E2EDraggingInfo
        let view: NSView
        let surface: any DropSurface
    }

    static func run(in context: WindowContext) {
        let file = AppServices.shared.environment.userData.appendingPathComponent("e2e-drop.json")
        guard let data = try? Data(contentsOf: file), let job = try? JSONDecoder().decode(Job.self, from: data) else {
            lastOutcome = ["error": "no job"]
            return
        }
        lastOutcome = perform(job, in: context)
    }

    private static func perform(_ job: Job, in context: WindowContext) -> [String: Any] {
        let phase = job.phase ?? "drop"
        if phase == "exit" {
            guard let held else { return ["error": "no drag in flight"] }
            held.view.draggingExited(held.info)
            held.info.finish()
            Self.held = nil
            return ["phase": "exit", "surface": held.surface.dropState]
        }

        let info: E2EDraggingInfo
        let view: NSView
        let surface: any DropSurface
        if phase == "drop", let held {
            // the drag a hover left in flight is let go — where the job says, if it names a place (the pointer moved there: a folder that
            // sprang open shows other rows now), else where it rests
            (info, view, surface) = (held.info, held.view, held.surface)
            if let entry = job.target.entry {
                guard let point = surface.dragLocation(forEntry: PathUtil.url(entry)) else { return ["error": "the target is not on screen"] }
                info.location = point
            } else if job.target.background == true {
                guard let point = surface.dragLocationOfBackground() else { return ["error": "the target is not on screen"] }
                info.location = point
            }
        } else {
            guard let window = context.window else { return ["error": "no window"] }
            let point: NSPoint?
            if let xy = job.target.point, xy.count == 2 {
                let at = NSPoint(x: xy[0], y: window.frame.height - xy[1])
                guard let destination = destination(at: at, in: window) else { return ["error": "no drop destination at \(xy)"] }
                view = destination
                surface = PointSurface(paneID: context.model.activePane.id, view: destination)
                point = at
            } else {
                let pane = job.pane.flatMap { raw in context.model.state.tabs.flatMap(\.panes).first { $0.id.raw == raw }?.id } ?? context.model.activePane.id
                guard let found = DropSurfaces.shared.surface(for: pane) else { return ["error": "no drop surface for the pane"] }
                surface = found
                view = found.dropView
                point = job.target.entry.map { PathUtil.url($0) }.flatMap { found.dragLocation(forEntry: $0) } ?? (job.target.entry == nil ? found.dragLocationOfBackground() : nil)
            }
            guard let point else { return ["error": "the target is not on screen"] }

            let urls = job.urls.map { PathUtil.url($0) }
            let board = NSPasteboard(name: NSPasteboard.Name("com.superexplorer.e2e-drop"))
            board.clearContents()
            board.writeObjects(urls.map { $0 as NSURL })
            let own = (job.source ?? "own") == "own"
            FileDrop.shared.modifierOverride = flags(job.modifiers ?? [])
            FileDrop.shared.dragPasteboardOverride = board
            if own { FileDrop.shared.dragBegan(urls) }
            sequence += 1
            info = E2EDraggingInfo(
                pasteboard: board, window: window, source: own ? view : nil, location: point, sequence: sequence,
                mask: mask(own: own, modifiers: job.modifiers ?? []))
        }

        var outcome: [String: Any] = [
            "phase": phase, "destination": String(describing: type(of: view)), "types": view.registeredDraggedTypes.map(\.rawValue),
        ]
        if phase == "drop", held != nil {
            // AppKit keeps asking while a drag rests (periodic `draggingUpdated:`), so the answer the drop goes by is today's — the folder
            // under the pointer may have sprung open, been deleted or filled up since the hover
            let updated = view.draggingUpdated(info)
            outcome["updated"] = updated.rawValue
            FileDrop.shared.lastE2EAnswer = updated
            outcome["operation"] = FileDrop.name(updated)
        } else {
            let entered = view.draggingEntered(info)
            let updated = view.draggingUpdated(info)
            outcome["entered"] = entered.rawValue
            outcome["updated"] = updated.rawValue
            FileDrop.shared.lastE2EAnswer = updated
            outcome["operation"] = FileDrop.name(updated)
            if let spring = job.spring, let destination = view as? NSSpringLoadingDestination {
                let options = destination.springLoadingUpdated?(info) ?? []
                outcome["springOptions"] = options.rawValue
                if options.contains(.enabled) {
                    info.springLoadingHighlight = .standard
                    destination.springLoadingHighlightChanged(info)
                    if spring == "blink" {
                        info.springLoadingHighlight = .emphasized
                        destination.springLoadingHighlightChanged(info)
                    } else {
                        destination.springLoadingActivated(true, draggingInfo: info)
                        info.springLoadingHighlight = .none
                        destination.springLoadingHighlightChanged(info)
                    }
                }
            }
        }
        switch phase {
        case "hover":
            held = Held(info: info, view: view, surface: surface)
        case "drop":
            held = nil
            // AppKit sends the drop only if the destination's last answer was an operation; a refused one just ends (nothing slides in)
            let lastAnswer = (outcome["updated"] as? UInt).map { NSDragOperation(rawValue: $0) } ?? FileDrop.shared.lastE2EAnswer
            if lastAnswer.isEmpty {
                view.draggingExited(info)
                outcome["performed"] = false
            } else {
                let ready = view.prepareForDragOperation(info)
                let performed = ready && view.performDragOperation(info)
                view.concludeDragOperation(info)
                outcome["performed"] = performed
            }
            info.finish()
        default:
            view.draggingExited(info)
            info.finish()
        }
        outcome["surface"] = surface.dropState
        return outcome
    }

    /// The view AppKit would send a drag at `point` to: the smallest view under it that registered for dragged types (a SwiftUI row that
    /// takes drops is its own destination; hit-testing alone would walk past it, SwiftUI hosting views let most points through).
    private static func destination(at point: NSPoint, in window: NSWindow) -> NSView? {
        guard let root = window.contentView?.superview else { return nil }
        var best: (view: NSView, area: CGFloat)?
        func visit(_ view: NSView) {
            guard !view.isHidden else { return }
            if !view.registeredDraggedTypes.isEmpty {
                let frame = view.convert(view.bounds, to: nil)
                if frame.contains(point), best == nil || frame.width * frame.height < best!.area {
                    best = (view, frame.width * frame.height)
                }
            }
            for sub in view.subviews { visit(sub) }
        }
        visit(root)
        return best?.view
    }

    /// The surface of a drop made at a point: no own state, the view that took it.
    private final class PointSurface: DropSurface {
        let paneID: PaneID
        let dropView: NSView
        init(paneID: PaneID, view: NSView) { (self.paneID, dropView) = (paneID, view) }
        func dragLocation(forEntry url: URL) -> NSPoint? { nil }
        func dragLocationOfBackground() -> NSPoint? { nil }
        var dropState: [String: Any] { ["kind": "point", "view": String(describing: type(of: dropView))] }
    }

    /// The mask a destination sees: what the source offers, narrowed as the system narrows it while a key is down.
    private static func mask(own: Bool, modifiers: [String]) -> NSDragOperation {
        let base = own ? FileDrop.localMask : [.copy, .move, .link, .generic]
        var narrowed: NSDragOperation = base
        if modifiers.contains("opt") { narrowed = .copy } else if modifiers.contains("cmd") { narrowed = .generic } else if modifiers.contains("ctrl") { narrowed = .link }
        return narrowed.isDisjoint(with: base) ? base : narrowed
    }

    static func flags(_ names: [String]) -> NSEvent.ModifierFlags? {
        var flags: NSEvent.ModifierFlags = []
        for name in names {
            switch name {
            case "opt", "option", "alt": flags.insert(.option)
            case "cmd", "command": flags.insert(.command)
            case "ctrl", "control": flags.insert(.control)
            case "shift": flags.insert(.shift)
            default: break
            }
        }
        return flags.isEmpty ? nil : flags
    }
}

/// The `NSDraggingInfo` a destination sees during a drag, made up (only AppKit makes real ones).
final class E2EDraggingInfo: NSObject, NSDraggingInfo {
    let pasteboard: NSPasteboard
    let window: NSWindow
    let source: Any?
    var location: NSPoint
    let sequence: Int
    let mask: NSDragOperation

    init(pasteboard: NSPasteboard, window: NSWindow, source: Any?, location: NSPoint, sequence: Int, mask: NSDragOperation) {
        self.pasteboard = pasteboard
        self.window = window
        self.source = source
        self.location = location
        self.sequence = sequence
        self.mask = mask
    }

    /// Let go (dropped or left): a countdown that is still running must not open anything for it (`ColumnDragDrop`).
    private(set) var isFinished = false

    /// The drag is over: the e2e drag pasteboard is emptied and the modifier keys are the real ones again.
    @MainActor func finish() {
        isFinished = true
        FileDrop.shared.modifierOverride = nil
        FileDrop.shared.dragPasteboardOverride = nil
        if source != nil { FileDrop.shared.dragEnded(operation: [], in: nil) }
    }

    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { mask }
    var draggingLocation: NSPoint { location }
    var draggedImageLocation: NSPoint { location }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { source }
    var draggingSequenceNumber: Int { sequence }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight = .none
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {
        // the items on the pasteboard, one dragging item each, as AppKit hands them to a destination that reads them one by one
        let found = (pasteboard.readObjects(forClasses: classArray, options: searchOptions) ?? []).compactMap { $0 as? NSPasteboardWriting }
        var stop = ObjCBool(false)
        for (index, object) in found.enumerated() {
            block(NSDraggingItem(pasteboardWriter: object), index, &stop)
            if stop.boolValue { break }
        }
    }
    func resetSpringLoading() {}
}
