import AppKit
import SuperExplorerCore

/// The details list of one pane: an `NSTableView` (view-based, virtualised — only the rows on screen exist) over the
/// pane's `PaneEntries`. The model is the source of truth: selection and rows are pushed into the table whenever the model
/// changes, and what the user does in the table (click, arrows, ⌘/⇧) is pushed back into the model.
final class ListViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, FocusableContent {
    private enum Column {
        static let name = NSUserInterfaceItemIdentifier("name")
        static let date = NSUserInterfaceItemIdentifier("date")
        static let kind = NSUserInterfaceItemIdentifier("kind")
        static let size = NSUserInterfaceItemIdentifier("size")
    }

    private let context: PaneContext
    private let scrollView = NSScrollView()
    private let table = ListTableView()
    private let message = NSTextField(labelWithString: "")
    private var entries: [FileEntry] = []
    private var rowByURL: [URL: Int] = [:]
    private var applyingModel = false
    private var loop: ObservationLoop?

    var focusTarget: NSView { table }

    init(context: PaneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: setup

    override func loadView() {
        func column(_ id: NSUserInterfaceItemIdentifier, _ title: String, width: CGFloat, min: CGFloat, align: NSTextAlignment = .left) -> NSTableColumn {
            let c = NSTableColumn(identifier: id)
            c.title = title
            c.headerCell.alignment = align
            c.width = width
            c.minWidth = min
            c.resizingMask = [.userResizingMask, .autoresizingMask]
            return c
        }
        let name = column(Column.name, String(localized: "Name"), width: 400, min: Metrics.nameColumnMinWidth)
        let date = column(Column.date, String(localized: "Date Modified"), width: Metrics.dateColumnWidth, min: 100)
        let kind = column(Column.kind, String(localized: "Kind"), width: Metrics.kindColumnWidth, min: 80)
        let size = column(Column.size, String(localized: "Size"), width: Metrics.sizeColumnWidth, min: 60, align: .right)
        for c in [name, date, kind, size] { table.addTableColumn(c) }
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle

        // stock `.inset` list (Finder's), stock header, system selection highlight, system colours
        table.style = .inset
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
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

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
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

    override func viewDidLoad() {
        super.viewDidLoad()
        loop = ObservationLoop { [weak self] in self?.applyModel() }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(table)
    }

    // MARK: model → table

    private func applyModel() {
        guard let pane = context.model.pane(context.paneID) else { return }
        let paneEntries = context.model.paneEntries(context.paneID)
        let newEntries = paneEntries.entries
        let loadState = paneEntries.loadState
        let selection = pane.selection
        applyingModel = true
        defer { applyingModel = false }

        if newEntries != entries {
            entries = newEntries
            rowByURL = Dictionary(uniqueKeysWithValues: entries.enumerated().map { ($1.url, $0) })
            let renaming = InlineRename.suspend()  // a rename in progress survives the reload (F1)
            table.reloadData()
            if let renaming { InlineRename.resume(renaming, on: nameField(for: renaming.url)) }
        }

        // rows the model selects → the table (scrolling the first one into view when the model, not the user, moved it)
        let wanted = IndexSet(selection.compactMap { rowByURL[$0] })
        if wanted != table.selectedRowIndexes {
            table.selectRowIndexes(wanted, byExtendingSelection: false)
            if let first = wanted.first { table.scrollRowToVisible(first) }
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

    private func pushSelection(_ rows: IndexSet) {
        let urls = rows.compactMap { $0 < entries.count ? entries[$0].url : nil }
        context.model.setSelection(context.paneID, urls)
        context.model.activatePane(context.paneID)
    }

    @objc private func openClickedRow() {
        guard table.clickedRow >= 0 else { return }
        pushSelection(table.selectedRowIndexes)
        CommandDispatcher.shared.run(commandID: "file.open", in: context.window.commandContext(paneID: context.paneID))
    }

    private func contextMenu(row: Int) -> NSMenu? {
        ContextMenuBuilder.menu(for: context.window.commandContext(paneID: context.paneID))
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
        guard let column = tableColumn, row < entries.count else { return nil }
        let entry = entries[row]
        switch column.identifier {
        case Column.name:
            let cell = (tableView.makeView(withIdentifier: Column.name, owner: nil) as? NameCellView) ?? NameCellView()
            cell.identifier = Column.name
            cell.configure(with: entry, icon: AppServices.shared.icons.icon(for: entry))
            return cell
        case Column.date:
            return textCell(tableView, Column.date, Formatting.dateText(for: entry), .left)
        case Column.kind:
            return textCell(tableView, Column.kind, entry.kind, .left)
        case Column.size:
            return textCell(tableView, Column.size, Formatting.sizeText(for: entry), .right)
        default:
            return nil
        }
    }

    private func textCell(_ table: NSTableView, _ id: NSUserInterfaceItemIdentifier, _ text: String, _ alignment: NSTextAlignment) -> TextCellView {
        let cell = (table.makeView(withIdentifier: id, owner: nil) as? TextCellView) ?? TextCellView()
        cell.identifier = id
        cell.configure(text: text, alignment: alignment)
        return cell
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
