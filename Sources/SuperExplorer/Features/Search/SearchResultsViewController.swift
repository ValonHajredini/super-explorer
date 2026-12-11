import AppKit
import SuperExplorerCore

/// What a pane shows while it searches (the `paneOverrides` contribution): the hits in a stock `.inset` table — Name with its icon
/// and the match marked, the folder it is in (relative to the folder that was searched), Date Modified, Kind, Size — under a line
/// that says how many were found ("12 results in Downloads + subfolders").
///
/// The rows are the list's own: `EntryRowView` (selection highlight, cut dimming), `ListTableView` (first click, the right-click
/// menu from the `contextMenuItems` contributions), `TextCellView`, the same `entry:<path>` identifiers. The selection goes into the
/// model like the list's, and `PaneEntries` carries the hits (`SearchStore` sets them), so Open, Copy, Cut, Quick Look and the
/// status bar work without knowing it is a search.
final class SearchResultsViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, FocusableContent {
    private enum Column {
        static let name = NSUserInterfaceItemIdentifier("name")
        static let folder = NSUserInterfaceItemIdentifier("folder")
        static let date = NSUserInterfaceItemIdentifier("date")
        static let kind = NSUserInterfaceItemIdentifier("kind")
        static let size = NSUserInterfaceItemIdentifier("size")
    }

    private let context: PaneContext
    private let scrollView = NSScrollView()
    private let table = ListTableView()
    private lazy var scopeBar = SearchScopeBar(context: context)
    private let summary = NSTextField(labelWithString: "")
    private let spinner = NSProgressIndicator()
    private let message = NSTextField(wrappingLabelWithString: "")
    private let footer = NSStackView()
    private let footerNote = NSTextField(labelWithString: "")
    private let footerButton = NSButton(title: "", target: nil, action: nil)
    private var hits: [SearchHit] = []
    private var query = ""
    private var scope: SearchScope = .subfolders
    private var rowByURL: [URL: Int] = [:]
    private var applyingModel = false
    private var appliedSortToTable = false
    private var replacedSeen = 0
    private var loop: ObservationLoop?

    var focusTarget: NSView { table }

    init(context: PaneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: setup

    override func loadView() {
        func column(_ id: NSUserInterfaceItemIdentifier, _ title: String, width: CGFloat, min: CGFloat, sort: SearchColumn, align: NSTextAlignment = .left) -> NSTableColumn {
            let c = NSTableColumn(identifier: id)
            c.title = title
            c.headerCell.alignment = align
            c.width = width
            c.minWidth = min
            c.resizingMask = [.userResizingMask, .autoresizingMask]
            // a click on the header sorts by the column (relevance until one is clicked)
            c.sortDescriptorPrototype = NSSortDescriptor(key: sort.rawValue, ascending: true)
            return c
        }
        let columns = [
            column(Column.name, String(localized: "Name"), width: 260, min: Metrics.nameColumnMinWidth, sort: .name),
            column(Column.folder, String(localized: "Folder"), width: 180, min: 90, sort: .folder),
            column(Column.date, String(localized: "Date Modified"), width: Metrics.dateColumnWidth, min: 100, sort: .dateModified),
            column(Column.kind, String(localized: "Kind"), width: Metrics.kindColumnWidth, min: 80, sort: .kind),
            column(Column.size, String(localized: "Size"), width: Metrics.sizeColumnWidth, min: 60, sort: .size, align: .right),
        ]
        for c in columns { table.addTableColumn(c) }
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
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
        table.setAccessibilityIdentifier("search-results")
        table.setAccessibilityLabel(String(localized: "Search results"))
        table.menuProvider = { [weak self] row in
            // no background menu here (New Folder would make one in the folder that was searched, out of sight)
            guard row >= 0, let self else { return nil }
            return ContextMenuBuilder.menu(for: context.window.commandContext(paneID: context.paneID))
        }

        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        // the content runs under the floating sidebar: the scroll view insets itself by the safe area, the strips above anchor to it
        scrollView.automaticallyAdjustsContentInsets = true
        scrollView.drawsBackground = false

        summary.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summary.textColor = .secondaryLabelColor
        summary.lineBreakMode = .byTruncatingTail
        summary.setSearchIdentifier("search.summary")
        // the lines above and below the list truncate in a narrow window instead of pushing it wider
        summary.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityLabel(String(localized: "Searching"))
        let strip = NSStackView(views: [summary, spinner])
        strip.orientation = .horizontal
        strip.spacing = 6
        strip.alignment = .centerY
        strip.edgeInsets = NSEdgeInsets(top: 4, left: 16, bottom: 4, right: 16)

        message.font = Metrics.bodyFont
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.maximumNumberOfLines = 3
        message.isHidden = true
        message.setSearchIdentifier("search.message")

        footerNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        footerNote.textColor = .secondaryLabelColor
        footerNote.lineBreakMode = .byTruncatingTail
        footerNote.setSearchIdentifier("search.footer-note")
        footerNote.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        footerButton.isBordered = false
        footerButton.contentTintColor = .linkColor
        footerButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        footerButton.target = self
        footerButton.action = #selector(searchThisMac)
        footerButton.setSearchIdentifier("search.search-mac")
        footer.setViews([footerNote, footerButton], in: .center)
        footer.orientation = .horizontal
        footer.spacing = 6
        footer.edgeInsets = NSEdgeInsets(top: 4, left: 16, bottom: 4, right: 16)
        footer.isHidden = true

        let root = NSView()
        for v in [scopeBar, strip, scrollView, message, footer] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        let guide = root.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            // under the toolbar and beside the sidebar (the content runs under both): the scope bar, then the count line, then the list
            scopeBar.topAnchor.constraint(equalTo: guide.topAnchor),
            scopeBar.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            scopeBar.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            strip.topAnchor.constraint(equalTo: scopeBar.bottomAnchor),
            strip.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            strip.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: strip.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: guide.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            message.centerXAnchor.constraint(equalTo: guide.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -40),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        loop = ObservationLoop { [weak self] in self?.applyModel() }
    }

    // NOTE: unlike the list, the results never take the keyboard when they appear — the search field has it, the user is typing.

    // MARK: model → table

    private func applyModel() {
        guard let pane = context.model.pane(context.paneID) else { return }
        let session = context.window.search.session(for: context.paneID)
        let selection = pane.selection
        let newHits = session?.ordered ?? []
        applyingModel = true
        defer { applyingModel = false }

        query = session?.query ?? ""
        scope = session?.scope ?? .subfolders
        // the folder column says where a hit is: inside the folder that was searched, or — on this Mac — its place on the disk
        if let folderColumn = table.tableColumn(withIdentifier: Column.folder) {
            let title = scope == .mac ? String(localized: "Location") : String(localized: "Folder")
            if folderColumn.title != title { folderColumn.title = title }
        }
        if newHits != hits {
            hits = newHits
            rowByURL = Dictionary(newHits.enumerated().map { ($1.entry.url, $0) }, uniquingKeysWith: { first, _ in first })
            table.reloadData()
        }
        if let session, session.replacedCount != replacedSeen {
            replacedSeen = session.replacedCount
            table.scrollRowToVisible(0)  // a new walk's results start from the top
        }
        // the header shows the sort the session has (and nothing while it is relevance)
        if let session { syncSortIndicator(session.sort) }

        let wanted = IndexSet(selection.compactMap { rowByURL[$0] })
        if wanted != table.selectedRowIndexes {
            table.selectRowIndexes(wanted, byExtendingSelection: false)
            if let first = wanted.first { table.scrollRowToVisible(first) }
        }
        showStatus(session)
    }

    private func showStatus(_ session: SearchSession?) {
        guard let session else {
            summary.stringValue = ""
            spinner.stopAnimation(nil)
            message.isHidden = true
            footer.isHidden = true
            return
        }
        let summaryData = session.summary
        let total = summaryData?.total ?? session.hits.count
        let header = SearchLabels.header(total: total, truncated: summaryData?.truncated ?? false, rootName: session.rootName, scope: session.scope)
        summary.stringValue = session.folderFilter.map { SearchLabels.filtered(header: header, shown: session.ordered.count, folder: $0) } ?? header
        if session.status == .done { spinner.stopAnimation(nil) } else { spinner.startAnimation(nil) }

        if session.hits.isEmpty && !session.isStale {
            message.stringValue =
                session.status == .done
                ? SearchLabels.nothingFound(query: session.query, rootName: session.rootName, scope: session.scope)
                : String(localized: "Searching…")
            message.isHidden = false
        } else {
            message.isHidden = true
        }

        var note = ""
        if session.status == .done, summaryData?.truncated == true { note = SearchLabels.cappedNote(shown: summaryData?.total ?? 0) }
        let canWiden = session.status == .done && session.scope != .mac
        footerNote.stringValue = canWiden ? (note.isEmpty ? String(localized: "Not finding it?") : note + " " + String(localized: "Not finding it?")) : note
        footerNote.isHidden = footerNote.stringValue.isEmpty
        footerButton.title = String(localized: "Search This Mac")
        footerButton.isHidden = !canWiden
        footer.isHidden = footerNote.isHidden && footerButton.isHidden
    }

    private func syncSortIndicator(_ sort: SearchSort?) {
        let want = sort.map { [NSSortDescriptor(key: $0.column.rawValue, ascending: $0.ascending)] } ?? []
        let have = table.sortDescriptors
        if have.map({ "\($0.key ?? "")\($0.ascending)" }) != want.map({ "\($0.key ?? "")\($0.ascending)" }) {
            appliedSortToTable = true
            table.sortDescriptors = want
            appliedSortToTable = false
        }
    }

    // MARK: table → model

    func tableView(_ tableView: NSTableView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]) {
        guard !appliedSortToTable, let first = table.sortDescriptors.first, let key = first.key, let column = SearchColumn(rawValue: key) else { return }
        context.window.search.session(for: context.paneID)?.sort = SearchSort(column, ascending: first.ascending)
    }

    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        pushSelection(proposed)
        return proposed
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        guard !applyingModel else { return }
        pushSelection(table.selectedRowIndexes)
    }

    private func pushSelection(_ rows: IndexSet) {
        let urls = rows.compactMap { $0 < hits.count ? hits[$0].entry.url : nil }
        context.model.setSelection(context.paneID, urls)
        context.model.activatePane(context.paneID)
    }

    @objc private func openClickedRow() {
        guard table.clickedRow >= 0 else { return }
        pushSelection(table.selectedRowIndexes)
        CommandDispatcher.shared.run(commandID: "file.open", in: context.window.commandContext(paneID: context.paneID))
    }

    @objc private func searchThisMac() {
        CommandDispatcher.shared.run(commandID: "search.scope.mac", in: context.window.commandContext(paneID: context.paneID))
    }

    // MARK: data source / delegate

    func numberOfRows(in tableView: NSTableView) -> Int { hits.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let id = NSUserInterfaceItemIdentifier("row")
        let rowView = (tableView.makeView(withIdentifier: id, owner: nil) as? EntryRowView) ?? EntryRowView()
        rowView.identifier = id
        guard row < hits.count else { return rowView }
        let entry = hits[row].entry
        rowView.entryURL = entry.url
        rowView.setAccessibilityIdentifier("entry:\(entry.url.path)")
        rowView.setAccessibilityLabel(entry.name)
        return rowView
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let column = tableColumn, row < hits.count else { return nil }
        let hit = hits[row]
        let entry = hit.entry
        switch column.identifier {
        case Column.name:
            let cell = (tableView.makeView(withIdentifier: Column.name, owner: nil) as? MarkedTextCellView) ?? MarkedTextCellView(hasIcon: true, secondary: false)
            cell.identifier = Column.name
            cell.configure(text: entry.name, query: query, icon: AppServices.shared.icons.icon(for: entry))
            return cell
        case Column.folder:
            let cell = (tableView.makeView(withIdentifier: Column.folder, owner: nil) as? MarkedTextCellView) ?? MarkedTextCellView(hasIcon: false, secondary: true)
            cell.identifier = Column.folder
            var text = folderText(of: hit)
            if let note = hit.note { text += " · " + note }
            cell.configure(text: text, query: query, icon: nil)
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

    /// Where the hit is: the trail below the searched folder ("api-server › src"), the folder itself for a hit directly in it, and for
    /// a Spotlight hit its real place ("~ › Projects › app").
    private func folderText(of hit: SearchHit) -> String {
        if scope == .mac {
            return SearchLabels.location(of: URL(fileURLWithPath: hit.relativeFolder, isDirectory: true), home: AppServices.shared.environment.home)
        }
        let rootName = context.window.search.session(for: context.paneID)?.rootName ?? ""
        return SearchLabels.folderTrail(relativeFolder: hit.relativeFolder, rootName: rootName)
    }

    private func textCell(_ table: NSTableView, _ id: NSUserInterfaceItemIdentifier, _ text: String, _ alignment: NSTextAlignment) -> TextCellView {
        let cell = (table.makeView(withIdentifier: id, owner: nil) as? TextCellView) ?? TextCellView()
        cell.identifier = id
        cell.configure(text: text, alignment: alignment)
        return cell
    }
}

/// A text cell (with the file's icon, for the name) that marks what the search matched: the matched letters in semibold on the system's
/// find-highlight colour, as the artboard's `<mark>` — on a selected row only the weight stays (the colour would fight the
/// selection's white text). The text colour is left to the table, which flips it on a selected row itself.
final class MarkedTextCellView: NSTableCellView {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var text = ""
    private var query = ""

    init(hasIcon: Bool, secondary: Bool) {
        super.init(frame: .zero)
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = Metrics.bodyFont
        label.textColor = secondary ? .secondaryLabelColor : .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        addSubview(label)
        textField = label
        var constraints = [
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ]
        if hasIcon {
            iconView.translatesAutoresizingMaskIntoConstraints = false
            iconView.imageScaling = .scaleProportionallyUpOrDown
            addSubview(iconView)
            imageView = iconView
            constraints += [
                iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.cellSidePadding),
                iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
                iconView.widthAnchor.constraint(equalToConstant: Metrics.rowIconSize),
                iconView.heightAnchor.constraint(equalToConstant: Metrics.rowIconSize),
                label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            ]
        } else {
            constraints.append(label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4))
        }
        NSLayoutConstraint.activate(constraints)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var backgroundStyle: NSView.BackgroundStyle {
        didSet { if oldValue != backgroundStyle { render() } }
    }

    func configure(text: String, query: String, icon: NSImage?) {
        self.text = text
        self.query = query
        iconView.image = icon
        setAccessibilityLabel(text)
        render()
    }

    private func render() {
        guard !label.isEditable else { return }  // a rename is editing this field: its text is not ours to redraw
        let ranges = NameFolding.matchRanges(of: query, in: text)
        guard !ranges.isEmpty else {
            label.stringValue = text
            return
        }
        let base = Metrics.bodyFont
        let marked = NSFont.systemFont(ofSize: base.pointSize, weight: .semibold)
        let attributed = NSMutableAttributedString(string: text, attributes: [.font: base])
        let selected = backgroundStyle == .emphasized
        for range in ranges {
            let ns = NSRange(range, in: text)
            attributed.addAttribute(.font, value: marked, range: ns)
            if !selected {
                attributed.addAttribute(.backgroundColor, value: NSColor.findHighlightColor, range: ns)
                // the find highlight is yellow in both appearances: dark text on it stays readable in dark mode
                attributed.addAttribute(.foregroundColor, value: NSColor.black, range: ns)
            }
        }
        label.attributedStringValue = attributed
    }
}


extension SearchResultsViewController: RenameableContent {
    /// Return / File ▸ Rename on a hit: the name cell's field becomes the editable field, as in the list (`InlineRename`). The file
    /// operation ends in the journal, which searches again — a hit that no longer matches its new name leaves the results.
    func beginRename(_ url: URL) {
        let wanted = url.fileNormalized
        guard let row = hits.firstIndex(where: { $0.entry.url == wanted }) else { return }
        table.scrollRowToVisible(row)
        let column = table.column(withIdentifier: NSUserInterfaceItemIdentifier("name"))
        guard column >= 0, let field = (table.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField else { return }
        InlineRename.begin(field: field, entry: hits[row].entry, restoreFocus: table, context: context)
    }
}
