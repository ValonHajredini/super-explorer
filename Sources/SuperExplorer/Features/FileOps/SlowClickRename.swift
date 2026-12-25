import AppKit
import SuperExplorerCore

/// A view that can say which entry's NAME is under a point (window coordinates). The slow-click rename asks the view under the
/// mouse; the list conforms (`ListTableView`), the icon view adds the same for its tiles. Returns `nil` for the icon, the other
/// columns and empty space — only a click on the name text can start a rename.
protocol EntryNameHitTesting: AnyObject {
    func entryNameURL(atWindowPoint point: NSPoint) -> URL?
}

/// Finder's slow click: click an item that is already the ONLY selected one, on its name, and wait out the double-click interval
/// without clicking again, dragging or typing — the name becomes editable. A second click in time is an open (double-click) and
/// cancels it. One local event monitor for the whole app; the decision "should this click arm?" is `RenameArming` (Core).
@MainActor
final class SlowClickRename {
    static let shared = SlowClickRename()

    private var monitor: Any?
    private var pending: DispatchWorkItem?
    private var downPoint: NSPoint = .zero

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged, .keyDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
    }

    private func cancel() {
        pending?.cancel()
        pending = nil
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown: mouseDown(event)
        case .leftMouseUp:
            if pending != nil, hypot(event.locationInWindow.x - downPoint.x, event.locationInWindow.y - downPoint.y) > 4 { cancel() }
        default: cancel()  // a drag, a key, a right-click: not a slow click any more
        }
    }

    private func mouseDown(_ event: NSEvent) {
        cancel()
        guard let window = event.window, let controller = window.windowController as? BrowserWindowController else { return }
        let ctx = controller.context.commandContext()
        guard let url = nameURL(under: event, in: window) else { return }
        let modifiers = !event.modifierFlags.intersection([.command, .shift, .option, .control]).isEmpty
        guard
            RenameArming.shouldArm(
                selectedBeforeClick: ctx.pane.selection, clicked: url, clickCount: event.clickCount, hasModifiers: modifiers,
                filesHadTheKeyboard: Self.filesHaveTheKeyboard(ctx))
        else { return }
        downPoint = event.locationInWindow
        let paneID = ctx.paneID
        let work = DispatchWorkItem { [weak self, weak controller] in
            MainActor.assumeIsolated {
                guard let self, let controller else { return }
                self.pending = nil
                let ctx = controller.context.commandContext(paneID: paneID)
                // still the one selected item, and the user still in these files: a key can have taken them to the terminal, the other pane or
                // the search field meanwhile, and the name would take the keyboard away from there (X28; `KeyRouter` takes such keys before
                // the monitor hears of them)
                guard Self.filesHaveTheKeyboard(ctx), ctx.pane.selection == [url.fileNormalized] else { return }
                controller.context.beginRename(url, in: paneID)
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval + 0.1, execute: work)
    }

    /// The files of this pane are what the user is in: it is the active one and has the keyboard, in the key window (an e2e app's windows
    /// need not be key), and nothing is being typed.
    private static func filesHaveTheKeyboard(_ ctx: CommandContext) -> Bool {
        ctx.paneID == ctx.model.activeTab.activePaneID && ctx.keyboardIsInPane && !ctx.isEditingText
            && (ctx.window.window?.isKeyWindow == true || AppServices.shared.environment.isE2E)
    }

    private func nameURL(under event: NSEvent, in window: NSWindow) -> URL? {
        var view = window.contentView?.superview?.hitTest(event.locationInWindow)
        while let v = view {
            if let hit = v as? EntryNameHitTesting { return hit.entryNameURL(atWindowPoint: event.locationInWindow) }
            view = v.superview
        }
        return nil
    }
}

extension ListTableView: EntryNameHitTesting {
    func entryNameURL(atWindowPoint point: NSPoint) -> URL? {
        let local = convert(point, from: nil)
        let row = row(at: local)
        guard row >= 0, let rowView = rowView(atRow: row, makeIfNecessary: false) as? EntryRowView, let url = rowView.entryURL else { return nil }
        let nameColumn = tableColumns.firstIndex { $0.identifier.rawValue == "name" } ?? 0
        guard column(at: local) == nameColumn, let cell = view(atColumn: nameColumn, row: row, makeIfNecessary: false) as? NSTableCellView,
            let field = cell.textField
        else { return nil }
        // only the text itself, not the empty rest of the cell (Finder: that selects, it never renames)
        let textWidth = min(field.attributedStringValue.size().width + 4, field.bounds.width)
        let textFrame = NSRect(x: 0, y: 0, width: textWidth, height: field.bounds.height)
        let inField = field.convert(point, from: nil)
        return textFrame.contains(inField) ? url : nil
    }
}
