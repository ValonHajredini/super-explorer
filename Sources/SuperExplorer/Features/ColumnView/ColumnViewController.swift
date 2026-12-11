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
    private var syncScheduled = false
    /// How often each folder's column was reloaded (the test driver reports it: a change must reload only the column it is in).
    private var reloads: [String: Int] = [:]
    /// What the last drag out of the browser put on the pasteboard (the test driver reports it).
    private var draggedPaths: [String] = []
    /// The text field laid over a row while it is renamed (`ColumnRename.swift`).
    var renameField: NSTextField?
    /// The titles of the menu the last right-click built (the test driver reports them: the real menu is modal).
    private var lastMenu: [String] = []

    var focusTarget: NSView { browser }

    init(context: PaneContext) {
        self.context = context
        self.root = context.pane.path.fileNormalized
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
        browser.goUp = { [weak self] in
            guard let self else { return }
            CommandDispatcher.shared.run(commandID: "go.enclosing", in: context.window.commandContext(paneID: paneID))
        }
        browser.menuProvider = { [weak self] row, column in self?.contextMenu(row: row, column: column) }
        browser.setAccessibilityIdentifier("column-view")
        browser.setAccessibilityLabel("Columns")
        browser.translatesAutoresizingMaskIntoConstraints = false

        message.font = Metrics.bodyFont
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.lineBreakMode = .byWordWrapping
        message.maximumNumberOfLines = 3
        message.translatesAutoresizingMaskIntoConstraints = false
        message.isHidden = true
        message.setAccessibilityIdentifier("column-view.message")

        let root = NSView()
        root.addSubview(browser)
        root.addSubview(message)
        NSLayoutConstraint.activate([
            // the content runs under the glass toolbar, sidebar and status bar: columns live in what they leave free
            browser.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor),
            browser.bottomAnchor.constraint(equalTo: root.safeAreaLayoutGuide.bottomAnchor),
            browser.leadingAnchor.constraint(equalTo: root.safeAreaLayoutGuide.leadingAnchor),
            browser.trailingAnchor.constraint(equalTo: root.safeAreaLayoutGuide.trailingAnchor),
            message.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -40),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        ColumnViews.add(self)
        applying = true
        browser.loadColumnZero()
        applying = false
        loop = ObservationLoop { [weak self] in self?.applyModel() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(browser)
    }

    deinit {
        MainActor.assumeIsolated {
            loop?.cancel()
            for folder in folders.values { folder.stop() }
        }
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
        if case .failed(let text, _) = state {
            message.stringValue = text
            message.isHidden = false
        } else {
            message.isHidden = true
        }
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
        defer { pruneFolders(keeping: wanted) }
        if !rootChanged, shown.matches(wanted) { return }
        apply(wanted, shown: shown, rebuild: rootChanged || shown.columns.first?.folder != wanted.columns.first?.folder)
    }

    private func plan(for pane: PaneState) -> ColumnPlan {
        var isFolder = false
        if pane.selection.count == 1, let only = pane.selection.first {
            isFolder = folders[pane.path.fileNormalized]?.entry(of: only)?.isDirectory ?? false
        }
        return ColumnPlan.make(root: root, path: pane.path, selection: pane.selection, selectionIsFolder: isFolder)
    }

    private func apply(_ wanted: ColumnPlan, shown: ColumnPlan, rebuild: Bool) {
        E2ETrace.note("apply rebuild=\(rebuild) wanted=\(wanted.columns.map { "\($0.folder.lastPathComponent):\($0.selected.map(\.lastPathComponent))" }) shown=\(shown.columns.map { "\($0.folder.lastPathComponent):\($0.selected.map(\.lastPathComponent))" })")
        applying = true
        defer { applying = false }
        if rebuild { browser.loadColumnZero() }
        for (index, column) in wanted.columns.enumerated() {
            guard index <= browser.lastColumn, let parent = browser.parentForItems(inColumn: index) as? ColumnNode,
                parent.url == column.folder
            else { break }
            let listed = folder(at: column.folder)
            let rows = IndexSet(column.selected.compactMap { listed.row(of: $0) })
            if (browser.selectedRowIndexes(inColumn: index) ?? IndexSet()) != rows { browser.selectRowIndexes(rows, inColumn: index) }
        }
        browser.scrollColumnToVisible(browser.lastColumn)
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
            let kept = (browser.selectedRowIndexes(inColumn: index) ?? IndexSet())
                .compactMap { (browser.item(atRow: $0, inColumn: index) as? ColumnNode)?.url }
            browser.reloadColumn(index)
            reloads[parent.url.path, default: 0] += 1
            let listed = folder(at: url)
            let rows = IndexSet(kept.compactMap { listed.row(of: $0) })
            if (browser.selectedRowIndexes(inColumn: index) ?? IndexSet()) != rows { browser.selectRowIndexes(rows, inColumn: index) }
        }
        applying = false
        refreshPreviews()
        reconcile()
        resumeRename(renaming)  // last: selecting rows in the browser takes the keyboard away from the field
    }

    /// The listing changed under the file being previewed (renamed contents, new size): show the new entry.
    private func refreshPreviews() {
        guard let previewController, let entry = nodes.existing(previewController.entry.url)?.entry else { return }
        previewController.update(entry)
    }

    // MARK: browser → model

    @objc private func browserClicked(_ sender: Any?) {
        E2ETrace.note("action click; plan=\(currentPlan().columns.map { "\($0.folder.lastPathComponent):\($0.selected.map(\.lastPathComponent))" })")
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
            if !(browser.selectedRowIndexes(inColumn: column) ?? IndexSet()).contains(row) {
                browser.selectRowIndexes([row], inColumn: column)
                syncModel()
            }
            model.activatePane(paneID)
        }
        let menu = ContextMenuBuilder.menu(for: context.window.commandContext(paneID: paneID))
        lastMenu = menu?.items.map { $0.isSeparatorItem ? "-" : $0.title } ?? []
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
        // a column asks only for rows it was told about; never trap if a listing changed in between
        return index < children.count ? children[index] : ColumnNode(url: url.appendingPathComponent("…"), entry: nil)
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
        E2ETrace.note("preview requested for \(node.name); have \(previewController?.entry.name ?? "none")")
        // asked again for the file already being previewed (a second click on its row): hand back the same controller
        if let existing = previewController, existing.entry.url == entry.url { return existing }
        let controller = ColumnPreviewViewController(entry: entry)
        previewController = controller
        return controller
    }

    // MARK: NSBrowserDelegate — type-select and dragging

    func browser(_ browser: NSBrowser, typeSelectStringForRow row: Int, inColumn column: Int) -> String? {
        (browser.item(atRow: row, inColumn: column) as? ColumnNode)?.name
    }

    func browser(_ browser: NSBrowser, canDragRowsWith rowIndexes: IndexSet, inColumn column: Int, with event: NSEvent) -> Bool { true }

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
        E2ETrace.note("proposed c\(column) \(Array(proposed)) applying=\(applying)")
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

    func e2eRowCount(inColumn column: Int) -> Int {
        (browser.parentForItems(inColumn: column) as? ColumnNode).map { folder(at: $0.url).children.count } ?? 0
    }

    func e2eName(ofRow row: Int, inColumn column: Int) -> (identifier: String, label: String)? {
        guard let parent = browser.parentForItems(inColumn: column) as? ColumnNode else { return nil }
        let children = folder(at: parent.url).children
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
        return ["dragged": draggedPaths, "menu": lastMenu, "renameField": renameFrame, "reloads": reloads, "hidesPreviewPane": AppRegistry.shared.view(for: "column")?.hidesPreviewPane ?? false, "root": root.path, "columns": columns, "preview": preview, "savedWidths": widths.widths]
    }
}

/// The column views that exist (the test driver reports them).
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
