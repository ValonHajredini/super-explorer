import AppKit
import SuperExplorerCore

/// The command palette: a search field over one list of commands, folders and tabs. The keyboard stays in the field; ↑ / ↓ move
/// the list's selection (round the ends), ↩ runs or goes, ⌘↩ opens a folder in a new tab, Esc closes.
///
/// What can run, the tabs and the window's state are read once, as it opens: it is modal, nothing changes under it.
final class PaletteViewController: NSViewController, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private static let size = NSSize(width: 640, height: 470)

    private enum Item {
        case header(PaletteSectionKind)
        case row(PaletteRow)
    }

    private weak var controller: BrowserWindowController?
    private let paneID: PaneID
    private let entries: [PaletteCatalog.Entry]
    private let tabs: (tabs: [PaletteTab], controllers: [String: BrowserWindowController])
    private var folders: [PaletteFolder]

    private let field = NSSearchField()
    private let table = NSTableView()
    private let scrollView = NSScrollView()
    private let emptyLabel = NSTextField(labelWithString: "")
    private let footer = NSTextField(labelWithString: "")
    private let observers = ObserverBag()
    private(set) var sections: [PaletteSection] = []
    private var items: [Item] = []
    /// Ends the palette and then runs `action`, once the window has its keyboard back.
    var dismissThen: (@escaping () -> Void) -> Void = { $0() }

    var query: String { field.currentEditor()?.string ?? field.stringValue }

    var selectedRow: PaletteRow? {
        guard table.selectedRow >= 0, table.selectedRow < items.count, case .row(let row) = items[table.selectedRow] else { return nil }
        return row
    }

    init(controller: BrowserWindowController, context: CommandContext) {
        self.controller = controller
        paneID = context.paneID
        entries = PaletteCatalog.commands(for: context)
        tabs = PaletteCatalog.tabs(current: controller)
        folders = PaletteCatalog.folders()
        super.init(nibName: nil, bundle: nil)
        // X16: a folder's Quick Look icon arrived — the folder rows that show it are drawn again, in place
        observers.add(
            NotificationCenter.default.addObserver(forName: FolderIcons.didChange, object: nil, queue: .main) { [weak self] note in
                let paths = note.userInfo?["paths"] as? Set<String> ?? []
                MainActor.assumeIsolated { self?.refreshFolderIcons(of: paths) }
            })
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: view

    override func loadView() {
        let prompt = String(localized: "Search commands, folders and tabs")
        field.placeholderString = prompt + "…"
        field.controlSize = .large
        field.font = .systemFont(ofSize: NSFont.systemFontSize(for: .large))
        field.delegate = self
        field.sendsWholeSearchString = true
        field.target = self
        field.action = #selector(searched)  // the field's clear button says so only this way
        field.focusRingType = .none
        Self.identify(field, "palette.field", label: prompt)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("result"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .inset
        table.backgroundColor = .clear
        table.floatsGroupRows = false
        table.allowsEmptySelection = true
        table.refusesFirstResponder = true  // the keyboard stays in the field
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.setAccessibilityIdentifier("palette.list")
        table.setAccessibilityLabel(String(localized: "Results"))
        scrollView.documentView = table
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.lineBreakMode = .byTruncatingMiddle
        Self.identify(emptyLabel, "palette.empty")

        footer.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        footer.textColor = .secondaryLabelColor
        Self.identify(footer, "palette.footer")

        let top = NSBox(), bottom = NSBox()
        top.boxType = .separator
        bottom.boxType = .separator

        let root = NSView()
        for subview in [field, top, scrollView, emptyLabel, bottom, footer] as [NSView] {
            subview.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(subview)
        }
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: Self.size.width),
            root.heightAnchor.constraint(equalToConstant: Self.size.height),
            field.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            field.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            field.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
            top.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 12),
            top.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: top.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: scrollView.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            emptyLabel.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -40),
            bottom.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            footer.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -16),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        ])
        root.setAccessibilityIdentifier("palette")
        root.setAccessibilityLabel(String(localized: "Command palette"))
        view = root
        preferredContentSize = Self.size
        reload()
    }

    private static func identify(_ control: NSControl, _ id: String, label: String? = nil) {
        control.setAccessibilityIdentifier(id)
        control.cell?.setAccessibilityIdentifier(id)
        if let label {
            control.setAccessibilityLabel(label)
            control.cell?.setAccessibilityLabel(label)
        }
    }

    func focusField() { view.window?.makeFirstResponder(field) }

    // MARK: contents

    /// Folders that turned out to be gone were dropped: show what is left.
    func refreshFolders() {
        let selected = selectedRow
        folders = PaletteCatalog.folders()
        reload(keeping: selected)
    }

    private func reload(keeping selected: PaletteRow? = nil) {
        let recents = PaletteStore.shared.recents
        sections = PaletteModel.sections(
            .init(
                query: query, commands: entries.map(\.command), folders: folders, tabs: tabs.tabs, recentCommands: recents.commands,
                recentFolders: recents.folders, currentPath: controller?.context.model.pane(paneID)?.path.path ?? ""))
        items = sections.flatMap { [Item.header($0.kind)] + $0.rows.map(Item.row) }
        table.reloadData()
        let rows = rowIndexes
        let index = rows.first { index in
            if case .row(let row) = items[index] { return row.kind == selected?.kind && row.id == selected?.id }
            return false
        }
        select(index ?? rows.first)
        let text = query.trimmingCharacters(in: .whitespaces)
        emptyLabel.stringValue =
            text.isEmpty ? String(localized: "Type to search commands, folders and tabs") : String(localized: "No results for “\(text)”")
        emptyLabel.isHidden = !items.isEmpty
    }

    private var rowIndexes: [Int] {
        items.indices.filter { if case .row = items[$0] { true } else { false } }
    }

    private func select(_ index: Int?) {
        if let index {
            table.selectRowIndexes([index], byExtendingSelection: false)
            // the first result brings its section's title back into view
            table.scrollRowToVisible(index == rowIndexes.first ? 0 : index)
        } else {
            table.deselectAll(nil)
        }
        showHints()
    }

    private func showHints() {
        var hints = [String(localized: "↑↓ Move")]
        switch selectedRow?.kind {
        case .command, nil: hints.append(String(localized: "↩ Run"))
        case .folder: hints += [String(localized: "↩ Go"), String(localized: "⌘↩ Open in new tab")]
        case .tab: hints.append(String(localized: "↩ Go"))
        }
        hints.append(String(localized: "esc Close"))
        footer.stringValue = hints.joined(separator: "     ")
    }

    private func move(_ delta: Int) {
        let rows = rowIndexes
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex(of: table.selectedRow) ?? (delta > 0 ? rows.count - 1 : 0)
        select(rows[(current + delta + rows.count) % rows.count])
        // the keyboard stays in the field: say what is selected, VoiceOver cannot see it move
        if let row = selectedRow { announce([row.title, row.hint].filter { !$0.isEmpty }.joined(separator: ", ")) }
    }

    private func announce(_ text: String) {
        NSAccessibility.post(
            element: field, notification: .announcementRequested,
            userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: choosing

    func openSelectionInNewTab() {
        if let row = selectedRow { choose(row, inNewTab: true) }
    }

    private func choose(_ row: PaletteRow, inNewTab: Bool) {
        guard let controller else { return }
        let paneID = paneID
        switch row.kind {
        case .command:
            guard let entry = entries.first(where: { $0.command.id == row.id }) else { return }
            dismissThen {
                if Self.run(entry.action, in: controller, paneID: paneID) { PaletteStore.shared.note(command: entry.command.id) }
            }
        case .folder:
            let url = PathUtil.url(row.id)
            dismissThen {
                if inNewTab {
                    controller.context.openInNewTab(url)
                } else {
                    controller.context.model.navigate(paneID, to: url)
                }
            }
        case .tab:
            guard let tab = tabs.controllers[row.id] else { return }
            dismissThen { WindowManager.show(tab) }
        }
    }

    private static func run(_ action: PaletteCatalog.Action, in controller: BrowserWindowController, paneID: PaneID) -> Bool {
        switch action {
        case .command(let id):
            return CommandDispatcher.shared.run(commandID: id, in: controller.context.commandContext(paneID: paneID))
        case .menuItem(let item):
            guard let window = controller.window, let action = item.action, let target = PaletteCatalog.target(of: item, in: window)
            else { return false }
            return NSApp.sendAction(action, to: target, from: item)
        }
    }

    @objc private func rowClicked() {
        guard table.clickedRow >= 0, table.clickedRow < items.count, case .row(let row) = items[table.clickedRow] else { return }
        choose(row, inNewTab: NSApp.currentEvent?.modifierFlags.contains(.command) == true)
    }

    // MARK: the field

    @objc private func searched() { reload() }

    func controlTextDidChange(_ obj: Notification) {
        reload()
        let count = rowIndexes.count
        if !query.isEmpty { announce(count == 1 ? String(localized: "1 result") : String(localized: "\(count) results")) }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if let row = selectedRow { choose(row, inNewTab: false) }
        case #selector(NSResponder.cancelOperation(_:)):
            dismissThen {}  // Esc closes, it does not only empty the field
        case #selector(NSResponder.moveDown(_:)):
            move(1)
        case #selector(NSResponder.moveUp(_:)):
            move(-1)
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            break  // there is nowhere else for the keyboard to go
        default:
            return false
        }
        return true
    }

    // MARK: table

    private func refreshFolderIcons(of paths: Set<String>) {
        var rows = IndexSet()
        for (index, item) in items.enumerated() {
            if case .row(let row) = item, row.kind == .folder, paths.contains(row.id) { rows.insert(index) }
        }
        if !rows.isEmpty { table.reloadData(forRowIndexes: rows, columnIndexes: IndexSet(integer: 0)) }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
        if case .header = items[row] { return true }
        return false
    }

    /// Only results can be selected, and a click on a title or on the empty part of the list keeps the one that is: there is always
    /// something for ↩ to run.
    func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
        let results = proposed.filteredIndexSet { if case .row = items[$0] { true } else { false } }
        return results.isEmpty ? tableView.selectedRowIndexes : results
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        if case .header = items[row] { return 26 }
        return 28
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        if case .row = items[row] { return SuggestionRowView() }  // the accent highlight, though the field has the keyboard
        return nil
    }

    func tableViewSelectionDidChange(_ notification: Notification) { showHints() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row index: Int) -> NSView? {
        switch items[index] {
        case .header(let kind):
            let cell = PaletteHeaderCell()
            cell.configure(Self.title(of: kind))
            cell.setAccessibilityIdentifier("palette.section:\(kind.rawValue)")
            cell.setAccessibilityLabel(Self.title(of: kind))
            return cell
        case .row(let row):
            let cell = PaletteCell()
            cell.configure(row, icon: icon(of: row), trailingText: row.shortcut.isEmpty ? Self.text(of: row.tag) : row.shortcut)
            cell.setAccessibilityIdentifier("palette.row:\(row.id)")
            return cell
        }
    }

    private func icon(of row: PaletteRow) -> NSImage {
        switch row.kind {
        case .folder: return AppServices.shared.icons.pathIcon(row.id, size: Metrics.rowIconSize)
        case .tab: return NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil) ?? NSImage()
        case .command:
            let symbol = row.isChecked ? "checkmark" : "command"
            return NSImage(systemSymbolName: symbol, accessibilityDescription: row.isChecked ? String(localized: "On") : nil) ?? NSImage()
        }
    }

    static func title(of kind: PaletteSectionKind) -> String {
        switch kind {
        case .recentCommands: String(localized: "Recent commands")
        case .recentFolders: String(localized: "Recent folders")
        case .commands: String(localized: "Commands")
        case .folders: String(localized: "Folders")
        case .tabs: String(localized: "Tabs")
        }
    }

    static func text(of tag: PaletteTag) -> String {
        switch tag {
        case .none: ""
        case .favorite: String(localized: "Favorite")
        case .recent: String(localized: "Recent")
        case .current: String(localized: "Current")
        case .tab: String(localized: "Tab")
        }
    }
}
