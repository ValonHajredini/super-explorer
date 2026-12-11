import AppKit
import ObjectiveC
import SuperExplorerCore

/// **e2e only** (`SE_E2E=1`): performs a drag-and-drop on the sidebar's real outline view without a real mouse. A test cannot
/// start a native drag session, so this hands the outline view's own data source — SwiftUI's, the code a real drop runs —
/// the very calls AppKit makes during a drag: `validateDrop` while hovering at a position, then `acceptDrop`. What it proves
/// is that the sidebar's `onInsert` / `onMove` wiring accepts a drop and reaches the section's handler; where a drop lands
/// is decided by the proposed item + child index the test names (what the insertion line would show).
///
/// Driven through the command `sidebar.e2e-drag`, which reads its job from `<SE_USER_DATA>/e2e-sidebar-drag.json`:
/// `{"section": "favorites", "index": 2, "urls": ["/path/a", …]}` (files dragged in from outside, as from Finder), or
/// `{"section": "favorites", "index": 3, "move": [0]}` (rows `move` of that section dragged to `index`, as in an own reorder); add
/// `"onRow": 2` to hover ON that row of the section instead of between rows (a folder dropped onto a folder, D1's case).
/// The outcome is `features.sidebar.e2eDrag` in the driver's state.
enum SidebarE2EDrag {
    struct Job: Decodable {
        var section: String
        var index: Int
        var urls: [String]?
        var move: [Int]?
        /// Hover ON the row at this offset of the section (a drop onto a row, not between rows): `index` is then ignored.
        var onRow: Int?
    }

    private(set) static var lastOutcome: [String: Any] = [:]
    /// The titles of the context menu `sidebar.e2e-context-menu` last built (reported as `features.sidebar.contextMenu`).
    static var contextMenuTitles: [String] = []

    static func run(in context: WindowContext) {
        let file = AppServices.shared.environment.userData.appendingPathComponent("e2e-sidebar-drag.json")
        guard let data = try? Data(contentsOf: file), let job = try? JSONDecoder().decode(Job.self, from: data) else {
            lastOutcome = ["error": "no job"]
            return
        }
        lastOutcome = perform(job, in: context)
    }

    private static func perform(_ job: Job, in context: WindowContext) -> [String: Any] {
        guard let window = context.window, let outline = findOutline(in: window.contentView) else { return ["error": "no sidebar outline"] }
        guard let sectionIndex = context.registry.sidebarSections.items.filter({ $0.placement == .list && $0.isShown(in: context) })
            .firstIndex(where: { $0.id == job.section })
        else { return ["error": "no section \(job.section)"] }
        // the section header rows are the level-0 rows, in order
        let headerRows = (0..<outline.numberOfRows).filter { outline.level(forRow: $0) == 0 }
        guard headerRows.indices.contains(sectionIndex), let sectionItem = outline.item(atRow: headerRows[sectionIndex]) else {
            return ["error": "no header row for \(job.section)"]
        }

        let board = NSPasteboard(name: NSPasteboard.Name("com.superexplorer.e2e-drag"))
        board.clearContents()
        if let urls = job.urls {
            board.writeObjects(urls.map { URL(fileURLWithPath: $0) as NSURL })
        } else if let rows = job.move {
            // an own drag: the pasteboard writer of each dragged row's item, exactly what the outline view puts on it
            var writers: [NSPasteboardWriting] = []
            for offset in rows {
                guard let row = childRow(of: headerRows[sectionIndex], offset: offset, in: outline), let item = outline.item(atRow: row),
                    let writer = outline.dataSource?.outlineView?(outline, pasteboardWriterForItem: item)
                else { return ["error": "no pasteboard writer for row \(offset)"] }
                writers.append(writer)
            }
            board.writeObjects(writers)
            // the data source learns what is being dragged when the session begins (its own bookkeeping for a reorder)
            let items = rows.compactMap { childRow(of: headerRows[sectionIndex], offset: $0, in: outline).flatMap { outline.item(atRow: $0) } }
            beginSession(outline: outline, items: items)
        }
        let info = FakeDraggingInfo(pasteboard: board, window: window, source: job.move == nil ? nil : outline)
        var target = sectionItem
        var index = job.index
        if job.onRow == -1 {
            index = NSOutlineViewDropOnItemIndex  // ON the section's header
        } else if let offset = job.onRow {
            guard let row = childRow(of: headerRows[sectionIndex], offset: offset, in: outline), let item = outline.item(atRow: row) else {
                return ["error": "no row \(offset) in \(job.section)"]
            }
            target = item
            index = NSOutlineViewDropOnItemIndex
        }
        let operation = outline.dataSource?.outlineView?(outline, validateDrop: info, proposedItem: target, proposedChildIndex: index) ?? []
        var accepted = false
        if !operation.isEmpty {
            accepted = outline.dataSource?.outlineView?(outline, acceptDrop: info, item: target, childIndex: index) ?? false
        }
        return ["validated": operation.rawValue, "accepted": accepted, "dataSource": String(describing: type(of: outline.dataSource as Any))]
    }

    /// `outlineView:draggingSession:willBeginAtPoint:forItems:` takes an `NSDraggingSession`, which only AppKit makes; the
    /// data source does not need one for this bookkeeping, so it is called with nil through the runtime.
    private static func beginSession(outline: NSOutlineView, items: [Any]) {
        guard let source = outline.dataSource as? NSObject else { return }
        let selector = NSSelectorFromString("outlineView:draggingSession:willBeginAtPoint:forItems:")
        guard source.responds(to: selector), let method = class_getInstanceMethod(type(of: source), selector) else { return }
        typealias Fn = @convention(c) (AnyObject, Selector, NSOutlineView, AnyObject?, NSPoint, NSArray) -> Void
        let function = unsafeBitCast(method_getImplementation(method), to: Fn.self)
        function(source, selector, outline, nil, .zero, items as NSArray)
    }

    private static func childRow(of headerRow: Int, offset: Int, in outline: NSOutlineView) -> Int? {
        let row = headerRow + 1 + offset
        return row < outline.numberOfRows && outline.level(forRow: row) == 1 ? row : nil
    }

    private static func findOutline(in view: NSView?) -> NSOutlineView? {
        guard let view else { return nil }
        if let outline = view as? NSOutlineView { return outline }
        for sub in view.subviews { if let found = findOutline(in: sub) { return found } }
        return nil
    }
}

private final class FakeDraggingInfo: NSObject, NSDraggingInfo {
    let pasteboard: NSPasteboard
    let window: NSWindow
    let source: Any?
    init(pasteboard: NSPasteboard, window: NSWindow, source: Any?) {
        self.pasteboard = pasteboard
        self.window = window
        self.source = source
    }
    var draggingDestinationWindow: NSWindow? { window }
    var draggingSourceOperationMask: NSDragOperation { [.copy, .move, .generic, .link] }
    var draggingLocation: NSPoint { NSPoint(x: 40, y: 300) }
    var draggedImageLocation: NSPoint { draggingLocation }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { pasteboard }
    var draggingSource: Any? { source }
    var draggingSequenceNumber: Int { 1 }
    var draggingFormation: NSDraggingFormation = .default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    func enumerateDraggingItems(
        options enumOpts: NSDraggingItemEnumerationOptions, for view: NSView?, classes classArray: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any], using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {
        // the items on the pasteboard, as AppKit hands them to a destination that reads them one by one (a SwiftUI drop destination does)
        let found = (pasteboard.readObjects(forClasses: classArray, options: searchOptions) ?? []).compactMap { $0 as? NSPasteboardWriting }
        var stop = ObjCBool(false)
        for (index, object) in found.enumerated() {
            block(NSDraggingItem(pasteboardWriter: object), index, &stop)
            if stop.boolValue { break }
        }
    }
    func resetSpringLoading() {}
}
