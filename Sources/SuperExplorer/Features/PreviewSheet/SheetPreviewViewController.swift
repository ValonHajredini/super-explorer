import AppKit
import SuperExplorerCore

/// The spreadsheet renderer of the preview pane: the sheet as a read-only grid (column letters on top, row numbers in a gutter,
/// the first row in bold when it reads as a header), sheet tabs under it for a workbook with several sheets, a status line
/// ("7 rows × 4 columns", or "Showing the first 50,000 rows" when a limit cut it) and — for a sheet that has formulas — a
/// Values / Formulas switch. A formula cell shows the value the file cached; nothing is ever calculated. The file is read off the
/// main thread (`SheetLoading`) and the read stops as soon as the selection moves on.
final class SheetPreviewViewController: NSViewController, PreviewRendering, NSTableViewDataSource, NSTableViewDelegate {
    private(set) var entry: FileEntry
    private let format: SheetFormat

    private let box = NSBox()
    private let scrollView = NSScrollView()
    private let tableView = SheetGridView()
    private let ruler: RowNumberRuler
    private let spinner = NSProgressIndicator()
    private let message = PreviewMessage.label()
    private let unsupported = NSStackView()
    private let tabsScroll = NSScrollView()
    private let tabs = NSSegmentedControl()
    private let statusLabel = NSTextField(labelWithString: "")
    private let modeControl = NSSegmentedControl()
    private let noteLabel = NSTextField(wrappingLabelWithString: "")
    private let bottom = NSStackView()

    private enum LoadState: Equatable {
        case loading, loaded, failed(SheetError), unsupported
        var name: String {
            switch self {
            case .loading: "loading"
            case .loaded: "loaded"
            case .failed: "failed"
            case .unsupported: "unsupported"
            }
        }
    }

    private struct Loaded {
        var table: SheetTable
        var headerRow: Bool
    }

    private var state = LoadState.loading
    private var workbook: SheetWorkbook?
    private var current: Loaded?
    private var cache: [Int: Loaded] = [:]
    private var cacheOrder: [Int] = []
    private var activeSheet = 0
    private var showFormulas = false
    /// Where the grid was scrolled to when the file changed under it: put back once the sheet has been read again.
    private var restoreOffset: NSPoint?
    private var loadTask: Task<Void, Never>?
    private var sheetTask: Task<Void, Never>?

    /// How many of these exist right now (the driver checks that the pane lets go of the ones the selection stepped past).
    private(set) static var live = 0

    init(entry: FileEntry) {
        self.entry = entry
        format = SheetFormat.format(forExtension: entry.ext) ?? .csv
        ruler = RowNumberRuler(scrollView: nil, orientation: .verticalRuler)
        super.init(nibName: nil, bundle: nil)
        Self.live += 1
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// The selection moved on: the read stops (its slot in the queue is given up, or it notices at its next check).
    isolated deinit {
        loadTask?.cancel()
        sheetTask?.cancel()
        Self.live -= 1
    }

    // MARK: view

    override func loadView() {
        let root = NSView()
        root.setAccessibilityIdentifier("preview.sheet")
        root.setAccessibilityElement(false)
        view = root

        // the grid in a rounded box: the system's own text background, so it reads in light and dark
        box.boxType = .custom
        box.borderWidth = 1
        box.cornerRadius = 8
        box.borderColor = .separatorColor
        box.fillColor = .textBackgroundColor
        box.contentViewMargins = .zero
        box.titlePosition = .noTitle
        box.translatesAutoresizingMaskIntoConstraints = false
        box.setAccessibilityElement(false)

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.wantsLayer = true
        scrollView.layer?.cornerRadius = 7
        scrollView.layer?.masksToBounds = true
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = true
        ruler.table = tableView
        scrollView.setAccessibilityIdentifier("preview.sheet.scroll")
        box.contentView = scrollView

        tableView.dataSource = self
        tableView.delegate = self
        tableView.setAccessibilityIdentifier("preview.sheet.table")
        tableView.setAccessibilityLabel(String(localized: "\(entry.name) spreadsheet"))

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.setAccessibilityLabel(String(localized: "Loading"))
        spinner.setAccessibilityIdentifier("preview.sheet.spinner")

        // the sheet tabs: one segment per sheet, in a strip that scrolls sideways when the names do not fit
        tabs.segmentStyle = .rounded
        tabs.trackingMode = .selectOne
        tabs.controlSize = .small
        tabs.target = self
        tabs.action = #selector(tabChanged(_:))
        tabs.setAccessibilityIdentifier("preview.sheet.tabs")
        tabs.setAccessibilityLabel(String(localized: "Sheets"))
        tabsScroll.documentView = tabs
        tabsScroll.hasHorizontalScroller = false
        tabsScroll.hasVerticalScroller = false
        tabsScroll.drawsBackground = false
        tabsScroll.borderType = .noBorder
        tabsScroll.horizontalScrollElasticity = .allowed
        tabsScroll.verticalScrollElasticity = .none
        tabsScroll.translatesAutoresizingMaskIntoConstraints = false
        tabsScroll.heightAnchor.constraint(equalToConstant: 24).isActive = true
        tabsScroll.isHidden = true

        statusLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        Self.identify(statusLabel, "preview.sheet.status")

        modeControl.segmentCount = 2
        modeControl.setLabel(String(localized: "Values"), forSegment: 0)
        modeControl.setLabel(String(localized: "Formulas"), forSegment: 1)
        modeControl.trackingMode = .selectOne
        modeControl.controlSize = .small
        modeControl.segmentStyle = .rounded
        modeControl.selectedSegment = 0
        modeControl.target = self
        modeControl.action = #selector(modeChanged(_:))
        modeControl.setAccessibilityIdentifier("preview.sheet.mode")
        modeControl.setAccessibilityLabel(String(localized: "Cell display"))
        modeControl.setContentHuggingPriority(.required, for: .horizontal)
        modeControl.isHidden = true

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let statusRow = NSStackView(views: [statusLabel, spacer, modeControl])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 6

        noteLabel.stringValue = String(localized: "Read-only preview: values and formulas shown, nothing can be edited here.")
        noteLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize - 1)
        noteLabel.textColor = .tertiaryLabelColor
        noteLabel.maximumNumberOfLines = 2
        Self.identify(noteLabel, "preview.sheet.note")

        bottom.orientation = .vertical
        bottom.alignment = .leading
        bottom.spacing = 6
        bottom.setViews([tabsScroll, statusRow, noteLabel], in: .leading)
        bottom.translatesAutoresizingMaskIntoConstraints = false
        for row in [tabsScroll, statusRow, noteLabel] as [NSView] {
            row.widthAnchor.constraint(equalTo: bottom.widthAnchor).isActive = true
        }
        bottom.isHidden = true

        message.isHidden = true
        Self.identify(message, "preview.message")

        for sub in [box, bottom, spinner] as [NSView] { root.addSubview(sub) }
        PreviewMessage.center(message, in: root)
        NSLayoutConstraint.activate([
            box.topAnchor.constraint(equalTo: root.topAnchor),
            box.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            box.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            box.bottomAnchor.constraint(equalTo: bottom.topAnchor, constant: -8),
            bottom.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            spinner.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
        box.isHidden = true
        load()
    }

    /// A label is read (by VoiceOver and by the test driver) through its cell: the identifier goes on both.
    private static func identify(_ control: NSControl, _ identifier: String) {
        control.setAccessibilityIdentifier(identifier)
        control.cell?.setAccessibilityIdentifier(identifier)
    }

    // MARK: loading

    private func load(keepingSheet keep: Int? = nil) {
        loadTask?.cancel()
        sheetTask?.cancel()
        cache = [:]
        cacheOrder = []
        guard format.isReadable else {
            showUnsupported()
            return
        }
        // keep what is on screen while the file is read again; the first read shows the spinner
        if current == nil { setState(.loading) }
        let url = entry.url
        let format = format
        loadTask = Task { [weak self] in
            let opened = await SheetLoading.open(url, format: format)
            guard !Task.isCancelled, let self else { return }
            switch opened {
            case .failure(.cancelled): return
            case .failure(let error): fail(error)
            case .success(let book):
                workbook = book
                SheetFacts.shared.record(
                    .init(
                        sheetCount: format.isPlainText ? nil : book.sheetNames.count, delimiter: book.delimiter.map(SheetFacts.delimiterName),
                        encoding: book.encoding?.rawValue),
                    for: entry)
                buildTabs(book.sheetNames)
                showSheet(min(max(0, keep ?? 0), book.sheetNames.count - 1))
            }
        }
    }

    /// Show sheet `index` (read it first when it is not in the cache).
    private func showSheet(_ index: Int) {
        guard let workbook, workbook.sheetNames.indices.contains(index) else { return }
        sheetTask?.cancel()
        activeSheet = index
        // an NSSegmentedControl raises (an Objective-C exception Swift cannot catch) for a segment it does not have: a CSV has no tabs
        if tabs.segmentCount > index {
            tabs.selectedSegment = index
            scrollTabIntoView(index)
        }
        if let cached = cache[index] {
            display(cached)
            return
        }
        if current == nil { setState(.loading) }
        sheetTask = Task { [weak self] in
            let result = await SheetLoading.table(workbook, at: index)
            guard !Task.isCancelled, let self, activeSheet == index else { return }
            switch result {
            case .failure(.cancelled): return
            case .failure(let error): fail(error)
            case .success(let table):
                let loaded = Loaded(table: table, headerRow: table.rowCount > 1 && table.firstRowLooksLikeHeader)
                remember(loaded, at: index)
                display(loaded)
            }
        }
    }

    /// The last three sheets read stay in memory: flipping between tabs is instant, and a workbook of many big sheets stays small.
    private func remember(_ loaded: Loaded, at index: Int) {
        cache[index] = loaded
        cacheOrder.removeAll { $0 == index }
        cacheOrder.append(index)
        while cacheOrder.count > 3 { cache[cacheOrder.removeFirst()] = nil }
    }

    private func fail(_ error: SheetError) {
        // the grid is about to be hidden, and it may have the keyboard (a file that broke while it was being read)
        if let context = (view.window?.windowController as? BrowserWindowController)?.context {
            PreviewPanes.pane(for: context)?.giveUpKeyboard(of: box)
        }
        restoreOffset = nil
        current = nil
        setState(.failed(error))
        message.stringValue = SheetText.message(for: error)
        message.isHidden = false
    }

    private func showUnsupported() {
        current = nil
        setState(.unsupported)
        // the file's own icon and the plain sentence, in the middle: the info card's look
        let icon = NSImageView(image: PreviewArtwork.icon(for: entry, size: 96))
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.widthAnchor.constraint(equalToConstant: 96).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 96).isActive = true
        icon.setAccessibilityLabel(entry.name)
        icon.setAccessibilityIdentifier("preview.icon")
        let words = PreviewMessage.label(SheetText.message(for: .unsupported))
        words.translatesAutoresizingMaskIntoConstraints = true
        Self.identify(words, "preview.message")
        unsupported.orientation = .vertical
        unsupported.alignment = .centerX
        unsupported.spacing = 10
        unsupported.setViews([icon, words], in: .center)
        unsupported.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(unsupported)
        NSLayoutConstraint.activate([
            unsupported.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            unsupported.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            unsupported.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 8),
            unsupported.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -8),
        ])
    }

    private func setState(_ new: LoadState) {
        state = new
        let loaded = new == .loaded
        box.isHidden = !loaded
        bottom.isHidden = !loaded
        message.isHidden = true
        if new == .loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    // MARK: showing a sheet

    private func display(_ loaded: Loaded) {
        current = loaded
        setState(.loaded)
        let table = loaded.table
        tableView.beginUpdates()
        while let column = tableView.tableColumns.last { tableView.removeTableColumn(column) }
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        let hasFormulas = table.hasFormulas
        if !hasFormulas { showFormulas = false }
        // measured for what is shown now: a sheet first read in Values mode may be shown in Formulas mode
        let widths = SheetLayout.columnWidths(for: table, showFormulas: showFormulas)
        for index in 0..<table.columnCount {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c\(index)"))
            column.title = SheetColumns.letters(index)
            column.headerCell.alignment = .center
            column.headerCell.font = font
            column.width = widths[index]
            column.minWidth = 28
            column.maxWidth = 1000
            column.resizingMask = .userResizingMask
            column.isEditable = false
            tableView.addTableColumn(column)
        }
        tableView.endUpdates()
        tableView.reloadData()
        tableView.scrollRowToVisible(0)
        tableView.scrollColumnToVisible(0)
        ruler.ruleThickness = SheetLayout.gutterWidth(rowCount: table.rowCount)
        ruler.needsDisplay = true
        statusLabel.stringValue = SheetText.status(for: table)
        modeControl.isHidden = !hasFormulas
        modeControl.selectedSegment = showFormulas ? 1 : 0
        tableView.setAccessibilityLabel(String(localized: "\(workbook?.sheetNames[activeSheet] ?? entry.name) sheet"))
        if let offset = restoreOffset {
            restoreOffset = nil
            scroll(to: offset)
        }
    }

    /// Scroll the grid to `offset`, or as near as the sheet (which may have become shorter) allows.
    private func scroll(to offset: NSPoint) {
        tableView.tile()
        let clip = scrollView.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: offset, size: clip.bounds.size)).origin)
        scrollView.reflectScrolledClipView(clip)
        ruler.needsDisplay = true
    }

    private func buildTabs(_ names: [String]) {
        let many = names.count > 1
        tabsScroll.isHidden = !many
        guard many else { return }
        tabs.segmentCount = names.count
        for (index, name) in names.enumerated() {
            tabs.setLabel(name, forSegment: index)
            tabs.setToolTip(name, forSegment: index)
            tabs.setWidth(0, forSegment: index)  // automatic: as wide as the name
        }
        tabs.sizeToFit()
        // a long name must not make one tab wider than the strip
        for index in names.indices where tabs.width(forSegment: index) > 180 { tabs.setWidth(180, forSegment: index) }
        tabs.sizeToFit()
    }

    private func scrollTabIntoView(_ index: Int) {
        guard tabsScroll.documentView != nil, tabs.segmentCount > index else { return }
        var x = 0.0
        for i in 0..<index { x += tabs.width(forSegment: i) }
        let width = tabs.width(forSegment: index)
        let visible = tabsScroll.contentView.bounds
        if x < visible.minX {
            tabsScroll.contentView.scroll(to: NSPoint(x: x, y: 0))
        } else if x + width > visible.maxX {
            tabsScroll.contentView.scroll(to: NSPoint(x: x + width - visible.width, y: 0))
        }
        tabsScroll.reflectScrolledClipView(tabsScroll.contentView)
    }

    @objc private func tabChanged(_ sender: NSSegmentedControl) {
        restoreOffset = nil  // another sheet starts at its top
        showSheet(sender.selectedSegment)
    }

    @objc private func modeChanged(_ sender: NSSegmentedControl) {
        showFormulas = sender.selectedSegment == 1
        guard let current else { return }
        let widths = SheetLayout.columnWidths(for: current.table, showFormulas: showFormulas)
        for (index, column) in tableView.tableColumns.enumerated() where widths.indices.contains(index) {
            column.width = widths[index]
        }
        tableView.reloadData()
    }

    // MARK: PreviewRendering

    /// The same file changed on disk: read it again and keep the sheet and the scroll position.
    func update(entry new: FileEntry) -> Bool {
        let changed = new.modified != entry.modified || new.size != entry.size
        entry = new
        guard changed, isViewLoaded else { return true }
        // taken once: a second change before the first read is done must not remember a half-drawn place
        if restoreOffset == nil, current != nil { restoreOffset = scrollView.contentView.bounds.origin }
        load(keepingSheet: activeSheet)
        return true
    }

    var testState: [String: Any] {
        var result: [String: Any] = ["state": state.name, "format": format.rawValue, "activeSheet": activeSheet]
        if case .failed(let error) = state { result["error"] = "\(error)" }
        if state == .unsupported { result["message"] = SheetText.message(for: .unsupported) }
        if let workbook {
            result["sheets"] = workbook.sheetNames
            result["tabsShown"] = !tabsScroll.isHidden
            result["activeSheetName"] = workbook.sheetNames.indices.contains(activeSheet) ? workbook.sheetNames[activeSheet] : ""
            if let delimiter = workbook.delimiter { result["delimiter"] = String(delimiter) }
            if let encoding = workbook.encoding { result["encoding"] = encoding.rawValue }
        }
        if let current {
            let table = current.table
            result["rows"] = table.rowCount
            result["columns"] = table.columnCount
            result["headerRow"] = current.headerRow
            result["truncated"] = !table.truncation.isEmpty
            result["truncatedRows"] = table.truncation.contains(.rows)
            result["truncatedColumns"] = table.truncation.contains(.columns)
            result["status"] = statusLabel.stringValue
            result["formulasAvailable"] = table.hasFormulas
            result["showFormulas"] = showFormulas
            result["columnLetters"] = tableView.tableColumns.prefix(30).map(\.title)
            result["firstRows"] = (0..<min(table.rowCount, 12)).map { row in
                (0..<min(table.columnCount, 12)).map { table.text(row: row, column: $0, showFormulas: showFormulas) }
            }
            if let last = table.rows.indices.last {
                result["lastRow"] = (0..<min(table.columnCount, 12)).map { table.text(row: last, column: $0, showFormulas: showFormulas) }
            }
            let visible = tableView.rows(in: tableView.visibleRect)
            result["mountedRows"] = visible.length
            result["visibleRowNumbers"] = visible.length > 0 ? Array((visible.location + 1)...NSMaxRange(visible)) : []
            result["gutterWidth"] = Double(ruler.ruleThickness)
            result["columnWidths"] = tableView.tableColumns.prefix(12).map { Double($0.width) }
            result["keyboardInGrid"] = view.window?.firstResponder === tableView
            result["numericFirstDataRow"] = table.rows.count > 1 ? table.rows[1].prefix(12).map(\.isNumeric) : []
        }
        return result
    }

    // MARK: NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { current?.table.rowCount ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        // the column's place is in its identifier ("c12"): asking the table for it would walk up to 200 columns for every cell
        guard let current, let tableColumn, let index = Int(tableColumn.identifier.rawValue.dropFirst()) else { return nil }
        let cell = tableView.makeView(withIdentifier: SheetCellView.identifier, owner: nil) as? SheetCellView ?? SheetCellView()
        let table = current.table
        cell.configure(
            text: table.text(row: row, column: index, showFormulas: showFormulas),
            address: "\(SheetColumns.letters(index))\(row + 1)",
            numeric: table.isNumeric(row: row, column: index, showFormulas: showFormulas),
            bold: row == 0 && current.headerRow)
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldEdit tableColumn: NSTableColumn?, row: Int) -> Bool { false }
}
