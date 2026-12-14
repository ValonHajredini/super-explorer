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
    /// S2: "Name and contents" rows have a second line (the snippet), so every row of such a search is taller.
    private var plainRowHeight: CGFloat = 0
    private var tallRows = false
    static let tallRowHeight: CGFloat = 40
    /// The Name column's width while the snippets show (the user can still drag it).
    static let contentsNameWidth: CGFloat = 440
    private var plainNameMinWidth: CGFloat = 0
    private var lastRedraw: CFTimeInterval = 0
    private var pendingRedraw: Task<Void, Never>?
    private var renderedQuery = ""
    private var renderedScope: SearchScope = .subfolders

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
        plainRowHeight = table.rowHeight
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(openClickedRow)
        table.setAccessibilityIdentifier("search-results")
        table.setAccessibilityLabel(String(localized: "Search results"))
        // D2: a hit drags out as a file URL, and a drop on a FOLDER hit goes into that folder; the results are no folder, so the rest of the
        // table takes no drop (no highlight, refused)
        table.dragDrop = TableDragDrop(table: table, context: context, backgroundTakesDrops: false) { [weak self] in self?.hits.map(\.entry) ?? [] }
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
        // The pane's stack lays views out at their fitting size unless they give way: the scope bar's own width (what its row needs, a
        // few hundred points) must not become the width of the whole results view — it fills the pane like the list does.
        root.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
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
            // the safe area's width, not the view's: the view runs under the sidebar, and a sentence as wide as the window would be
            // centred on the pane and hang out under the sidebar and past the window's edge instead of wrapping (S2's longer sentences)
            message.widthAnchor.constraint(lessThanOrEqualTo: guide.widthAnchor, constant: -40),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        loop = ObservationLoop { [weak self] in self?.applyModel() }
        FolderIconSurfaces.shared.register(self)  // X16
    }

    private var pinnedWidth: NSLayoutConstraint?

    /// The pane's stack gives its content the stack's width only as far as the content's own sizes allow; this view's fitting width is
    /// what its scope bar's row needs (a few hundred points) and the view would sit at that width, with a gap beside the sidebar,
    /// whenever the row is shorter than the pane. The results fill the pane: its width is the pane's.
    override func viewWillAppear() {
        super.viewWillAppear()
        guard pinnedWidth == nil, let parent = view.superview else { return }
        let width = view.widthAnchor.constraint(equalTo: parent.widthAnchor)
        width.isActive = true
        pinnedWidth = width
    }

    // NOTE: unlike the list, the results never take the keyboard when they appear — the search field has it, the user is typing.

    // MARK: model → table

    private func applyModel() {
        let began = CACurrentMediaTime()
        defer { SearchResultsTelemetry.applySeconds += CACurrentMediaTime() - began; SearchResultsTelemetry.applies += 1 }
        guard let pane = context.model.pane(context.paneID) else { return }
        let session = context.window.search.session(for: context.paneID)
        let selection = pane.selection
        let newHits = session?.ordered ?? []
        applyingModel = true
        defer { applyingModel = false }

        query = session?.query ?? ""
        scope = session?.scope ?? .subfolders
        // S2: a search of the text inside files shows each hit's snippet under its name
        let wantTall = session?.spec.match == .nameAndContents
        if wantTall != tallRows {
            tallRows = wantTall
            table.rowHeight = wantTall ? Self.tallRowHeight : plainRowHeight
            // the snippet needs room: the Name column takes more of the width while the text inside files is searched
            if let name = table.tableColumn(withIdentifier: Column.name) {
                if wantTall {
                    plainNameMinWidth = name.minWidth
                    fitNameColumn()
                } else if plainNameMinWidth > 0 {
                    name.minWidth = plainNameMinWidth
                    plainNameMinWidth = 0
                }
            }
            table.reloadData()
        }
        // the folder column says where a hit is: inside the folder that was searched, or — on this Mac — its place on the disk
        if let folderColumn = table.tableColumn(withIdentifier: Column.folder) {
            let title = scope == .mac ? String(localized: "Location") : String(localized: "Folder")
            if folderColumn.title != title { folderColumn.title = title }
        }
        if newHits != hits, shouldRedraw(session) {
            let previous = hits
            hits = newHits
            rowByURL = Dictionary(newHits.enumerated().map { ($1.entry.url, $0) }, uniquingKeysWith: { first, _ in first })
            refreshTable(from: previous)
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

    /// While snippets show, the Name column keeps at least `contentsNameWidth` (less when the pane is too narrow for that and the other columns'
    /// minimums): a minimum width, because the table sizes the columns itself at every layout — a width set once is taken back by the next one.
    /// The other columns give way, as they do when the user drags the Name column wider. Re-run at each layout: the pane's width changes.
    private func fitNameColumn() {
        guard tallRows, plainNameMinWidth > 0, let name = table.tableColumn(withIdentifier: Column.name) else { return }
        // the scroll view runs under the sidebar: its content width includes the inset that keeps the columns clear of it
        let available = scrollView.contentSize.width - scrollView.contentInsets.left - scrollView.contentInsets.right
        guard available > 0 else { return }
        let others = table.tableColumns.filter { $0 !== name }
        let spacing = table.intercellSpacing.width * CGFloat(table.tableColumns.count)
        let room = available - spacing - others.reduce(CGFloat(0)) { $0 + $1.minWidth }
        let wanted = max(plainNameMinWidth, min(Self.contentsNameWidth, room))
        if name.minWidth != wanted { name.minWidth = wanted }
        if name.width < wanted { name.width = wanted }
        // the table autoresizes only its first column: the others have to give up what Name took, Folder first, down to their minimums
        var overflow = name.width + others.reduce(CGFloat(0)) { $0 + $1.width } + spacing - available
        for column in others where overflow > 0.5 {
            let give = min(overflow, max(0, column.width - column.minWidth))
            if give > 0 {
                column.width -= give
                overflow -= give
            }
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        fitNameColumn()
    }

    // MARK: keeping the table cheap while results stream in

    /// While a walk is still running, new hits redraw the table at most this often (the first hits at once, the last ones as soon as
    /// the walk is done): a big search delivers a batch every few milliseconds and a redraw costs a few frames.
    static let redrawInterval: CFTimeInterval = 0.25

    /// Hits changed: draw them now? A walk that is still running is drawn in steps; a redraw that is held back is made when its time
    /// comes (`applyModel` again) and by then the table shows everything that arrived.
    private func shouldRedraw(_ session: SearchSession?) -> Bool {
        let streaming = session.map { $0.status != .done } ?? false
        let wait = lastRedraw + Self.redrawInterval - CACurrentMediaTime()
        guard streaming, !hits.isEmpty, wait > 0 else {
            pendingRedraw?.cancel()
            pendingRedraw = nil
            return true
        }
        if pendingRedraw == nil {
            pendingRedraw = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self else { return }
                pendingRedraw = nil
                applyModel()
            }
        }
        return false
    }

    /// Puts `hits` on screen. Rows that are on screen and did not change are left alone (and with them the cells, which are the costly
    /// part): when the rows a user can see are the same, only the number of rows changes; otherwise the table reloads.
    private func refreshTable(from previous: [SearchHit]) {
        defer {
            lastRedraw = CACurrentMediaTime()
            renderedQuery = query
            renderedScope = scope
        }
        let sameLook = renderedQuery == query && renderedScope == scope && table.numberOfRows == previous.count
        if sameLook {
            let rect = table.visibleRect.insetBy(dx: 0, dy: -table.visibleRect.height)  // a page above and below: the table keeps row views near the edges
            let rows = table.rows(in: rect)
            let upTo = min(NSMaxRange(rows), previous.count, hits.count)
            if previous.prefix(upTo) == hits.prefix(upTo), previous.count >= NSMaxRange(rows) || previous.count == upTo {
                if previous.count != hits.count { table.noteNumberOfRowsChanged() }
                return
            }
        }
        SearchResultsTelemetry.reloads += 1
        table.reloadData()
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
        let header = SearchLabels.header(
            total: total, truncated: summaryData?.truncated ?? false, rootName: session.rootName, scope: session.scope, filters: session.spec.filters)
        summary.stringValue = session.folderFilter.map { SearchLabels.filtered(header: header, shown: session.ordered.count, folder: $0) } ?? header
        if session.status == .done { spinner.stopAnimation(nil) } else { spinner.startAnimation(nil) }

        if session.hits.isEmpty && !session.isStale {
            message.stringValue =
                session.status == .done
                ? SearchLabels.nothingFound(
                    query: session.query, rootName: session.rootName, scope: session.scope, match: session.spec.match, filters: session.spec.filters)
                : String(localized: "Searching…")
            message.isHidden = false
        } else {
            message.isHidden = true
        }

        var note = ""
        if session.status == .done, summaryData?.truncated == true { note = SearchLabels.cappedNote(shown: summaryData?.total ?? 0) }
        // S2: what a search of the text inside files did not read (files over the size limit, the reading budget)
        if session.status == .done, let summaryData,
            let unread = SearchLabels.contentsNote(tooLarge: summaryData.contentTooLarge, limited: summaryData.contentLimited)
        {
            note = note.isEmpty ? unread : note + " " + unread
        }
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
        let began = CACurrentMediaTime()
        defer { SearchResultsTelemetry.viewForSeconds += CACurrentMediaTime() - began; SearchResultsTelemetry.viewFors += 1 }
        guard let column = tableColumn, row < hits.count else { return nil }
        let hit = hits[row]
        let entry = hit.entry
        switch column.identifier {
        case Column.name:
            let cell = (tableView.makeView(withIdentifier: Column.name, owner: nil) as? MarkedTextCellView) ?? MarkedTextCellView(hasIcon: true, secondary: false)
            cell.identifier = Column.name
            cell.configure(text: entry.name, query: query, icon: AppServices.shared.icons.icon(for: entry), snippet: hit.note, matches: hit.matchCount, line: hit.matchLine)
            return cell
        case Column.folder:
            let cell = (tableView.makeView(withIdentifier: Column.folder, owner: nil) as? MarkedTextCellView) ?? MarkedTextCellView(hasIcon: false, secondary: true)
            cell.identifier = Column.folder
            cell.configure(text: folderText(of: hit), query: query, icon: nil)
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
///
/// S2: the name cell may carry a second, smaller line under the name — the snippet of text a contents search found, with the match
/// marked the same way (Mail's and Notes' two-line rows).
final class MarkedTextCellView: NSTableCellView, FileNameCell {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let snippetLabel = NSTextField(labelWithString: "")
    private var text = ""
    private var query = ""
    private var snippet: String?
    /// The name sits in the middle of the cell, or — with a snippet under it — above the middle.
    private var centredName: NSLayoutConstraint!
    private var raisedName: NSLayoutConstraint!

    init(hasIcon: Bool, secondary: Bool) {
        super.init(frame: .zero)
        SearchResultsTelemetry.cellsMade += 1
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = Metrics.bodyFont
        label.textColor = secondary ? .secondaryLabelColor : .labelColor
        label.lineBreakMode = .byTruncatingMiddle
        label.cell?.truncatesLastVisibleLine = true
        addSubview(label)
        textField = label
        centredName = label.centerYAnchor.constraint(equalTo: centerYAnchor)
        raisedName = label.topAnchor.constraint(equalTo: topAnchor, constant: 5)
        var constraints = [label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4), centredName!]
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
            snippetLabel.translatesAutoresizingMaskIntoConstraints = false
            snippetLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            snippetLabel.lineBreakMode = .byTruncatingTail
            snippetLabel.maximumNumberOfLines = 1  // one line, cut with "…" — never a second line
            snippetLabel.cell?.truncatesLastVisibleLine = true
            snippetLabel.isHidden = true
            snippetLabel.setSearchIdentifier("search.snippet")
            addSubview(snippetLabel)
            constraints += [
                snippetLabel.leadingAnchor.constraint(equalTo: label.leadingAnchor),
                snippetLabel.trailingAnchor.constraint(equalTo: label.trailingAnchor),
                snippetLabel.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 1),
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

    func configure(text: String, query: String, icon: NSImage?, snippet: String? = nil, matches: Int? = nil, line: Int? = nil) {
        self.text = text
        self.query = query
        self.snippet = snippet
        iconView.image = icon
        setAccessibilityLabel(snippet.map { "\(text), \($0)" } ?? text)
        if let snippet, let matches, let line {
            let tip = SearchLabels.matchSummary(count: matches, line: line)
            toolTip = tip
            snippetLabel.setAccessibilityLabel(snippet)
            snippetLabel.setAccessibilityHelp(tip)
        } else {
            toolTip = nil
        }
        // the snippet shows under the name; without one the name is centred as before
        let hasSnippet = snippet != nil
        snippetLabel.isHidden = !hasSnippet
        centredName.isActive = !hasSnippet
        raisedName.isActive = hasSnippet
        render()
    }

    private func render() {
        guard !label.isEditable else { return }  // a rename is editing this field: its text is not ours to redraw
        if NameFolding.matchRanges(of: query, in: text).isEmpty {
            label.stringValue = text
        } else {
            label.attributedStringValue = marked(text, font: Metrics.bodyFont, base: nil)
        }
        if let snippet {
            let selected = backgroundStyle == .emphasized
            snippetLabel.attributedStringValue = marked(
                snippet, font: .systemFont(ofSize: NSFont.smallSystemFontSize),
                base: selected ? .alternateSelectedControlTextColor : .secondaryLabelColor)
        }
    }

    /// `string` with the query's matches in semibold on the find highlight. `base` = the text colour to set (the name's is the
    /// table's own: nil leaves it to the text field).
    private func marked(_ string: String, font base: NSFont, base colour: NSColor?) -> NSAttributedString {
        let ranges = NameFolding.matchRanges(of: query, in: string)
        var attributes: [NSAttributedString.Key: Any] = [.font: base]
        if let colour { attributes[.foregroundColor] = colour }
        guard !ranges.isEmpty else { return NSAttributedString(string: string, attributes: attributes) }
        let marked = NSFont.systemFont(ofSize: base.pointSize, weight: .semibold)
        let attributed = NSMutableAttributedString(string: string, attributes: attributes)
        let selected = backgroundStyle == .emphasized
        for range in ranges {
            let ns = NSRange(range, in: string)
            attributed.addAttribute(.font, value: marked, range: ns)
            if !selected {
                attributed.addAttribute(.backgroundColor, value: NSColor.findHighlightColor, range: ns)
                // the find highlight is yellow in both appearances: dark text on it stays readable in dark mode
                attributed.addAttribute(.foregroundColor, value: NSColor.black, range: ns)
            }
        }
        return attributed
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

/// What drawing the results costs the main thread (read by the e2e driver's state): how often the table was reloaded, how many
/// cells were asked for and made, and the time spent doing it.
@MainActor
enum SearchResultsTelemetry {
    static var applies = 0
    static var reloads = 0
    static var viewFors = 0
    static var cellsMade = 0
    static var applySeconds = 0.0
    static var viewForSeconds = 0.0

    static func reset() { applies = 0; reloads = 0; viewFors = 0; cellsMade = 0; applySeconds = 0; viewForSeconds = 0 }
    static var json: [String: Any] {
        ["applies": applies, "reloads": reloads, "viewFors": viewFors, "cellsMade": cellsMade, "applyMs": applySeconds * 1000, "viewForMs": viewForSeconds * 1000]
    }
}

// MARK: folder icons (X16)

extension SearchResultsViewController: FolderIconSurface {
    /// Hits come from many folders and are not live: nothing to watch (a hit's icon is asked again when its row is drawn again).
    var folderIconParents: [URL] { [] }

    var folderIconPoints: CGFloat { Metrics.rowIconSize }

    var shownFolderIcons: [(path: String, image: NSImage?)] {
        let range = table.rows(in: table.visibleRect)
        guard range.length > 0, range.location < hits.count else { return [] }
        var out: [(path: String, image: NSImage?)] = []
        for row in range.location..<min(range.location + range.length, hits.count) where FolderIcons.shared.applies(to: hits[row].entry) {
            guard let rowView = table.rowView(atRow: row, makeIfNecessary: false) else { continue }
            var image: NSImage?
            for index in 0..<rowView.numberOfColumns { if let cell = rowView.view(atColumn: index) as? MarkedTextCellView { image = cell.imageView?.image } }
            out.append((hits[row].entry.url.path, image))
        }
        return out
    }

    func folderIconsChanged(_ paths: Set<String>) {
        table.enumerateAvailableRowViews { rowView, row in
            guard row < self.hits.count else { return }
            let entry = self.hits[row].entry
            guard paths.contains(entry.url.path) else { return }
            for index in 0..<rowView.numberOfColumns {
                if let cell = rowView.view(atColumn: index) as? MarkedTextCellView { cell.imageView?.image = AppServices.shared.icons.icon(for: entry) }
            }
        }
    }
}
