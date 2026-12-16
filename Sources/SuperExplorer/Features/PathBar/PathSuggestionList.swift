import AppKit
import SuperExplorerCore

/// The list of suggested folders (icon + name, one row each) that Go to Folder's sheet shows inline and the path bar's field shows in
/// a dropdown above it. A stock single-column `NSTableView` that never takes the keyboard (the field keeps it): ↓ / ↑ are the
/// field's, the table only shows `highlight` and reports a click.
final class PathSuggestionList: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    static let rowHeight: CGFloat = 22
    static let maxVisibleRows = 6

    enum Style {
        /// In a sheet: a bordered list on the sheet's own background.
        case inset
        /// On glass: no border, no background of its own.
        case floating
    }

    let scrollView = NSScrollView()
    private let table = NSTableView()
    private let icons: IconProvider
    private(set) var items: [URL] = []
    /// A click on a row.
    var onPick: (URL) -> Void = { _ in }
    /// A prefix for the cells' accessibility identifiers (`gotofolder.suggestion:` / `pathbar.suggestion:`).
    private let identifierPrefix: String
    private let observers = ObserverBag()

    init(style: Style, identifierPrefix: String, listID: String, icons: IconProvider) {
        self.icons = icons
        self.identifierPrefix = identifierPrefix
        super.init()
        // X16: a folder's Quick Look icon arrived — the rows that show it are drawn again, in place
        observers.add(
            NotificationCenter.default.addObserver(forName: FolderIcons.didChange, object: nil, queue: .main) { [weak self] note in
                let paths = note.userInfo?["paths"] as? Set<String> ?? []
                MainActor.assumeIsolated { self?.refreshIcons(of: paths) }
            })
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.style = .plain
        table.intercellSpacing = .zero
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.refusesFirstResponder = true  // the keyboard stays in the field
        table.focusRingType = .none
        table.allowsEmptySelection = true
        table.setAccessibilityIdentifier(listID)
        table.setAccessibilityLabel(String(localized: "Folder suggestions"))
        scrollView.documentView = table
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        switch style {
        case .inset:
            scrollView.borderType = .bezelBorder
        case .floating:
            scrollView.borderType = .noBorder
            scrollView.drawsBackground = false
            table.backgroundColor = .clear
        }
    }

    /// Show a list with the row `highlight` marked (-1 = none).
    func show(_ list: PathFieldRules.Suggestions?, highlight: Int) {
        items = list?.items ?? []
        table.reloadData()
        if highlight >= 0, highlight < items.count {
            table.selectRowIndexes([highlight], byExtendingSelection: false)
            table.scrollRowToVisible(highlight)
        } else {
            table.deselectAll(nil)
        }
    }

    /// The height the list wants: its rows, at most `maxVisibleRows`; 0 when empty.
    var preferredHeight: CGFloat {
        let rows = min(items.count, Self.maxVisibleRows)
        return rows == 0 ? 0 : CGFloat(rows) * Self.rowHeight + 4
    }

    @objc private func rowClicked() {
        guard table.clickedRow >= 0, table.clickedRow < items.count else { return }
        onPick(items[table.clickedRow])
    }

    private func refreshIcons(of paths: Set<String>) {
        let rows = IndexSet(items.indices.filter { paths.contains(items[$0].path) })
        if !rows.isEmpty { table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0)) }
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { SuggestionRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < items.count else { return nil }
        let url = items[row]
        let id = NSUserInterfaceItemIdentifier("suggestion")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? SuggestionCell) ?? SuggestionCell()
        cell.identifier = id
        cell.configure(name: url.lastPathComponent, icon: icons.pathIcon(url.path, size: Metrics.rowIconSize))
        cell.setAccessibilityIdentifier("\(identifierPrefix)\(url.path)")
        cell.toolTip = url.path
        return cell
    }
}

/// A suggestion row. The table never has the keyboard (the field keeps it), so AppKit would draw the highlighted row grey, as in a
/// list that is not being used. A suggestion list belongs to the field being typed in: like every completion list of the system
/// (a combo box's, Spotlight's) it draws the highlight in the accent colour while that field's window is the key one.
final class SuggestionRowView: NSTableRowView {
    override var isEmphasized: Bool {
        get {
            guard let window else { return false }
            let owner = window.sheetParent == nil ? (window.parent ?? window) : window
            return owner.isKeyWindow || window.isKeyWindow || AppServices.shared.environment.isE2E  // an e2e app is never the active one
        }
        set { super.isEmphasized = newValue }
    }

    /// …and the name on it in the text colour that goes on the accent. AppKit hands the cells the style of the row as IT sees it
    /// (not emphasized: the table is not first responder), so the row hands them its own after every change.
    override var interiorBackgroundStyle: NSView.BackgroundStyle {
        isSelected && isEmphasized ? .emphasized : super.interiorBackgroundStyle
    }

    override var isSelected: Bool { didSet { applyInteriorStyle() } }

    override func didAddSubview(_ subview: NSView) {
        super.didAddSubview(subview)
        applyInteriorStyle()
    }

    private func applyInteriorStyle() {
        let style = interiorBackgroundStyle
        for case let cell as NSTableCellView in subviews where cell.backgroundStyle != style { cell.backgroundStyle = style }
    }
}

/// One suggested folder: its icon and name, in system colours (the table flips the text on the highlighted row).
final class SuggestionCell: NSTableCellView {
    private let iconView = NSImageView()
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        label.font = Metrics.bodyFont
        label.lineBreakMode = .byTruncatingMiddle
        addSubview(iconView)
        addSubview(label)
        textField = label
        imageView = iconView
        NSLayoutConstraint.activate([
            iconView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: Metrics.rowIconSize),
            iconView.heightAnchor.constraint(equalToConstant: Metrics.rowIconSize),
            label.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func configure(name: String, icon: NSImage) {
        label.stringValue = name
        iconView.image = icon
        setAccessibilityLabel(name)
    }
}
