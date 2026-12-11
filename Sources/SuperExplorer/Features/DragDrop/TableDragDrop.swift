import AppKit
import SuperExplorerCore

/// **Drag and drop for an `NSTableView` of files** (the details list; any later table of entries — V2's columns — uses it the same way).
/// The table's data source forwards five calls to it (`ListViewController+DragDrop.swift` is the pattern), and the table forwards the
/// spring-loading calls (`ListTableView`: `NSSpringLoadingDestination`):
///
/// - *out* — `pasteboardWriter(forRow:)` is the entry's file URL. NSTableView drags the whole selection when the grabbed row is part of
///   it (else just that row), draws the system drag image with the count badge, and lets the drag go anywhere: Finder, Mail, the
///   Desktop, the Dock's Trash.
/// - *in* — `validateDrop` lights up the folder row under the pointer (`.on`, the system's rounded highlight) or, when that is not a
///   folder that could take the items, the whole list (`setDropRow(-1, .on)`: the folder the pane shows). The operation it returns is
///   the cursor's badge (copy "+" / move). It returns nothing — no highlight at all — where the items already are, or for a folder into
///   itself. `acceptDrop` performs it (`FileDrop`).
/// - *spring-loading* — held over a folder row the system's countdown (System Settings ▸ Accessibility ▸ Pointer Control ▸ Spring-loading,
///   or a firm press) opens it in this pane, so the drag can go deeper; Back returns.
@MainActor
final class TableDragDrop: DropSurface {
    private weak var table: NSTableView?
    private let context: PaneContext
    private let entries: () -> [FileEntry]
    /// Does the table's empty space (and a row that is no folder) take the drop into the pane's folder? The list: yes. Search results
    /// (D2): no — a hit list is not a folder, so only a folder hit takes a drop, and everything else shows nothing and refuses.
    private let backgroundTakesDrops: Bool

    /// The row the system's spring-loading countdown is on (a folder), and the blink drawn on it.
    private var springRow: Int?
    private var blink: SpringBlinkView?
    /// What the last validation did, for tests.
    private var lastTarget: String = "none"
    private var lastOperation: NSDragOperation = []

    init(table: NSTableView, context: PaneContext, backgroundTakesDrops: Bool = true, entries: @escaping () -> [FileEntry]) {
        self.table = table
        self.context = context
        self.entries = entries
        self.backgroundTakesDrops = backgroundTakesDrops
        table.registerForDraggedTypes([.fileURL])
        table.setDraggingSourceOperationMask(FileDrop.localMask, forLocal: true)
        table.setDraggingSourceOperationMask(FileDrop.outsideMask, forLocal: false)
        table.draggingDestinationFeedbackStyle = .regular
        DropSurfaces.shared.register(self)
    }

    var paneID: PaneID { context.paneID }
    var dropView: NSView { table ?? NSView() }

    // MARK: dragging out

    func pasteboardWriter(forRow row: Int) -> NSPasteboardWriting? {
        let list = entries()
        guard list.indices.contains(row) else { return nil }
        return FileDrop.shared.pasteboardWriter(for: list[row].url)
    }

    func dragBegan(_ session: NSDraggingSession, rows: IndexSet) {
        let list = entries()
        let chosen = rows.filter { list.indices.contains($0) }
        useFinderDragImage(session, entries: chosen.map { list[$0] }, rows: chosen)
        FileDrop.shared.dragBegan(chosen.map { list[$0].url }, session: session, view: table)
    }

    /// A table drags a picture of the whole row (every column, the selection's blue band, white text). Finder drags the icon and the
    /// name, on the selection's colour, nothing else — a row's date, kind and size stay behind. The pieces are the entry's own icon and
    /// its name drawn for the dragging item; AppKit stacks several items and adds the count badge itself.
    private func useFinderDragImage(_ session: NSDraggingSession, entries: [FileEntry], rows: [Int]) {
        guard let table else { return }
        let nameColumn = max(0, table.column(withIdentifier: NSUserInterfaceItemIdentifier("name")))
        session.enumerateDraggingItems(options: [], for: table, classes: [NSURL.self], searchOptions: [:]) { item, index, _ in
            guard entries.indices.contains(index) else { return }
            let look = DragRowImage(entry: entries[index], appearance: table.effectiveAppearance)
            let cell = table.frameOfCell(atColumn: nameColumn, row: rows[index])
            // where the icon sits in the row, so the picture starts on top of the real one
            item.draggingFrame = NSRect(x: cell.minX + Metrics.cellSidePadding, y: cell.midY - look.size.height / 2, width: look.size.width, height: look.size.height)
            item.imageComponentsProvider = { look.components() }  // drawn only for the items AppKit shows (a drag of 1,000 rows draws a few)
        }
    }

    func dragEnded(operation: NSDragOperation) {
        FileDrop.shared.dragEnded(operation: operation, in: context.window)
        clearSpring()
    }

    // MARK: dropping in

    /// The row under the drag, from the pointer — not from the row AppKit proposes (it proposes "between rows" near a row's edges, and
    /// there is no between here: a folder row takes the drop on any part of itself).
    private func row(under info: NSDraggingInfo) -> Int {
        guard let table else { return -1 }
        return table.row(at: table.convert(info.draggingLocation, from: nil))
    }

    func validateDrop(_ info: NSDraggingInfo, proposedRow: Int, proposedOperation: NSTableView.DropOperation) -> NSDragOperation {
        guard let table else { return [] }
        let list = entries()
        let hit = row(under: info)
        // a folder under the pointer decides: it takes the items, or nothing happens (it is one of them, holds them, or they are in it
        // already) — the drop never falls through to the pane's folder from a folder row, so what lights up is what receives
        if list.indices.contains(hit), list[hit].isDirectory {
            // a key combination a feature gave a meaning to (G1: ⌥⌘ makes a group) decides first; a plain drop is D1's
            if let offer = FolderGestures.offer(info, onto: list[hit], in: context) {
                table.setDropRow(hit, dropOperation: .on)
                info.numberOfValidItemsForDrop = offer.items.count
                lastTarget = "gesture:\(offer.name):\(list[hit].url.path)"
                lastOperation = offer.operation
                return offer.operation
            }
            let decision = FileDrop.shared.decide(info, into: list[hit].url)
            guard case .accept(let items, _) = decision else {
                lastTarget = "none"
                lastOperation = []
                return []
            }
            table.setDropRow(hit, dropOperation: .on)
            info.numberOfValidItemsForDrop = items.count
            lastTarget = "row:\(list[hit].url.path)"
            lastOperation = FileDrop.shared.operation(for: decision)
            return lastOperation
        }
        // anywhere else: the folder the pane shows — unless the pane shows no folder (search results): then nothing takes it
        guard backgroundTakesDrops else {
            lastTarget = "none"
            lastOperation = []
            return []
        }
        let decision = FileDrop.shared.decide(info, into: context.pane.path)
        guard case .accept(let items, _) = decision else {
            lastTarget = "none"
            lastOperation = []
            return []
        }
        table.setDropRow(-1, dropOperation: .on)
        info.numberOfValidItemsForDrop = items.count
        lastTarget = "background"
        lastOperation = FileDrop.shared.operation(for: decision)
        return lastOperation
    }

    func acceptDrop(_ info: NSDraggingInfo, row: Int, operation: NSTableView.DropOperation) -> Bool {
        // the same question validation asked, of the same pointer — not the row index AppKit kept from it: the listing may have changed
        // under the drag since (a file appeared, the folder was re-sorted), and that index would now name another row
        let list = entries()
        let hit = self.row(under: info)
        let row = list.indices.contains(hit) && list[hit].isDirectory ? list[hit] : nil
        clearSpring()
        if let row, let offer = FolderGestures.offer(info, onto: row, in: context) { return FolderGestures.perform(offer, onto: row) }
        guard row != nil || backgroundTakesDrops else { return false }
        let folder = row?.url ?? context.pane.path
        let decision = FileDrop.shared.decide(info, into: folder)
        return FileDrop.shared.perform(decision, into: folder, in: context.window)
    }

    // MARK: spring-loading

    /// The folder row the drag is over, if the drag may spring it open (not a folder that is one of the dragged items or holds one).
    private func springTarget(_ info: NSDraggingInfo) -> (row: Int, entry: FileEntry)? {
        let list = entries()
        let hit = row(under: info)
        guard list.indices.contains(hit), list[hit].isDirectory, FileDrop.shared.canSpring(info, into: list[hit].url) else { return nil }
        // a folder that is offered a gesture (⌥⌘: make a group) is the destination, not a way into it
        guard FolderGestures.offer(info, onto: list[hit], in: context) == nil else { return nil }
        return (hit, list[hit])
    }

    func springOptions(_ info: NSDraggingInfo) -> NSSpringLoadingOptions {
        guard let target = springTarget(info) else {
            clearSpring()
            return []
        }
        if springRow != target.row {
            clearSpring()
            springRow = target.row
            info.resetSpringLoading()  // a new folder: the countdown starts again
        }
        return .enabled
    }

    func springActivated(_ activated: Bool, _ info: NSDraggingInfo) {
        guard activated, let target = springTarget(info) else { return }
        clearSpring()
        FileDrop.shared.springOpened(target.entry.url)
        context.model.navigate(context.paneID, to: target.entry.url)
        info.resetSpringLoading()  // the drag may rest on the next folder and open that too
    }

    func springHighlightChanged(_ info: NSDraggingInfo) {
        guard let table, let row = springRow, let rowView = table.rowView(atRow: row, makeIfNecessary: false) else { return }
        let highlight = info.springLoadingHighlight
        if highlight == .none {
            blink?.removeFromSuperview()
            blink = nil
            return
        }
        let view = blink ?? SpringBlinkView()
        blink = view
        if view.superview !== rowView {
            rowView.addSubview(view)
            view.frame = rowView.bounds.insetBy(dx: 10, dy: 1)  // the inset list's own selection inset
        }
        view.isEmphasized = highlight == .emphasized
    }

    func springExited() { clearSpring() }

    private func clearSpring() {
        springRow = nil
        blink?.removeFromSuperview()
        blink = nil
    }

    // MARK: DropSurface

    func dragLocation(forEntry url: URL) -> NSPoint? {
        guard let table, let index = entries().firstIndex(where: { $0.url == url.fileNormalized }) else { return nil }
        table.scrollRowToVisible(index)
        table.layoutSubtreeIfNeeded()
        let rect = table.rect(ofRow: index)
        return table.convert(NSPoint(x: min(rect.midX, 140), y: rect.midY), to: nil)
    }

    func dragLocationOfBackground() -> NSPoint? {
        guard let table, let scroll = table.enclosingScrollView else { return nil }
        // the bottom edge of the visible rows' area (below the last row when the list is short)
        let visible = scroll.contentView.bounds
        let last = table.numberOfRows > 0 ? table.rect(ofRow: table.numberOfRows - 1).maxY : 0
        let y = min(visible.maxY - 4, max(last + 8, visible.minY + 4))
        return table.convert(NSPoint(x: visible.midX, y: y), to: nil)
    }

    var dropState: [String: Any] {
        ["kind": "table", "target": lastTarget, "operation": FileDrop.name(lastOperation), "springRow": springRow ?? -1, "blink": blink?.isEmphasized ?? false]
    }
}

/// The blink spring-loading draws on a folder row while the system counts down (standard) and when it opens (emphasized): a rounded
/// accent fill over the row, in the system's selection colour. Not a stock control — a table has no such thing — but only a colour.
final class SpringBlinkView: NSView {
    var isEmphasized = false { didSet { needsDisplay = true } }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.selectedContentBackgroundColor.withAlphaComponent(isEmphasized ? 0.55 : 0.25).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
    }
}

/// The picture of one dragged row, as Finder's list drags it: the file's icon, and its name on the selection's pill (system colours, drawn in
/// the table's appearance) — the same two pieces a tile of the icon grid drags. Its size is known at once (the dragging frame needs it); the
/// pieces are made only when AppKit asks for them.
@MainActor
struct DragRowImage {
    static let padding: CGFloat = 6
    static let iconSize: CGFloat = Metrics.rowIconSize
    static let iconGap: CGFloat = 4
    static let height: CGFloat = 22
    static let maxNameWidth: CGFloat = 280

    let size: NSSize
    private let entry: FileEntry
    private let appearance: NSAppearance
    private let textWidth: CGFloat

    init(entry: FileEntry, appearance: NSAppearance) {
        self.entry = entry
        self.appearance = appearance
        let name = NSAttributedString(string: entry.name, attributes: [.font: Metrics.bodyFont])
        textWidth = min(ceil(name.size().width), Self.maxNameWidth)
        size = NSSize(width: Self.iconSize + Self.iconGap + Self.padding + textWidth + Self.padding, height: Self.height)
    }

    func components() -> [NSDraggingImageComponent] {
        let font = Metrics.bodyFont
        let (entry, appearance, textWidth) = (entry, appearance, textWidth)
        let pillSize = NSSize(width: Self.padding + textWidth + Self.padding, height: Self.height)
        let pill = NSImage(size: pillSize, flipped: false) { rect in
            appearance.performAsCurrentDrawingAppearance {
                NSColor.selectedContentBackgroundColor.setFill()
                NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
                let truncated = NSMutableParagraphStyle()
                truncated.lineBreakMode = .byTruncatingMiddle
                let name = NSAttributedString(
                    string: entry.name, attributes: [.font: font, .foregroundColor: NSColor.alternateSelectedControlTextColor, .paragraphStyle: truncated])
                let height = ceil(name.size().height)
                name.draw(in: NSRect(x: Self.padding, y: (rect.height - height) / 2, width: textWidth, height: height))
            }
            return true
        }
        let label = NSDraggingImageComponent(key: .label)
        label.contents = pill
        label.frame = NSRect(origin: NSPoint(x: Self.iconSize + Self.iconGap, y: 0), size: pillSize)

        let icon = NSDraggingImageComponent(key: .icon)
        icon.contents = AppServices.shared.icons.icon(for: entry, size: Self.iconSize)
        icon.frame = NSRect(x: 0, y: (Self.height - Self.iconSize) / 2, width: Self.iconSize, height: Self.iconSize)
        return [icon, label]
    }
}
