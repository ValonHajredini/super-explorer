import AppKit
import SuperExplorerCore

/// The column view of one pane: Finder's column browser (`NSBrowser`) over the folders from the first column down to the
/// pane's folder. The model stays the source of truth — what the pane says (folder, selection) is turned into a
/// `ColumnPlan` and shown; what the user does in the browser is turned back into a plan and pushed into the pane
/// (`ColumnPlan.paneTarget`: the pane is in the folder of the deepest column that has a selection, and selects what
/// that column selects). The two are compared as plans, so a change that comes from the browser itself never rebuilds it.
final class ColumnViewController: NSViewController, NSBrowserDelegate, FocusableContent, E2EBrowserRows {
    let context: PaneContext
    let browser = ColumnBrowser()
    private let message = NSTextField(labelWithString: "")
    private let nodes = ColumnNodes()
    private(set) var folders: [URL: ColumnFolder] = [:]
    private(set) var root: URL
    private var loop: ObservationLoop?
    /// True while WE change the browser (a selection we make must not be taken for the user's).
    private var applying = false
    private var widths = ColumnWidthsStore.load()
    /// The preview of the selected file. `NSBrowser` keeps only the controller's VIEW in its last column, so we own the controller.
    private var previewController: ColumnPreviewViewController?
    private var lastPane: PaneState?
    /// The pane folder whose listing was asked to look again because a column showed it gone (`leaveVanishedFolder`, once each).
    private var relistAsked: URL?
    private var syncScheduled = false
    /// A view made anew is filled before it has its size: the browser scrolled the selected rows into a column of no height (X28).
    private var hasShownItsSelection = false
    /// How often each folder's column was reloaded (the test driver reports it: a change must reload only the column it is in).
    private var reloads: [String: Int] = [:]
    /// What the last drag out of the browser put on the pasteboard (the test driver reports it).
    private var draggedPaths: [String] = []
    /// The text field laid over a row while it is renamed (`ColumnRename.swift`).
    var renameField: NSTextField?
    /// The titles of the menu the last right-click built (the test driver reports them: the real menu is modal).
    private var lastMenu: [String] = []
    /// Drops onto the columns and drags out of them, as in the list (D1, `Features/DragDrop/ColumnDragDrop.swift`).
    private(set) var dropAdapter: ColumnDragDrop?

    var focusTarget: NSView { browser }

    init(context: PaneContext) {
        self.context = context
        self.root = ColumnRoots.take(for: context.paneID, path: context.pane.path) ?? context.pane.path.fileNormalized
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    var paneID: PaneID { context.paneID }
    private var model: BrowserModel { context.model }

    // MARK: setup

    override func loadView() {
        browser.delegate = self
        browser.allowsMultipleSelection = true
        browser.allowsBranchSelection = true
        browser.allowsEmptySelection = true
        browser.hasHorizontalScroller = true
        browser.autohidesScroller = true
        browser.separatesColumns = true
        browser.isTitled = false
        browser.sendsActionOnArrowKeys = true
        browser.reusesColumns = false
        browser.rowHeight = 22
        browser.minColumnWidth = ColumnWidths.minimum
        // columns resize by dragging their divider; holding ⌥ resizes all of them (NSBrowser's own convention)
        browser.columnResizingType = .userColumnResizing
        browser.prefersAllColumnUserResizing = false
        browser.setDefaultColumnWidth(CGFloat(widths.width(at: 0)))
        browser.target = self
        browser.action = #selector(browserClicked(_:))
        browser.doubleAction = #selector(browserDoubleClicked(_:))
        browser.menuProvider = { [weak self] row, column in self?.contextMenu(row: row, column: column) }
        browser.allowsTypeSelect = false  // X14: type-to-select is `GridTypeSelect`'s (`ColumnBrowser.keyDown`)
        browser.typeSelectRows = { [weak self] column in
            guard let children = self?.listedFolder(inColumn: column)?.children else { return nil }
            return (children.count, { children[$0].name })
        }
        browser.onTypeSelect = { [weak self] column, row in self?.typeSelect(row: row, inColumn: column) }
        browser.setAccessibilityIdentifier("column-view")
        browser.setAccessibilityLabel(String(localized: "Columns"))
        browser.translatesAutoresizingMaskIntoConstraints = false

        // why a folder cannot be listed, said in that folder's own (empty) column — see `placeMessage`
        message.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.lineBreakMode = .byWordWrapping
        message.maximumNumberOfLines = 0
        message.setAccessibilityIdentifier("column-view.message")

        let root = NSView()
        root.addSubview(browser)
        NSLayoutConstraint.activate([
            // the content runs under the glass toolbar, sidebar and status bar: columns live in what they leave free
            browser.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            browser.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.bottomAnchor),
            browser.leadingAnchor.constraint(equalTo: root.safeAreaLayoutGuide.leadingAnchor),
            browser.trailingAnchor.constraint(equalTo: root.safeAreaLayoutGuide.trailingAnchor),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        ColumnViews.add(self)
        FolderIconSurfaces.shared.register(self)  // X16
        dropAdapter = ColumnDragDrop(browser: browser, context: context) { [weak self] url in self?.place(of: url).map { ($0.column, $0.row) } }
        // while WE change the browser its columns keep the keyboard if they have it, and take it back if a rebuilt column dropped it
        browser.mayTakeKeyboard = { [weak self] in
            guard let self, applying, let window = browser.window, let holder = window.firstResponder else { return true }
            if holder === window { return context.isActivePane }
            return (holder as? NSView)?.isDescendant(of: browser) ?? false
        }
        applying = true
        browser.loadColumnZero()
        applying = false
        loop = ObservationLoop { [weak self] in self?.applyModel() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        context.giveKeyboard(to: browser)
    }

    isolated deinit {
        loop?.cancel()
        for folder in folders.values { folder.stop() }
        // put away because the pane's folder cannot be listed (R1's empty state replaced this view): remember the root for the one that follows
        if case .failed = model.paneEntries(paneID).loadState { ColumnRoots.park(root, for: paneID) }
    }

    // MARK: model → browser

    private func applyModel() {
        guard let pane = model.pane(paneID) else { return }
        // read here so the loop re-runs when any of them changes
        _ = (pane.path, pane.selection, pane.showHidden, pane.sort)
        let state = model.paneEntries(paneID).loadState
        lastPane = pane
        for folder in folders.values { folder.update(pane: pane) }
        reconcile()
        if case .failed = state {
            // Back into a folder that is gone: no listing changes to say so, so look once the model has settled (never from
            // inside the observation that is being recorded)
            DispatchQueue.main.async { [weak self] in self?.leaveVanishedFolder() }
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        placeMessage()
        guard !hasShownItsSelection, view.window != nil, browser.bounds.height > browser.rowHeight else { return }
        hasShownItsSelection = true
        DispatchQueue.main.async { [weak self] in self?.bringSelectionIntoSight() }  // the insets come in a second round of the layout
    }

    private func bringSelectionIntoSight() {
        guard browser.isLoaded, browser.lastColumn >= 0 else { return }
        for column in 0...browser.lastColumn {
            guard let row = browser.selectedRowIndexes(inColumn: column)?.first, !rowIsOnScreen(row, inColumn: column) else { continue }
            browser.scrollRowToVisible(row, inColumn: column)
        }
    }

    /// A folder that cannot be listed (no permission, gone) says why in its own column, which is empty and the last one: a
    /// folder nobody can list has nothing to select, so nothing is ever to its right. The note sits in the column's table, so
    /// it scrolls and resizes with the column instead of lying across the dividers.
    private func placeMessage() {
        let column = browser.isLoaded ? browser.lastColumn : -1
        guard column >= 0, let parent = browser.parentForItems(inColumn: column) as? ColumnNode, !parent.isLeaf,
            let failure = folders[parent.url]?.failure, let table = columnTable(column)
        else {
            if message.superview != nil { message.removeFromSuperview() }
            return
        }
        message.stringValue = failure.message
        if message.superview !== table { table.addSubview(message) }
        let inset: CGFloat = 12
        let width = max(40, table.bounds.width - inset * 2)
        let height = ceil(message.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude)).height ?? 32)
        let visible = table.visibleRect
        let frame = NSRect(x: inset, y: max(inset, visible.midY - height / 2), width: width, height: height)
        if message.frame != frame { message.frame = frame }
    }

    /// Make the browser show what the pane says, as far as the listings have loaded. Idempotent: it runs again whenever a
    /// listing changes, so a column whose folder was still loading is completed when it arrives.
    private func reconcile() {
        guard let pane = lastPane ?? model.pane(paneID) else { return }
        let newRoot = ColumnLayout.root(keeping: root, for: pane.path)
        let rootChanged = newRoot != root
        root = newRoot
        let wanted = plan(for: pane)
        for column in wanted.columns { _ = folder(at: column.folder) }
        let shown = currentPlan()
        defer {
            pruneFolders(keeping: wanted)
            placeMessage()
        }
        if !rootChanged, shown.matches(wanted) { return }
        apply(wanted, shown: shown, rebuild: rootChanged || shown.columns.first?.folder != wanted.columns.first?.folder)
    }

    /// Has the browser selected what the pane says? It hears of a new selection a turn later.
    var showsThePane: Bool { model.pane(paneID).map { currentPlan().matches(plan(for: $0)) } ?? true }

    private func plan(for pane: PaneState) -> ColumnPlan {
        var isFolder = false
        if pane.selection.count == 1, let only = pane.selection.first {
            isFolder = folders[pane.path.fileNormalized]?.entry(of: only)?.isDirectory ?? false
        }
        return ColumnPlan.make(root: root, path: pane.path, selection: pane.selection, selectionIsFolder: isFolder)
    }

    private func apply(_ wanted: ColumnPlan, shown: ColumnPlan, rebuild: Bool) {
        applying = true
        defer { applying = false }
        if rebuild { browser.loadColumnZero() }
        for (index, column) in wanted.columns.enumerated() {
            guard index <= browser.lastColumn, let parent = browser.parentForItems(inColumn: index) as? ColumnNode,
                parent.url == column.folder
            else { break }
            let listed = folder(at: column.folder)
            select(IndexSet(column.selected.compactMap { listed.row(of: $0) }), inColumn: index)
        }
        if browser.lastColumn >= 0 { browser.scrollColumnToVisible(browser.lastColumn) }
    }

    /// Select `rows` in a column — never a column the browser does not have, never a row its table does not have: AppKit raises
    /// an Objective-C exception for either, and one unwinding through Swift crashes the app later, somewhere unrelated. Our
    /// listing and the browser's column are reloaded together, so the two counts agree; this is the belt to those braces.
    private func select(_ rows: IndexSet, inColumn column: Int) {
        guard column >= 0, column <= browser.lastColumn else { return }
        var rows = rows
        // the column's table when it can be found, else our listing — which is what the browser asked its row count of
        if let count = columnTable(column)?.numberOfRows ?? listedFolder(inColumn: column)?.children.count {
            rows = rows.filteredIndexSet { $0 < count }
        }
        if (browser.selectedRowIndexes(inColumn: column) ?? IndexSet()) != rows { browser.selectRowIndexes(rows, inColumn: column) }
    }

    /// What the browser shows now: for every loaded column, the folder it lists and the items selected in it.
    func currentPlan() -> ColumnPlan {
        guard browser.isLoaded, browser.lastColumn >= 0 else { return ColumnPlan(columns: []) }
        var columns: [ColumnPlan.Column] = []
        for index in 0...browser.lastColumn {
            // the preview of a leaf is the browser's last column, but it lists nothing: it is not part of the plan
            guard let parent = browser.parentForItems(inColumn: index) as? ColumnNode, !parent.isLeaf else { break }
            let rows = browser.selectedRowIndexes(inColumn: index) ?? IndexSet()
            let urls = rows.compactMap { (browser.item(atRow: $0, inColumn: index) as? ColumnNode)?.url }
            columns.append(ColumnPlan.Column(folder: parent.url, selected: urls))
        }
        return ColumnPlan(columns: columns)
    }

    func folder(at url: URL) -> ColumnFolder {
        // the URLs the browser hands back are our nodes', already normalised: no need to normalise again for every row it asks about
        if let existing = folders[url] { return existing }
        let key = url.fileNormalized
        if let existing = folders[key] { return existing }
        let pane = lastPane ?? context.pane
        let created = ColumnFolder(url: key, pane: pane, nodes: nodes)
        created.onChange = { [weak self] in self?.folderChanged(key) }
        folders[key] = created
        return created
    }

    /// Stop listening to folders no column needs any more (the browser still asks for the contents of the item it shows).
    private func pruneFolders(keeping plan: ColumnPlan) {
        let keep = Set(plan.columns.map(\.folder))
        for (url, folder) in folders where !keep.contains(url) {
            folder.stop()
            nodes.forget(folder.children)
            folders[url] = nil
        }
    }

    /// A folder's listing changed: reload that column only, keep what the user had selected there, and complete the plan.
    private func folderChanged(_ url: URL) {
        guard browser.isLoaded else { return }
        applying = true
        // a rename in progress survives the reload: the field is parked, then put back on its row (a reload must never commit half a name)
        let renaming = renameField == nil ? nil : InlineRename.suspend()
        var index = -1
        // the browser drops the columns to the right of one it reloads and re-selects in: read `lastColumn` afresh each time,
        // and never ask for a column past it (an out-of-range column raises an Objective-C exception Swift cannot catch)
        while index + 1 <= browser.lastColumn {
            index += 1
            guard let parent = browser.parentForItems(inColumn: index) as? ColumnNode, parent.url == url else { continue }
            // the column still shows the rows from before the change: its selected rows name THOSE items (asking the browser
            // for the item of a row would answer from the new listing — the file that slid into a deleted one's place)
            let listed = folder(at: url)
            let before = listed.childrenBeforeChange
            let selectedRows = browser.selectedRowIndexes(inColumn: index) ?? IndexSet()
            let kept = selectedRows.compactMap { $0 < before.count ? before[$0].url : nil }
            let keptOnScreen = selectedRows.filter { $0 < before.count && rowIsOnScreen($0, inColumn: index) }.map { before[$0].url }
            // the column keeps its scroll offset through the reload (a folder scrolled 4,000 rows down stays there)
            browser.reloadColumn(index)
            // a counter for tests only: a long session must not keep a number for every folder it ever showed
            if AppServices.shared.environment.isE2E { reloads[parent.url.path, default: 0] += 1 }
            select(IndexSet(kept.compactMap { listed.row(of: $0) }), inColumn: index)
            // ...so an item arriving above the selection pushes it one row down — out of sight when it sat at the column's foot.
            // What was on screen stays on screen.
            if let row = keptOnScreen.compactMap({ listed.row(of: $0) }).min(), index <= browser.lastColumn, row < listed.children.count,
                !rowIsOnScreen(row, inColumn: index)
            {
                browser.scrollRowToVisible(row, inColumn: index)
            }
        }
        applying = false
        refreshPreviews()
        leaveVanishedFolder()
        reconcile()
        resumeRename(renaming)  // last: selecting rows in the browser takes the keyboard away from the field
    }

    /// Whether most of a row shows inside its column (a column past `lastColumn` has no rows on screen).
    private func rowIsOnScreen(_ row: Int, inColumn column: Int) -> Bool {
        guard column >= 0, column <= browser.lastColumn, row >= 0 else { return false }
        let frame = browser.frame(ofRow: row, inColumn: column)
        let visible = frame.intersection(browser.frame(ofInsideOfColumn: column))
        return frame.height > 0 && !visible.isNull && visible.height >= frame.height / 2
    }

    /// A folder on the way from the first column down to the pane's folder is gone (deleted or renamed outside the app while it
    /// was a middle column, or the pane's own): its column and the ones to its right have nothing to show. Where the pane goes is
    /// `Features/Vanished`'s call (R1) — the same in every view: it waits the settle (the app's own moves tell the pane first),
    /// follows a rename in place, drops the dead places from the history and says so. It acts once the pane's OWN listing says
    /// "gone", and that listing can be a moment behind the column that showed the change (each folder has its own watch): it is
    /// asked to look again, never overtaken by a navigation of the column view's own (which would land in the parent while the
    /// folder was only renamed). The listing is asked first (no file system work for the usual change), and the disk has the last
    /// word: a listing can be a moment behind a folder that was only just made.
    private func leaveVanishedFolder() {
        guard let pane = model.pane(paneID) else { return }
        let chain = ColumnLayout.folders(root: root, path: pane.path)
        for (parent, child) in zip(chain, chain.dropFirst()) {
            guard let listed = folders[parent], listed.isLoaded, listed.failure == nil else { return }
            guard !listed.holds(child) else { continue }
            guard !FileManager.default.fileExists(atPath: child.path) else { return }
            // already failed: R1 has it (and its empty state is about to replace this view)
            if case .failed = model.paneEntries(paneID).loadState { return }
            guard relistAsked != pane.path else { return }
            relistAsked = pane.path
            AppServices.shared.directories.refresh(pane.path)
            return
        }
    }

    /// The listing changed under the file being previewed (renamed contents, new size): show the new entry.
    private func refreshPreviews() {
        guard let previewController, let entry = nodes.existing(previewController.entry.url)?.entry else { return }
        previewController.update(entry)
    }

    // MARK: browser → model

    @objc private func browserClicked(_ sender: Any?) {
        syncModel()
    }

    @objc private func browserDoubleClicked(_ sender: Any?) {
        syncModel()
        CommandDispatcher.shared.run(commandID: "file.open", in: context.window.commandContext(paneID: paneID))
    }

    /// Push what the browser shows into the pane (only when it differs from what the pane already says).
    func syncModel() {
        guard !applying, browser.isLoaded, let pane = model.pane(paneID) else { return }
        let shown = currentPlan()
        guard !shown.columns.isEmpty, !shown.matches(plan(for: pane)) else { return }
        let target = shown.paneTarget
        if target.path.fileNormalized == pane.path {
            model.setSelection(paneID, target.selection)
        } else {
            model.navigate(paneID, to: target.path, select: target.selection)
        }
        model.activatePane(paneID)
    }

    /// Right-click: the row becomes the selection first (Finder), then the menu is built for the pane as it now stands.
    private func contextMenu(row: Int, column: Int) -> NSMenu? {
        if row >= 0, column >= 0 {
            if column <= browser.lastColumn, !(browser.selectedRowIndexes(inColumn: column) ?? IndexSet()).contains(row) {
                select([row], inColumn: column)
                syncModel()
            }
            model.activatePane(paneID)
        }
        let menu = ContextMenuBuilder.menu(for: context.window.commandContext(paneID: paneID))
        // what was built — under e2e `menu(for:)` keeps the menu (`lastPopup`) instead of showing it (C1)
        lastMenu = ContextMenuBuilder.lastPopup?.items.map { $0.isSeparatorItem ? "-" : $0.title } ?? []
        return menu
    }

    // MARK: NSBrowserDelegate — the items

    func rootItem(for browser: NSBrowser) -> Any? { folder(at: root).node }

    func browser(_ browser: NSBrowser, numberOfChildrenOfItem item: Any?) -> Int {
        let url = (item as? ColumnNode)?.url ?? root
        return folder(at: url).children.count
    }

    func browser(_ browser: NSBrowser, child index: Int, ofItem item: Any?) -> Any {
        let url = (item as? ColumnNode)?.url ?? root
        let children = folder(at: url).children
        // a column asks only for rows it was told about; never trap if a listing changed in between. (AppKit asks for child −1
        // when it is told to select a row its column does not have — measured on macOS 27: guard both ends.)
        return children.indices.contains(index) ? children[index] : ColumnNode(url: url.appendingPathComponent("…"), entry: nil)
    }

    func browser(_ browser: NSBrowser, isLeafItem item: Any?) -> Bool { (item as? ColumnNode)?.isLeaf ?? false }

    func browser(_ browser: NSBrowser, objectValueForItem item: Any?) -> Any? {
        guard let node = item as? ColumnNode else { return nil }
        guard let entry = node.entry else { return node.name }
        return ColumnRowText.make(name: node.name, icon: AppServices.shared.icons.icon(for: entry))
    }

    // MARK: NSBrowserDelegate — the preview column

    func browser(_ browser: NSBrowser, previewViewControllerForLeafItem item: Any) -> NSViewController? {
        guard let node = item as? ColumnNode, let entry = node.entry else { return nil }
        // asked again for the file already being previewed (a second click on its row): hand back the same controller
        if let existing = previewController, existing.entry.url == entry.url { return existing }
        previewController?.stopWork()
        let controller = ColumnPreviewViewController(entry: entry)
        previewController = controller
        return controller
    }

    // MARK: NSBrowserDelegate — type-select and dragging

    /// Typing a name (X14, `GridTypeSelect`): the focused column's rows searched like the list's — the first name that starts with
    /// what is typed, else the NEAREST name — and the row picked becomes the column's only selection, like a click.
    private func typeSelect(row: Int, inColumn column: Int) {
        guard column >= 0, column <= browser.lastColumn, row >= 0 else { return }
        select([row], inColumn: column)
        browser.scrollRowToVisible(row, inColumn: column)
        syncModel()
    }

    /// A row drags its file only from its icon or name, as everywhere (MS1). From the empty rest of the row the column's own
    /// table then selects the rows the pointer passes, and no file leaves by mistake.
    func browser(_ browser: NSBrowser, canDragRowsWith rowIndexes: IndexSet, inColumn column: Int, with event: NSEvent) -> Bool {
        let point = browser.convert(self.browser.pressLocation ?? event.locationInWindow, from: nil)
        var row = -1
        var found = -1
        let onRow = browser.getRow(&row, column: &found, for: point)
        guard onRow, found == column, row >= 0, let node = browser.item(atRow: row, inColumn: column) as? ColumnNode else { return true }
        let frame = browser.frame(ofRow: row, inColumn: column)
        let width = ColumnRowText.make(name: node.name, icon: NSImage()).size().width
        return point.x >= frame.minX + ColumnRowText.iconStart && point.x <= frame.minX + ColumnRowText.textInset + width
    }

    /// macOS 27's way to drag out of a browser: one pasteboard writer per row. The file itself, so a drag lands in Finder, Mail
    /// or a Terminal as a real file.
    @available(macOS 27.0, *)
    func browser(_ browser: NSBrowser, pasteboardWriterForRow row: Int, column: Int) -> (any NSPasteboardWriting)? {
        guard let node = browser.item(atRow: row, inColumn: column) as? ColumnNode else { return nil }
        draggedPaths = [node.url.path]
        return node.url as NSURL
    }

    /// Before macOS 27: the files themselves go on the pasteboard.
    func browser(_ browser: NSBrowser, writeRowsWith rowIndexes: IndexSet, inColumn column: Int, to pasteboard: NSPasteboard) -> Bool {
        let urls = rowIndexes.compactMap { (browser.item(atRow: $0, inColumn: column) as? ColumnNode)?.url as NSURL? }
        guard !urls.isEmpty else { return false }
        draggedPaths = urls.map { ($0 as URL).path }
        pasteboard.clearContents()
        return pasteboard.writeObjects(urls)
    }

    // MARK: NSBrowserDelegate — selection

    func browser(_ browser: NSBrowser, selectionIndexesForProposedSelection proposed: IndexSet, inColumn column: Int) -> IndexSet {
        // the user is changing the selection (mouse, arrows, type-select): let it settle, then tell the pane
        // a type-select over thousands of rows proposes every candidate row: tell the pane once, after the dust settles
        if !applying, !syncScheduled {
            syncScheduled = true
            DispatchQueue.main.async { [weak self] in
                self?.syncScheduled = false
                self?.syncModel()
            }
        }
        return proposed
    }

    // MARK: NSBrowserDelegate — column widths

    func browser(_ browser: NSBrowser, shouldSizeColumn columnIndex: Int, forUserResize: Bool, toWidth suggested: CGFloat) -> CGFloat {
        forUserResize ? CGFloat(ColumnWidths.clamp(Double(suggested))) : CGFloat(widths.width(at: columnIndex))
    }

    func browserColumnConfigurationDidChange(_ notification: Notification) {
        guard !applying, browser.isLoaded, browser.lastColumn >= 0 else { return }
        widths.record((0...browser.lastColumn).map { Double(browser.width(ofColumn: $0)) })
        ColumnWidthsStore.save(widths)
        placeMessage()
    }

    // MARK: test state

    /// Where the grab handle at the foot of a column's right edge is, in window coordinates (origin top-left): where a test
    /// presses to resize the column.
    private func resizeHandle(ofColumn index: Int) -> [String: Double] {
        let frame = browser.frame(ofColumn: index)
        let point = NSPoint(x: frame.maxX - 7, y: browser.isFlipped ? frame.maxY - 7 : frame.minY + 7)
        let inWindow = browser.convert(point, to: nil)
        return ["x": inWindow.x, "y": (browser.window?.frame.height ?? 0) - inWindow.y]
    }

    /// Where the rename field is, in the window's top-left coordinates (the accessibility tree does not reach into the browser).
    private var renameFrame: Any {
        guard let field = renameField, field.window != nil else { return NSNull() }
        let r = field.convert(field.bounds, to: nil)
        let height = field.window?.frame.height ?? 0
        return ["x": r.minX, "y": height - r.maxY, "width": r.width, "height": r.height]
    }

    /// The folder column `column` lists, if it is one of ours: not a column past the last one (AppKit raises for that), not the
    /// preview of a file (a leaf lists nothing — asking would start a listing of a file), not a folder nobody listens to.
    private func listedFolder(inColumn column: Int) -> ColumnFolder? {
        guard browser.isLoaded, column >= 0, column <= browser.lastColumn,
            let parent = browser.parentForItems(inColumn: column) as? ColumnNode, !parent.isLeaf
        else { return nil }
        return folders[parent.url]
    }

    /// The column, row and entry that show `url` (rename in place, Quick Look's zoom). Every column is asked for afresh — never one
    /// past `lastColumn` — and the row is our listing's, which the browser's column is reloaded together with.
    func place(of url: URL) -> (column: Int, row: Int, entry: FileEntry)? {
        guard browser.isLoaded else { return nil }
        let parent = url.deletingLastPathComponent().fileNormalized
        var column = 0
        while column <= browser.lastColumn {
            if let node = browser.parentForItems(inColumn: column) as? ColumnNode, node.url == parent, !node.isLeaf {
                let listed = folder(at: parent)
                guard let row = listed.row(of: url), let entry = listed.entry(of: url),
                    row < columnTable(column)?.numberOfRows ?? listed.children.count
                else { return nil }
                return (column, row, entry)
            }
            column += 1
        }
        return nil
    }

    func e2eRowCount(inColumn column: Int) -> Int { listedFolder(inColumn: column)?.children.count ?? 0 }

    func e2eName(ofRow row: Int, inColumn column: Int) -> (identifier: String, label: String)? {
        guard let children = listedFolder(inColumn: column)?.children, row >= 0 else { return nil }
        guard row < children.count else { return nil }
        return ("entry:\(children[row].url.path)", children[row].name)
    }

    var testState: [String: Any] {
        let plan = currentPlan()
        let columns: [[String: Any]] = plan.columns.enumerated().map { index, column in
            [
                "folder": column.folder.path,
                "names": folder(at: column.folder).entries.map(\.name),
                "selected": column.selected.map(\.lastPathComponent),
                "width": Double(browser.width(ofColumn: index)),
                "resizeHandle": resizeHandle(ofColumn: index),
            ]
        }
        var preview: Any = NSNull()
        if let p = previewController, p.view.window != nil {
            preview = p.testState
        }
        return ["dragged": draggedPaths, "menu": lastMenu, "renameField": renameFrame, "reloads": reloads, "hidesPreviewPane": AppRegistry.shared.view(for: "column")?.hidesPreviewPane ?? false, "root": root.path, "columns": columns, "preview": preview, "savedWidths": widths.widths, "message": message.superview == nil ? NSNull() : message.stringValue as Any]
    }
}

/// The column views that exist (the test driver reports them).
/// The root of a column view whose pane's folder cannot be listed (R1: the unreadable-folder state takes over the pane's view while that
/// lasts, so this view is torn down). The column view that comes back for the pane — access was given, or the pane stepped to a folder
/// above the dead one — takes the root up again while the path is still inside it, so the columns to the left are not lost.
/// Parked only when the view goes away while the listing is failed, and only for 30 s: a view switch long after starts over from the pane's folder.
@MainActor
enum ColumnRoots {
    private static var parked: [PaneID: (root: URL, at: Date)] = [:]
    private static let lifetime: TimeInterval = 30

    static func park(_ root: URL, for pane: PaneID) {
        // a pane that was closed while its root waited never comes for it: stale entries go when the next one is parked
        let now = Date()
        parked = parked.filter { now.timeIntervalSince($0.value.at) < lifetime }
        parked[pane] = (root, now)
    }

    /// The parked root for `pane`, if it is fresh and `path` is its folder or below it (it is used up).
    static func take(for pane: PaneID, path: URL) -> URL? {
        guard let entry = parked.removeValue(forKey: pane), Date().timeIntervalSince(entry.at) < lifetime else { return nil }
        let kept = ColumnLayout.root(keeping: entry.root, for: path)
        return kept == entry.root.fileNormalized ? kept : nil
    }
}

enum ColumnViews {
    private static var all: [Weak] = []
    private final class Weak { weak var controller: ColumnViewController?; init(_ c: ColumnViewController) { controller = c } }

    static func add(_ controller: ColumnViewController) {
        all.removeAll { $0.controller == nil }
        all.append(Weak(controller))
    }

    /// The column view of the focused window's active pane, if it shows one.
    static var active: ColumnViewController? {
        guard let window = AppServices.shared.windows.focused else { return nil }
        let id = window.context.model.activePane.id
        return all.compactMap(\.controller).first { $0.paneID == id && $0.view.window != nil }
    }
}

/// The widths of the columns, by depth, in the `column-view` settings namespace.
enum ColumnWidthsStore {
    static let namespace = "column-view"

    static func load() -> ColumnWidths {
        AppServices.shared.settings.get(namespace, fallback: ColumnWidths())
    }

    static func save(_ widths: ColumnWidths) {
        try? AppServices.shared.settings.set(namespace, widths)
    }
}

// MARK: folder icons (X16)

extension ColumnViewController: FolderIconSurface {
    /// Every folder a column lists (each already has its own listing; the icons of THEIR child folders need a watcher for changes inside).
    var folderIconParents: [URL] { Array(folders.keys) }

    var folderIconPoints: CGFloat { ColumnRowText.iconSize }

    /// The folders of every column with the icon the browser's row holds (the picture inside the row's attributed string).
    var shownFolderIcons: [(path: String, image: NSImage?)] {
        guard browser.isLoaded, browser.lastColumn >= 0 else { return [] }
        var out: [(path: String, image: NSImage?)] = []
        for index in 0...browser.lastColumn {
            guard let parent = browser.parentForItems(inColumn: index) as? ColumnNode, let listed = folders[parent.url], let table = columnTable(index)
            else { continue }
            let rows = table.rows(in: table.visibleRect)
            for row in rows.location..<(rows.location + rows.length) where row < listed.entries.count {
                let entry = listed.entries[row]
                // a column is cell-based: the cell it would draw the row with, asked of the data source now
                guard FolderIcons.shared.applies(to: entry), let cell = browser.loadedCell(atRow: row, column: index) as? NSCell else { continue }
                out.append((entry.url.path, Self.rowIcon(in: cell)))
            }
        }
        return out
    }

    /// The icon attachment of the attributed string a column row draws.
    private static func rowIcon(in cell: NSCell) -> NSImage? {
        let value = cell.attributedStringValue
        guard value.length > 0 else { return nil }
        return (value.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)?.image
    }

    /// Quick Look's folder icons arrived: redraw those rows only. A column is a table the browser owns (item mode has no cell to reload
    /// by item), so the rows are found in it and asked for again — the column keeps its scroll offset and its selection.
    func folderIconsChanged(_ paths: Set<String>) {
        guard browser.isLoaded, browser.lastColumn >= 0 else { return }
        applying = true
        defer { applying = false }
        for index in 0...browser.lastColumn {
            guard let parent = browser.parentForItems(inColumn: index) as? ColumnNode, let listed = folders[parent.url],
                let table = columnTable(index)
            else { continue }
            var rows = IndexSet()
            for path in paths {
                if let row = listed.row(of: URL(fileURLWithPath: path).fileNormalized), row < table.numberOfRows { rows.insert(row) }
            }
            if !rows.isEmpty { table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integersIn: 0..<max(1, table.numberOfColumns))) }
        }
    }
}
