import AppKit
import SuperExplorerCore

/// The details list of one pane: a view-based `NSTableView` (virtualised — only the rows on screen exist) over the pane's
/// `PaneEntries`. The model is the source of truth: rows, selection, sort and columns are pushed into the table whenever the
/// model (or the list settings) change, and what the user does in the table — click, arrows, ⌘ / ⇧, a header click, a column
/// drag, a selection rectangle — is pushed back.
///
/// The controller is split by concern, one file each, so that stories that add a seam (N1 scroll state, F1 rename in place)
/// edit their own part:
/// - this file: setup, model → table, table → model, the cells;
/// - `ListViewController+Columns`: layout, header menu, fit to content, persistence;
/// - `ListViewController+Handle`: the `ListViewHandle` API (scroll state, reveal, row styles);
/// - `ListTableView`: the table, the selection rectangle, the header.
final class ListViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, FocusableContent {
    static let fillerID = NSUserInterfaceItemIdentifier("filler")

    let context: PaneContext
    let scrollView = NSScrollView()
    let table = ListTableView()
    let header = ListHeaderView()
    let message = NSTextField(labelWithString: "")
    var entries: [FileEntry] = []
    /// URL → row of `entries` (the pane's `PaneEntries.index` for exactly these rows): the model's selection becomes rows with one
    /// lookup per selected item.
    private var rowIndex: EntryIndex?
    /// One `NSTableColumn` per `ListColumnID` (hidden ones included) + the filler that takes the space the columns leave.
    var columns: [ListColumnID: NSTableColumn] = [:]
    var applyingModel = false
    var applyingLayout = false
    var loop: ObservationLoop?
    /// The folder `entries` were laid out for (a different one reloads instead of diffing).
    var appliedPath: URL?
    // what the table last told the model — the table's selection is trusted over the model's while they agree
    var lastPushedRows = IndexSet()
    var lastPushedURLs: [URL] = []
    var anchorRow: Int?
    var needsSelectionRestore = false
    private var clipObserver: NSObjectProtocol?
    private var insetsObserver: NSKeyValueObservation?
    private var scrollObserver: NSObjectProtocol?
    /// How the rows were last brought up to date — a refresh that touched a few files should be a diff, not a reload (e2e checks).
    private(set) var diffUpdates = 0
    private(set) var reloads = 0
    /// Back / Forward bring a folder back where it was left (N1); every other folder starts at the top.
    var restoration = ScrollRestoration()
    /// That first scroll, while the list has no room yet (`applyWaitingScroll`).
    var waitingScroll: ScrollRestoration.Pending?
    var waitingScrollEnds = false

    var focusTarget: NSView { table }

    init(context: PaneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: setup

    override func loadView() {
        for id in ListColumnID.allCases {
            let column = makeColumn(id)
            columns[id] = column
            table.addTableColumn(column)
        }
        // the filler takes whatever width the columns leave, so the table always fills the window (a press on the blank part to
        // the right of the last column is a press on the table: it deselects, it draws a rectangle) and no real column stretches
        let filler = NSTableColumn(identifier: Self.fillerID)
        filler.title = ""
        filler.minWidth = 0
        filler.width = 0
        filler.maxWidth = 100_000
        filler.resizingMask = .autoresizingMask
        filler.isEditable = false
        table.addTableColumn(filler)
        // the filler is fitted by hand (`fitFiller`): the table's own autoresizing does not know about the sidebar inset
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.allowsColumnReordering = true
        table.allowsColumnResizing = true
        table.allowsColumnSelection = false

        // stock `.inset` list (Finder's), stock header, system selection highlight, system colours
        table.style = .inset
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.allowsTypeSelect = false  // X14: type-to-select is `GridTypeSelect`'s, below
        table.typeSelectEntries = { [weak self] in self?.entries ?? [] }
        table.onTypeSelect = { [weak self] row in self?.typeSelect(row) }
        table.usesAlternatingRowBackgroundColors = false
        table.gridStyleMask = []
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClickedRow)
        table.setAccessibilityIdentifier("list")
        table.setAccessibilityLabel(String(localized: "Files"))
        table.menuProvider = { [weak self] row in self?.contextMenu(row: row) }
        table.marqueeDidEnd = { [weak self] rows in self?.pushSelection(rows) }
        table.doubleClicked = { [weak self] _ in self?.openSelection() }

        header.menuProvider = { [weak self] in self?.headerMenu() }
        header.fitColumn = { [weak self] index in self?.fit(columnAt: index) }
        table.headerView = header
        // the folder's columns before the first draw: no wide table that shrinks a moment later
        syncLayout(to: ListSettingsStore.shared.settings.columns(for: context.pane.path.path))

        table.dragDrop = TableDragDrop(table: table, context: context) { [weak self] in self?.entries ?? [] }  // D1

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = true

        message.font = Metrics.bodyFont
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.lineBreakMode = .byWordWrapping
        message.maximumNumberOfLines = 3
        message.translatesAutoresizingMaskIntoConstraints = false
        message.isHidden = true
        message.setAccessibilityIdentifier("list-message")

        let root = NSView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scrollView)
        root.addSubview(message)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            message.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -40),
        ])
        view = root
    }

    private func makeColumn(_ id: ListColumnID) -> NSTableColumn {
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id.rawValue))
        column.title = id.title
        column.headerCell.alignment = id.isRightAligned ? .right : .left
        column.width = id.defaultWidth
        column.minWidth = id.minWidth
        column.maxWidth = 4000
        column.resizingMask = .userResizingMask
        if let key = id.sortKey {
            // the direction of the first click on the header: A → Z, but newest / biggest first (Finder)
            column.sortDescriptorPrototype = NSSortDescriptor(key: id.rawValue, ascending: SortSpec.firstClick(on: key).ascending)
        }
        return column
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        ListViews.register(self)
        FolderIconSurfaces.shared.register(self)  // X16: folder icons arrive after the first paint
        // the visible width changes when the vertical scroller comes and goes (a folder that outgrew the window), without the
        // controller's own view changing size: the filler column has to follow
        scrollView.contentView.postsFrameChangedNotifications = true
        clipObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.fitFiller()
                self?.visibleRowsMayHaveChanged()
            }
        }
        // scrolling: FS1 measures the folders on screen, and stops measuring the ones that scrolled away
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.visibleRowsMayHaveChanged() }
        }
        // the insets change without the clip view's frame doing so when a docked pane (the preview pane, P1) opens, closes or is
        // dragged: the list runs under it, so what is visible changes
        insetsObserver = scrollView.observe(\.contentInsets, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.fitFiller() }
        }
        loop = ObservationLoop { [weak self] in self?.applyModel() }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        fitFiller()  // the window was resized
        applyWaitingScroll()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        context.giveKeyboard(to: table)
    }

    // MARK: model → table

    private func applyModel() {
        guard let pane = context.model.pane(context.paneID) else { return }
        let paneEntries = context.model.paneEntries(context.paneID)
        let newEntries = paneEntries.entries
        let loadState = paneEntries.loadState
        let selection = pane.selection
        let wantedLayout = ListSettingsStore.shared.settings.columns(for: pane.path.path)
        applyingModel = true
        defer { applyingModel = false }

        restoration.folderChanged(to: pane.path, remembered: pane.rememberedScroll, viewMode: "list")
        if appliedPath != pane.path { waitingScroll = nil }  // it was the folder's before
        if newEntries != entries {
            updateRows(to: newEntries, in: pane.path)
            visibleRowsMayHaveChanged()
        }
        rowIndex = paneEntries.index  // for these very rows (`entries` is `newEntries` now)
        appliedPath = pane.path
        syncLayout(to: wantedLayout)
        syncSortDescriptor(to: pane.sort)
        syncSelection(to: selection, anchor: pane.anchor)
        if let step = restoration.settle(rowsAreIn: loadState != .loading || !newEntries.isEmpty) {
            waitingScroll = hasRoom ? nil : step
            applyScroll(step)
        }

        switch loadState {
        case .failed(let text, _):
            message.stringValue = text
            message.isHidden = false
        case .loaded where entries.isEmpty:
            message.stringValue = String(localized: "This folder is empty")
            message.isHidden = false
        default:
            message.isHidden = true
        }
    }

    /// Put `new` on screen. A refresh that added, removed or changed a few files updates just those rows (nothing flickers, the
    /// selection stays where it is); a different folder, or a re-sort that moved everything, reloads.
    private func updateRows(to new: [FileEntry], in path: URL) {
        let old = entries
        entries = new
        rowIndex = nil  // the caller hands over the index of the new rows
        var plan: ListDiff?
        if appliedPath == path, !old.isEmpty, !new.isEmpty, let diff = ListDiff.between(old, new),
            old.count - diff.removed.count + diff.inserted.count == new.count
        {
            plan = diff
        }
        // a rename in progress survives a rebuild of its cell (F1); rows inserted or removed around it keep their cells as they are
        let rebuildsCells = plan.map { !$0.changed.isEmpty } ?? true
        let renaming = rebuildsCells ? InlineRename.suspend() : nil
        defer { if let renaming { InlineRename.resume(renaming, on: nameField(for: renaming.url)) } }

        if let diff = plan {
            diffUpdates += 1
            table.beginUpdates()
            if !diff.removed.isEmpty { table.removeRows(at: IndexSet(diff.removed), withAnimation: []) }
            if !diff.inserted.isEmpty { table.insertRows(at: IndexSet(diff.inserted), withAnimation: []) }
            table.endUpdates()
            if !diff.changed.isEmpty {
                table.reloadData(forRowIndexes: IndexSet(diff.changed), columnIndexes: IndexSet(integersIn: 0..<table.numberOfColumns))
            }
            // the table moved its selection along with the rows; the model may disagree about which rows those are now
            lastPushedRows = table.selectedRowIndexes
            if !diff.removed.isEmpty || !diff.inserted.isEmpty { anchorRow = nil }
        } else {
            reloads += 1
            table.reloadData()  // clears the selection: it is put back from the model below
            needsSelectionRestore = true
            anchorRow = nil
        }
    }

    private func syncSortDescriptor(to spec: SortSpec) {
        guard let column = ListColumnID(sortKey: spec.key) else { return }
        if let current = table.sortDescriptors.first, current.key == column.rawValue, current.ascending == spec.ascending { return }
        table.sortDescriptors = [NSSortDescriptor(key: column.rawValue, ascending: spec.ascending)]
    }

    private func syncSelection(to selection: [URL], anchor: URL?) {
        if !needsSelectionRestore, selection == lastPushedURLs { return }
        let wanted = rows(of: selection)
        // What the folder does not list yet is selected when it comes: a file that was just renamed (the pane knows the new name before the
        // listing does) had no highlight any more, and ↓ went to the top of the list (X28). Until then the rows stay as they are.
        needsSelectionRestore = wanted.count < selection.count
        if wanted.isEmpty, !selection.isEmpty { return }
        lastPushedURLs = selection
        lastPushedRows = wanted
        anchorRow = anchor.flatMap { row(of: $0) } ?? wanted.last
        if wanted != table.selectedRowIndexes {
            table.selectRowIndexes(wanted, byExtendingSelection: false)
            // the model, not the user, moved the selection (Up, a pasted file…): bring it into view — unless Back / Forward is about
            // to put the list back where it was left (N1)
            if let first = wanted.first, !restoration.isPending { table.scrollRowToVisible(first) }
        }
    }

    /// The rows of `urls` among `entries` (the ones the list has).
    func rows(of urls: [URL]) -> IndexSet {
        if urls.isEmpty || entries.isEmpty { return [] }
        if RowSelection.isWholeList(urls, of: entries) { return IndexSet(integersIn: 0..<entries.count) }  // ⌘A
        if let rowIndex, rowIndex.count == entries.count { return rowIndex.rowSet(of: urls) }
        return RowSelection.rows(of: urls, in: entries)
    }

    func row(of url: URL) -> Int? {
        if let rowIndex, rowIndex.count == entries.count { return rowIndex.row(of: url) }
        return RowSelection.rows(of: [url], in: entries).first
    }

    // MARK: table → model

    /// Called synchronously while the user changes the selection (click, arrows, ⌘/⇧ — never for our own `selectRowIndexes`),
    /// BEFORE `tableViewSelectionDidChange`, which NSTableView posts later (after a double-click's action has already run).
    /// The model must never lag the table, or "open the selection" would open the previous one.
    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        pushSelection(proposed)
        return proposed
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !applyingModel else { return }
        pushSelection(table.selectedRowIndexes)
    }

    func pushSelection(_ rows: IndexSet) {
        if rows == lastPushedRows, !needsSelectionRestore {
            context.model.activatePane(context.paneID)
            return
        }
        let extending = table.handlingModifiers.contains(.shift) || (NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false)
        // the model keeps the anchor too: it is what a refresh or a re-sort cannot take away from a range that grows
        let previous = anchorRow ?? context.pane.anchor.flatMap { row(of: $0) }
        anchorRow = RowSelection.anchor(after: lastPushedRows, new: rows, previous: previous, extending: extending)
        let urls = RowSelection.urls(of: rows, in: entries)
        lastPushedRows = rows
        lastPushedURLs = urls
        let anchorURL = anchorRow.flatMap { $0 < entries.count ? entries[$0].url : nil }
        context.model.setSelection(context.paneID, urls, anchor: anchorURL, normalized: true)
        context.model.activatePane(context.paneID)
    }

    @objc private func openClickedRow() {
        guard table.clickedRow >= 0 else { return }
        openSelection()
    }

    private func openSelection() {
        pushSelection(table.selectedRowIndexes)
        CommandDispatcher.shared.run(commandID: "file.open", in: context.window.commandContext(paneID: context.paneID))
    }

    private func contextMenu(row: Int) -> NSMenu? {
        ContextMenuBuilder.menu(for: context.window.commandContext(paneID: context.paneID))
    }

    // MARK: sort (header clicks)

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !applyingModel, let descriptor = tableView.sortDescriptors.first, let key = descriptor.key,
            let column = ListColumnID(rawValue: key), let sortKey = column.sortKey
        else { return }
        context.model.setSort(context.paneID, SortSpec(sortKey, ascending: descriptor.ascending))
    }

    // MARK: type to select

    /// Typing a name (X14, `GridTypeSelect`): Finder jumps to the first name that starts with what is typed — ignoring case and
    /// accents ("resume" finds "Résumé.pdf"), from the top of the list each time — and, when none does, to the NEAREST name
    /// (`NameFolding.nearestMatch`). The row is the only one selected, goes to the model like a click and is the ⇧ anchor.
    private func typeSelect(_ row: Int) {
        guard row >= 0, row < entries.count else { return }
        // the next letter usually picks the row that is already selected (and the only one): nothing to push again — in a
        // 100,000-file folder every push is a main-thread stall
        if table.selectedRowIndexes == [row], anchorRow == row, context.model.activePane.id == context.paneID {
            table.scrollRowToVisible(row)
            return
        }
        applyingModel = true  // the table's own notification is not a second push
        table.selectRowIndexes([row], byExtendingSelection: false)
        applyingModel = false
        table.scrollRowToVisible(row)
        anchorRow = row
        lastPushedRows = [row]
        lastPushedURLs = [entries[row].url]
        context.model.setSelection(context.paneID, [entries[row].url], anchor: entries[row].url, normalized: true)
        context.model.activatePane(context.paneID)
    }

    // MARK: data source / delegate

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let rowView = (tableView.makeView(withIdentifier: id, owner: nil) as? EntryRowView) ?? EntryRowView()
        rowView.identifier = id
        guard row < entries.count else { return rowView }
        let entry = entries[row]
        rowView.entryURL = entry.url
        // every row carries `entry:<path>` (rules of the road: tests find rows by it)
        rowView.setAccessibilityIdentifier("entry:\(entry.url.path)")
        rowView.setAccessibilityLabel(entry.name)
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn, row < entries.count, let id = ListColumnID(rawValue: column.identifier.rawValue) else { return nil }
        let entry = entries[row]
        let style = ListViewHooks.shared.style(for: entry)
        if id == .name {
            let cell = (tableView.makeView(withIdentifier: column.identifier, owner: nil) as? NameCellView) ?? NameCellView()
            cell.identifier = column.identifier
            cell.configure(with: entry, icon: AppServices.shared.icons.icon(for: entry), style: style)
            return cell
        }
        let cell = (tableView.makeView(withIdentifier: column.identifier, owner: nil) as? TextCellView) ?? TextCellView()
        cell.identifier = column.identifier
        cell.configure(text: Self.text(for: id, of: entry, style: style), alignment: id.isRightAligned ? .right : .left, style: style)
        return cell
    }

    /// What a cell says: the row style's text for the column when a feature supplies one (T1's tags), else the entry's own.
    static func text(for column: ListColumnID, of entry: FileEntry, style: ListRowStyle) -> String {
        style.columnText[column] ?? text(for: column, of: entry)
    }

    static func text(for column: ListColumnID, of entry: FileEntry) -> String {
        func date(_ d: Date?) -> String { d.map { Formatting.formatDate($0) } ?? "" }
        switch column {
        case .name: return entry.name
        case .date: return date(entry.modified)
        case .created: return date(entry.created)
        case .opened: return date(entry.lastOpened)
        case .added: return date(entry.dateAdded)
        case .kind: return entry.kind
        case .size: return Formatting.sizeText(for: entry)
        case .tags: return ""  // T1 fills this column through a row style (`ListRowStyle.columnText`)
        }
    }
}

// MARK: rename in place (F1)

extension ListViewController: RenameableContent {
    /// Edit the name of the entry at `url` in its row: the name cell's text field becomes the editable field (`InlineRename`).
    /// A row that is not in the table yet (the folder was only just created and the listing is still catching up) is waited for.
    func beginRename(_ url: URL) { beginRename(url, attemptsLeft: 40) }

    /// The row that shows `url`. (Looked up in `entries` — the one thing every version of this list has — and only when a rename
    /// starts or the list reloads under one, so a walk of the list is fine.)
    private func renameRow(of url: URL) -> Int? {
        let wanted = url.fileNormalized
        return entries.firstIndex { $0.url == wanted }
    }

    /// The text field of `url`'s name cell, if the row exists.
    fileprivate func nameField(for url: URL) -> NSTextField? {
        guard let row = renameRow(of: url) else { return nil }
        let nameColumn = table.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))  // the name column's id, whoever makes the columns
        guard nameColumn >= 0 else { return nil }
        return (table.view(atColumn: nameColumn, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField
    }

    private func beginRename(_ url: URL, attemptsLeft: Int) {
        guard let row = renameRow(of: url) else {
            guard attemptsLeft > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.beginRename(url, attemptsLeft: attemptsLeft - 1) }
            return
        }
        table.scrollRowToVisible(row)
        guard let field = nameField(for: url) else { return }
        InlineRename.begin(field: field, entry: entries[row], restoreFocus: table, context: context)
    }
}

