import AppKit
import SuperExplorerCore

/// **Drag and drop for the column view** (V2's `NSBrowser`), the same behaviour as the list (`TableDragDrop`) behind `NSBrowser`'s own
/// drag API — the browser's delegate forwards its calls (`ColumnViewController+DragDrop.swift`):
///
/// - *out* — every row drags its file (`FileDrop.pasteboardWriter`); the browser drags the column's selection when the grabbed row is part
///   of it. The session is reported to `FileDrop` (`dragBegan` / `dragEnded`: the Dock's Trash, "is this drag ours" for the sidebar).
/// - *in* — a folder row under the pointer decides (as in the list): it takes the drop (`.on` that row, the browser's own highlight) or
///   nothing happens. Anywhere else in a column — its empty space, a file row — the drop goes into the folder that column lists
///   (`row = -1, .on`: NSBrowser's "drop on the entire column"), and the column is framed in the accent colour (`DropFrameView`, as the
///   grid: the browser draws nothing for a whole-column drop — measured). A drop that would do nothing (the items are already there, a
///   folder into itself) gets neither highlight nor badge.
/// - AppKit's destination is the column's own table, so the browser is never told that a drag LEFT it: while our frame or countdown is
///   up, a 0.1 s watch asks where the drag is (`dragPoint`) and takes them down when it is gone.
/// - *spring-loading* — `NSBrowser` has none, and the destination AppKit talks to is the column's own table (`NSBrowserTableView`, measured),
///   not a view of ours, so no `NSSpringLoadingDestination` can be: the countdown is ours, with the system's delay (`SpringLoading`, as for
///   the sidebar). AppKit tells the browser nothing when a drag leaves it or ends elsewhere, so when the countdown runs out the POINTER
///   is asked: button still down, over this window, on that row. A folder row held long enough opens (it blinks, as in Finder): the pane goes
///   there, so the browser selects it and lists it in the next column, and the drag goes on into that column. A folder whose column is open
///   already (the pane's folder, one it is in) does not open again.
@MainActor
final class ColumnDragDrop: DropSurface {
    private weak var browser: NSBrowser?
    private let context: PaneContext
    /// Where `url` is shown: its column and row (V2's `ColumnViewController.place(of:)`).
    private let place: (URL) -> (column: Int, row: Int)?

    private var lastTarget = "none"
    private var lastOperation: NSDragOperation = []
    /// The spring-loading countdown: the folder row it runs on, the timer, the blink on the row.
    private var springTarget: (url: URL, column: Int, row: Int)?
    /// The drag the frame or the countdown is for (the test seam's drag is told by it; a real one is the pointer).
    private weak var dragInfo: (any NSDraggingInfo)?
    private var springTimer: Timer?
    private var blink: SpringBlinkView?
    /// The accent frame around the column a drop would go into, and which column it is on.
    private var frameView: DropFrameView?
    private var frameColumn: Int?
    /// Takes the frame and the countdown down when the drag has gone (see the type's doc).
    private var watchTimer: Timer?

    init(browser: NSBrowser, context: PaneContext, place: @escaping (URL) -> (column: Int, row: Int)?) {
        self.browser = browser
        self.context = context
        self.place = place
        browser.registerForDraggedTypes([.fileURL])
        browser.setDraggingSourceOperationMask(FileDrop.localMask, forLocal: true)
        browser.setDraggingSourceOperationMask(FileDrop.outsideMask, forLocal: false)
        DropSurfaces.shared.register(self)
    }

    var paneID: PaneID { context.paneID }
    var dropView: NSView { browser ?? NSView() }

    // MARK: what is where

    /// The item of a row (nil past the column's end or for the browser's stand-in rows).
    private func entry(row: Int, column: Int) -> FileEntry? {
        guard let browser, row >= 0, column >= 0, column <= browser.lastColumn else { return nil }
        return (browser.item(atRow: row, inColumn: column) as? ColumnNode)?.entry
    }

    /// The folder column `column` lists (nil for the preview column of a file).
    private func folder(ofColumn column: Int) -> URL? {
        guard let browser, browser.isLoaded, column >= 0, column <= browser.lastColumn,
            let parent = browser.parentForItems(inColumn: column) as? ColumnNode, !parent.isLeaf
        else { return nil }
        return parent.url
    }

    /// The column whose list shows `folder` (the pane's folder, for a drop past the last column).
    private func column(listing folder: URL) -> Int? {
        guard let browser, browser.isLoaded, browser.lastColumn >= 0 else { return nil }
        return (0...browser.lastColumn).last { self.folder(ofColumn: $0) == folder }
    }

    private enum Target {
        /// A folder row: it takes the drop or nothing does.
        case row(url: URL, column: Int, row: Int)
        /// A column's own folder (its empty space, a file in it).
        case column(url: URL, column: Int)
    }

    /// What is under the drag — asked of the pointer, never of the row AppKit proposes (it proposes "between rows" near a row's edges,
    /// and there is no between here).
    private func target(of info: NSDraggingInfo) -> Target? {
        guard let browser else { return nil }
        var row = -1
        var column = -1
        _ = browser.getRow(&row, column: &column, for: browser.convert(info.draggingLocation, from: nil))
        if column >= 0, let entry = entry(row: row, column: column), entry.isDirectory {
            return .row(url: entry.url, column: column, row: row)
        }
        if column >= 0 {
            // a column's empty space or a file in it: that column's folder; the preview column of a file: the folder that lists the file
            if let folder = folder(ofColumn: column) { return .column(url: folder, column: column) }
            if column > 0, let folder = folder(ofColumn: column - 1) { return .column(url: folder, column: column - 1) }
            return nil
        }
        // right of the last column: the pane's folder, in the column that lists it
        let pane = context.pane.path
        return self.column(listing: pane).map { .column(url: pane, column: $0) }
    }

    // MARK: dragging out

    func pasteboardWriter(row: Int, column: Int) -> NSPasteboardWriting? {
        guard let browser, let node = browser.item(atRow: row, inColumn: column) as? ColumnNode else { return nil }
        return FileDrop.shared.pasteboardWriter(for: node.url)
    }

    func dragBegan(_ session: NSDraggingSession, rows: IndexSet, column: Int) {
        guard let browser else { return }
        let urls = rows.compactMap { (browser.item(atRow: $0, inColumn: column) as? ColumnNode)?.url }
        FileDrop.shared.dragBegan(urls, session: session, view: browser)
    }

    func dragEnded(operation: NSDragOperation) {
        FileDrop.shared.dragEnded(operation: operation, in: context.window)
        clearSpring()
    }

    // MARK: dropping in

    func validateDrop(
        _ info: NSDraggingInfo, row: UnsafeMutablePointer<Int>, column: UnsafeMutablePointer<Int>,
        dropOperation: UnsafeMutablePointer<NSBrowser.DropOperation>
    ) -> NSDragOperation {
        guard let target = target(of: info) else { return refuse() }
        switch target {
        case .row(let url, let atColumn, let atRow):
            showFrame(nil)
            springCountdown(url, column: atColumn, row: atRow, info: info)
            let decision = FileDrop.shared.decide(info, into: url)
            guard case .accept(let items, _) = decision else { return refuse(keepSpring: true) }
            row.pointee = atRow
            column.pointee = atColumn
            dropOperation.pointee = .on
            info.numberOfValidItemsForDrop = items.count
            return answer(decision, target: "row:\(url.path)")
        case .column(let url, let atColumn):
            clearSpring()
            let decision = FileDrop.shared.decide(info, into: url)
            guard case .accept(let items, _) = decision else { return refuse() }
            row.pointee = -1
            column.pointee = atColumn
            dropOperation.pointee = .on
            info.numberOfValidItemsForDrop = items.count
            showFrame(atColumn, info: info)
            return answer(decision, target: "column:\(url.path)")
        }
    }

    private func answer(_ decision: DropDecision, target: String) -> NSDragOperation {
        lastTarget = target
        lastOperation = FileDrop.shared.operation(for: decision)
        return lastOperation
    }

    private func refuse(keepSpring: Bool = false) -> NSDragOperation {
        if !keepSpring { clearSpring() }
        showFrame(nil)
        lastTarget = "none"
        lastOperation = []
        return []
    }

    func acceptDrop(_ info: NSDraggingInfo) -> Bool {
        // the same question validation asked, of the same pointer
        clearSpring()
        showFrame(nil)
        let folder: URL
        switch target(of: info) {
        case .row(let url, _, _): folder = url
        case .column(let url, _): folder = url
        case nil: return false
        }
        return FileDrop.shared.perform(FileDrop.shared.decide(info, into: folder), into: folder, in: context.window)
    }

    /// The drag left the browser (or ended): the countdown and the highlight state go.
    func draggingExited() {
        clearSpring()
        showFrame(nil)
        lastTarget = "none"
        lastOperation = []
    }

    // MARK: spring-loading

    private func springCountdown(_ url: URL, column: Int, row: Int, info: NSDraggingInfo) {
        if springTarget?.url == url { return }
        clearSpring()
        let pane = context.pane.path.fileNormalized.path
        let isOpen = pane == url.path || pane.hasPrefix(url.path.hasSuffix("/") ? url.path : url.path + "/")
        guard SpringLoading.isEnabled, !isOpen, FileDrop.shared.canSpring(info, into: url) else { return }
        springTarget = (url, column, row)
        dragInfo = info
        watch()
        // a drag runs the run loop in its tracking mode: a timer in the default mode would never fire until the drop
        let timer = Timer(timeInterval: SpringLoading.delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.springFire() }
        }
        RunLoop.main.add(timer, forMode: .common)
        springTimer = timer
    }

    private func springFire() {
        guard let target = springTarget, stillOver(target) else {
            clearSpring()
            return
        }
        showBlink(emphasized: true)
        FileDrop.shared.springOpened(target.url)
        context.model.navigate(context.paneID, to: target.url)
        // the blink lingers a moment; the drag may then rest on a folder of the new column and open that too
        let timer = Timer(timeInterval: 0.25, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.clearSpring() }
        }
        RunLoop.main.add(timer, forMode: .common)
        springTimer = timer
    }

    /// Does the drag still rest on the row the countdown ran for?
    private func stillOver(_ target: (url: URL, column: Int, row: Int)) -> Bool {
        guard let browser, let point = dragPoint() else { return false }
        var row = -1
        var column = -1
        _ = browser.getRow(&row, column: &column, for: point)
        return row == target.row && column == target.column
    }

    /// Where the drag is, in the browser's coordinates — nil once it has gone. A real drag is the pointer: the button still down, over
    /// this window (no other in front). The test seam's drag has no pointer: where it was put, until it is let go.
    private func dragPoint() -> NSPoint? {
        guard let browser, let window = browser.window else { return nil }
        let location: NSPoint
        if let fake = dragInfo as? E2EDraggingInfo {
            guard !fake.isFinished else { return nil }
            location = fake.location
        } else {
            guard NSEvent.pressedMouseButtons & 1 != 0 else { return nil }
            let screen = NSEvent.mouseLocation
            guard NSWindow.windowNumber(at: screen, belowWindowWithWindowNumber: 0) == window.windowNumber else { return nil }
            location = window.convertPoint(fromScreen: screen)
        }
        let point = browser.convert(location, from: nil)
        return browser.bounds.contains(point) ? point : nil
    }

    /// While the frame or the countdown is up: look every 0.1 s whether the drag is still over them (AppKit does not say).
    private func watch() {
        guard watchTimer == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkDrag() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchTimer = timer
    }

    private func checkDrag() {
        guard frameColumn != nil || springTarget != nil else {
            watchTimer?.invalidate()
            watchTimer = nil
            return
        }
        var row = -1
        var column = -1
        if let browser, let point = dragPoint() { _ = browser.getRow(&row, column: &column, for: point) }
        if let frameColumn, column != frameColumn { showFrame(nil) }
        if let target = springTarget, springTimer?.isValid == true, row != target.row || column != target.column { clearSpring() }
    }

    /// The accent frame around column `column` (nil: none).
    private func showFrame(_ column: Int?, info: NSDraggingInfo? = nil) {
        guard let browser, let column, column <= browser.lastColumn else {
            frameView?.isHidden = true
            frameColumn = nil
            return
        }
        if let info { dragInfo = info }
        let view = frameView ?? DropFrameView(frame: .zero)
        if frameView == nil {
            view.autoresizingMask = []
            browser.addSubview(view)
            frameView = view
        }
        view.frame = browser.frame(ofInsideOfColumn: column).intersection(browser.visibleRect).insetBy(dx: 3, dy: 3)
        view.isHidden = false
        frameColumn = column
        watch()
    }

    private func showBlink(emphasized: Bool) {
        guard let browser, let target = springTarget, target.column <= browser.lastColumn else { return }
        let view = blink ?? SpringBlinkView()
        blink = view
        if view.superview !== browser { browser.addSubview(view) }
        // over the browser's own row pill (inset 10 pt from the column's sides, measured)
        view.frame = browser.frame(ofRow: target.row, inColumn: target.column).insetBy(dx: 10, dy: 0)
        view.isEmphasized = emphasized
    }

    private func clearSpring() {
        springTimer?.invalidate()
        springTimer = nil
        springTarget = nil
        blink?.removeFromSuperview()
        blink = nil
    }

    // MARK: DropSurface

    func dragLocation(forEntry url: URL) -> NSPoint? {
        guard let browser, let at = place(url.fileNormalized) else { return nil }
        browser.scrollRowToVisible(at.row, inColumn: at.column)
        let frame = browser.frame(ofRow: at.row, inColumn: at.column)
        return browser.convert(NSPoint(x: frame.minX + min(frame.width / 2, 90), y: frame.midY), to: nil)
    }

    /// A point in the empty space of `column` (below its last row), in window coordinates.
    private func emptyPoint(ofColumn column: Int) -> NSPoint? {
        guard let browser, column >= 0, column <= browser.lastColumn else { return nil }
        let inside = browser.frame(ofInsideOfColumn: column).intersection(browser.visibleRect)
        guard !inside.isNull, inside.height > 8 else { return nil }
        // the bottom edge first (below the rows in a short column), then up the column until no row is there
        let ys = stride(from: browser.isFlipped ? inside.maxY - 4 : inside.minY + 4, through: browser.isFlipped ? inside.minY : inside.maxY, by: browser.isFlipped ? -11 : 11)
        for y in ys {
            let point = NSPoint(x: inside.midX, y: y)
            var row = -1
            var at = -1
            _ = browser.getRow(&row, column: &at, for: point)
            if at == column, row < 0 || entry(row: row, column: column) == nil { return browser.convert(point, to: nil) }
        }
        return nil
    }

    func dragLocationOfBackground() -> NSPoint? {
        column(listing: context.pane.path).flatMap(emptyPoint(ofColumn:))
    }

    var dropState: [String: Any] {
        var columns: [[String: Any]] = []
        if let browser, browser.isLoaded, browser.lastColumn >= 0, let window = browser.window {
            for index in 0...browser.lastColumn {
                guard let folder = folder(ofColumn: index) else { continue }
                var column: [String: Any] = ["folder": folder.path]
                if let point = emptyPoint(ofColumn: index) { column["emptyPoint"] = [point.x, window.frame.height - point.y] }
                columns.append(column)
            }
        }
        return [
            "kind": "columns", "target": lastTarget, "operation": FileDrop.name(lastOperation), "springFolder": springTarget?.url.path ?? "",
            "blink": blink?.isEmphasized ?? false, "frame": frameColumn ?? -1, "columns": columns,
        ]
    }
}
