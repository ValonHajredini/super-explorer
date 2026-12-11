import AppKit
import SuperExplorerCore

/// "Apps for “Projects”": the sheet that chooses what a folder's "Open here" bar offers (the LauncherSetup artboard).
///
/// - **Same as <ancestor>** — the folder has no set of its own and uses what it inherits (Save removes its own set: the reset);
///   **Custom apps for this folder** — its own list. Editing the list while "Same as" is chosen turns it into Custom (on a copy).
/// - The list is a stock table: App (icon and name, or a command's name and text), Show when (Always, a ready-made condition or a
///   pattern of your own), Shortcut (⌥1…⌥9). Rows reorder by dragging, by ⌥↑ / ⌥↓, by the row menu and by VoiceOver actions.
/// - "Use in all subfolders of <folder>" says whether the set is inherited; a subfolder with a set of its own overrides it.
/// - Nothing is written until Save; Esc / Cancel leave everything as it was.
///
/// All the rules (what "same as" names, override, reset, reordering) are `LauncherDraft` in Core; this view only shows them.
final class LauncherSetupSheet: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private static let rowType = NSPasteboard.PasteboardType("app.superexplorer.launcher-row")

    /// Show the sheet for `folder` on `window` (nothing happens while the window already has a sheet).
    /// `pickAppFirst` starts the "Choose an app" panel at once: the bar's "Add app" button.
    static func present(folder: URL, in window: NSWindow, pickAppFirst: Bool = false) {
        guard window.attachedSheet == nil, let presenter = window.contentViewController else { return }
        let sheet = LauncherSetupSheet(folder: folder)
        presenter.presentAsSheet(sheet)
        if pickAppFirst { DispatchQueue.main.async { sheet.addApp() } }
    }

    private let folder: URL
    private let folderName: String
    private var draft: LauncherDraft
    private let inherited: LauncherResolved
    private let originalSets: [String: LauncherSet]

    private let titleLabel = NSTextField(labelWithString: "")
    private let explainer = NSTextField(wrappingLabelWithString: "")
    private let originLabel = NSTextField(labelWithString: "")
    private var sameRadio = NSButton()
    private var customRadio = NSButton()
    private let resetButton = NSButton(title: String(localized: "Reset to Inherited"), target: nil, action: nil)
    private let table = LauncherTable()
    private let scroll = NSScrollView()
    private let addAppButton = NSButton(title: String(localized: "Add App…"), target: nil, action: nil)
    private let addCommandButton = NSButton(title: String(localized: "Add Command…"), target: nil, action: nil)
    private let removeButton = NSButton(title: String(localized: "Remove"), target: nil, action: nil)
    private var inheritCheck = NSButton()
    private let inheritNote = NSTextField(wrappingLabelWithString: String(localized: "A subfolder with its own apps overrides this."))
    private let problemLabel = NSTextField(wrappingLabelWithString: "")
    private let cancelButton = NSButton(title: String(localized: "Cancel"), target: nil, action: nil)
    private let saveButton = NSButton(title: String(localized: "Save"), target: nil, action: nil)
    private var applying = false

    init(folder: URL) {
        self.folder = folder.fileNormalized
        let store = LauncherStore.shared
        let name = PathUtil.folderTitle(self.folder, rootName: String(localized: "Macintosh HD"))
        self.folderName = name
        originalSets = store.sets
        let initial = LauncherDraft.initial(
            for: self.folder.path, saved: store.sets, defaultItems: store.defaultItems, home: AppServices.shared.environment.home.path)
        draft = initial.draft
        inherited = initial.inherited
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: building

    override func loadView() {
        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.stringValue = String(localized: "Apps for “\(folderName)”")
        titleLabel.launcherIdentifier("launcher.sheet.title")
        titleLabel.lineBreakMode = .byTruncatingMiddle

        explainer.stringValue = String(
            localized: "These apps appear in the Open here bar. Each one opens with this folder (or the selected subfolder) as its working directory.")
        explainer.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        explainer.textColor = .secondaryLabelColor
        explainer.preferredMaxLayoutWidth = 520

        originLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        originLabel.textColor = .secondaryLabelColor
        originLabel.lineBreakMode = .byTruncatingMiddle
        originLabel.launcherIdentifier("launcher.sheet.origin")

        sameRadio = NSButton(radioButtonWithTitle: "", target: self, action: #selector(pickSource(_:)))
        customRadio = NSButton(radioButtonWithTitle: String(localized: "Custom apps for this folder"), target: self, action: #selector(pickSource(_:)))
        sameRadio.launcherIdentifier("launcher.source.same")
        customRadio.launcherIdentifier("launcher.source.custom")
        sameRadio.lineBreakMode = .byTruncatingTail
        resetButton.target = self
        resetButton.action = #selector(resetToInherited)
        resetButton.controlSize = .small
        resetButton.bezelStyle = .rounded
        resetButton.launcherIdentifier("launcher.reset")
        resetButton.toolTip = String(localized: "Go back to the apps this folder inherits and drop its own list")
        let customRow = NSStackView(views: [customRadio, NSView(), resetButton])
        customRow.orientation = .horizontal
        customRow.distribution = .fill

        configureTable()

        for (button, action, id) in [
            (addAppButton, #selector(addApp), "launcher.add-app"), (addCommandButton, #selector(addCommand), "launcher.add-command"),
            (removeButton, #selector(removeSelected), "launcher.remove"),
        ] {
            button.target = self
            button.action = action
            button.controlSize = .small
            button.bezelStyle = .rounded
            button.launcherIdentifier(id)
        }
        addAppButton.toolTip = String(localized: "Choose an app to add to this folder's list")
        addCommandButton.toolTip = String(localized: "Add a command that runs in Terminal, in this folder")
        let listButtons = NSStackView(views: [addAppButton, addCommandButton, NSView(), removeButton])
        listButtons.orientation = .horizontal
        listButtons.spacing = 8

        inheritCheck = NSButton(checkboxWithTitle: String(localized: "Use in all subfolders of “\(folderName)”"), target: self, action: #selector(toggleInherit))
        inheritCheck.launcherIdentifier("launcher.inherit")
        inheritNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        inheritNote.textColor = .secondaryLabelColor
        inheritNote.preferredMaxLayoutWidth = 500

        problemLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        problemLabel.textColor = .systemRed
        problemLabel.preferredMaxLayoutWidth = 520
        problemLabel.isHidden = true
        problemLabel.launcherIdentifier("launcher.sheet.problem")

        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        cancelButton.keyEquivalent = "\u{1B}"
        cancelButton.launcherIdentifier("launcher.cancel")
        saveButton.target = self
        saveButton.action = #selector(save)
        saveButton.keyEquivalent = "\r"
        saveButton.launcherIdentifier("launcher.save")
        let footer = NSStackView(views: [NSView(), cancelButton, saveButton])
        footer.orientation = .horizontal
        footer.spacing = 10

        let inheritBlock = NSStackView(views: [inheritCheck, inheritNote])
        inheritBlock.orientation = .vertical
        inheritBlock.alignment = .leading
        inheritBlock.spacing = 2
        inheritNote.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let stack = NSStackView(views: [
            titleLabel, explainer, originLabel, sameRadio, customRow, scroll, listButtons, inheritBlock, problemLabel, footer,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(4, after: titleLabel)
        stack.setCustomSpacing(14, after: originLabel)
        stack.setCustomSpacing(16, after: inheritBlock)
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 22, bottom: 18, right: 22)
        for view in [explainer, originLabel, customRow, scroll, listButtons, inheritBlock, problemLabel, footer, titleLabel, sameRadio] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -44).isActive = true
        }
        let root = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: 580),
            scroll.heightAnchor.constraint(equalToConstant: 224),
        ])
        view = root
        refresh()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(table)
    }

    private func configureTable() {
        func column(_ id: String, _ title: String, width: CGFloat, min: CGFloat) -> NSTableColumn {
            let c = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(id))
            c.title = title
            c.width = width
            c.minWidth = min
            return c
        }
        let appColumn = column("app", String(localized: "App"), width: 200, min: 150)
        let whenColumn = column("when", String(localized: "Show when"), width: 260, min: 160)
        let keyColumn = column("key", String(localized: "Keys"), width: 62, min: 50)
        keyColumn.maxWidth = 80
        for c in [appColumn, whenColumn, keyColumn] { table.addTableColumn(c) }
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        table.style = .inset
        table.usesAlternatingRowBackgroundColors = false
        table.allowsMultipleSelection = false
        table.allowsEmptySelection = true
        table.allowsColumnReordering = false
        table.allowsColumnResizing = false
        table.focusRingType = .none
        table.dataSource = self
        table.delegate = self
        table.registerForDraggedTypes([Self.rowType])
        table.setDraggingSourceOperationMask(.move, forLocal: true)
        table.draggingDestinationFeedbackStyle = .gap
        table.onMove = { [weak self] delta in self?.moveSelected(by: delta) }
        table.onDelete = { [weak self] in self?.removeSelected() }
        table.launcherIdentifier("launcher.table")
        table.setAccessibilityLabel(String(localized: "Apps for this folder"))
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.drawsBackground = true
    }

    // MARK: draft → views

    private func refresh() {
        applying = true
        defer { applying = false }
        let custom = draft.source == .custom
        sameRadio.state = custom ? .off : .on
        customRadio.state = custom ? .on : .off
        sameRadio.title = sameTitle()
        resetButton.isEnabled = custom
        inheritCheck.state = draft.inherit ? .on : .off
        inheritCheck.isEnabled = custom
        inheritNote.textColor = custom ? .secondaryLabelColor : .tertiaryLabelColor

        let resolved =
            custom
            ? LauncherResolved(folder: folder.path, items: draft.items, inherit: draft.inherit, isDefault: false)
            : inherited
        // the sheet names the set being chosen, from its own folder's point of view: "Set on Projects · used by all subfolders"
        let origin = LauncherOrigin.label(for: resolved.folder, resolved: resolved, rootName: String(localized: "Macintosh HD"))
        originLabel.attributedStringValue = Self.originString(origin)
        originLabel.toolTip = origin.text
        removeButton.isEnabled = table.selectedRow >= 0
        let selected = table.selectedRow
        table.reloadData()
        if selected >= 0, selected < draft.items.count { table.selectRowIndexes([selected], byExtendingSelection: false) }
        removeButton.isEnabled = table.selectedRow >= 0
    }

    private func sameTitle() -> String {
        let names = inherited.items.compactMap { item -> String? in item.commandTitle ?? LauncherApps.shared.app(for: item)?.name }
        let list = names.prefix(4).joined(separator: ", ") + (names.count > 4 ? "…" : "")
        let source: String
        if inherited.isDefault {
            source = String(localized: "the default apps")
        } else {
            let key = LauncherKey.normalize(inherited.folder)
            source = key == "/" ? String(localized: "Macintosh HD") : (key as NSString).lastPathComponent
        }
        return list.isEmpty ? String(localized: "Same as \(source)") : String(localized: "Same as \(source) (\(list))")
    }

    private static func originString(_ origin: LauncherOrigin) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        let text = NSMutableAttributedString(string: origin.text, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
        let range = (origin.text as NSString).range(of: origin.name)
        if range.location != NSNotFound, !origin.name.isEmpty {
            text.addAttributes(
                [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold), .foregroundColor: NSColor.labelColor], range: range)
        }
        return text
    }

    private func showProblem(_ message: String?) {
        problemLabel.stringValue = message ?? ""
        problemLabel.isHidden = message == nil
    }

    // MARK: editing the draft

    /// Any edit of the list makes it the folder's own: "Same as …" turns into "Custom" with the copy that was shown.
    private func ensureCustom() { draft.source = .custom }

    @objc private func pickSource(_ sender: NSButton) {
        showProblem(nil)
        if sender === sameRadio {
            resetToInherited()
        } else {
            ensureCustom()
            refresh()
        }
    }

    @objc private func resetToInherited() {
        showProblem(nil)
        draft = LauncherDraft(source: .inherit, items: inherited.items.map { $0.cloned() }, inherit: true)
        refresh()
    }

    @objc private func toggleInherit() {
        guard !applying else { return }
        draft.inherit = inheritCheck.state == .on
        refresh()
    }

    @objc func addApp() {
        showProblem(nil)
        LauncherAppPicker.pick(from: view.window) { [weak self] url in
            guard let self, let url, let app = LauncherApps.shared.app(at: url) else { return }
            self.ensureCustom()
            if let existing = self.draft.items.firstIndex(where: { $0.appPath == app.url.path }) {
                self.refresh()
                self.table.selectRowIndexes([existing], byExtendingSelection: false)
                return
            }
            self.draft.items.append(LauncherApps.shared.item(for: app))
            self.refresh()
            self.select(row: self.draft.items.count - 1)
        }
    }

    @objc private func addCommand() {
        showProblem(nil)
        ensureCustom()
        draft.items.append(.command(label: "", ""))
        refresh()
        let row = draft.items.count - 1
        select(row: row)
        // the new row asks for its command at once
        if let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true) as? LauncherAppCell {
            view.window?.makeFirstResponder(cell.commandField)
        }
    }

    @objc private func removeSelected() {
        let row = table.selectedRow
        guard row >= 0, row < draft.items.count else { return }
        showProblem(nil)
        ensureCustom()
        draft.items.remove(at: row)
        refresh()
        if !draft.items.isEmpty { select(row: min(row, draft.items.count - 1)) }
    }

    private func moveSelected(by delta: Int) {
        let row = table.selectedRow
        guard row >= 0, row < draft.items.count else { return }
        move(row: row, by: delta)
    }

    private func move(row: Int, by delta: Int) {
        guard row >= 0, row < draft.items.count else { return }
        let id = draft.items[row].id
        ensureCustom()
        draft.items = LauncherDraft.moved(draft.items, id: id, by: delta)
        refresh()
        if let index = draft.items.firstIndex(where: { $0.id == id }) { select(row: index) }
    }

    private func select(row: Int) {
        guard row >= 0, row < draft.items.count else { return }
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    // MARK: Save / Cancel

    @objc private func cancel() { dismiss(nil) }

    override func cancelOperation(_ sender: Any?) { dismiss(nil) }

    @objc private func save() {
        // finish an edit that is still in the field
        view.window?.makeFirstResponder(nil)
        if draft.source == .custom {
            if let item = draft.blankPatternItem, let row = draft.items.firstIndex(where: { $0.id == item.id }) {
                select(row: row)
                showProblem(String(localized: "Type a pattern for “\(title(of: item))”, such as *.xcodeproj, or choose Always."))
                return
            }
            for (row, item) in draft.items.enumerated() {
                guard case .command(_, let command) = item.kind, let problem = LauncherCommand.problem(with: command) else { continue }
                select(row: row)
                showProblem(String(localized: "The command for “\(title(of: item))” cannot be used: \(problem.message)"))
                return
            }
        }
        LauncherStore.shared.setSets(draft.applied(to: LauncherStore.shared.sets, folder: folder.path))
        dismiss(nil)
    }

    private func title(of item: LauncherItem) -> String {
        item.commandTitle ?? LauncherApps.shared.app(for: item)?.name ?? ""
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { draft.items.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard draft.items.indices.contains(row) else { return 30 }
        let item = draft.items[row]
        return item.isCommand || item.showWhen.choice == .custom ? 50 : 30
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard draft.items.indices.contains(row), let tableColumn else { return nil }
        let item = draft.items[row]
        let dimmed = draft.source == .inherit
        switch tableColumn.identifier.rawValue {
        case "app":
            let cell = LauncherAppCell()
            cell.configure(item: item, dimmed: dimmed)
            for field in [cell.nameField, cell.commandField] where field.isEditable { field.delegate = self }
            return cell
        case "when":
            let cell = LauncherWhenCell()
            cell.configure(item: item, dimmed: dimmed)
            cell.popUp.target = self
            cell.popUp.action = #selector(whenChanged(_:))
            cell.patternField.delegate = self
            return cell
        default:
            let cell = NSTableCellView()
            let label = NSTextField(labelWithString: row < LauncherRules.shortcutCount ? "⌥\(row + 1)" : "")
            label.textColor = dimmed ? .tertiaryLabelColor : .secondaryLabelColor
            label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setAccessibilityLabel(row < LauncherRules.shortcutCount ? String(localized: "Shortcut: Option \(row + 1)") : "")
            cell.addSubview(label)
            cell.textField = label
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = NSTableRowView()
        if draft.items.indices.contains(row) {
            view.setAccessibilityIdentifier("launcher.row:\(draft.items[row].id)")
            view.setAccessibilityLabel(title(of: draft.items[row]))
        }
        return view
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        rowView.setAccessibilityCustomActions([
            NSAccessibilityCustomAction(name: String(localized: "Move Up")) { [weak self, weak rowView] in
                guard let self, let rowView else { return false }
                self.move(row: self.table.row(for: rowView), by: -1)
                return true
            },
            NSAccessibilityCustomAction(name: String(localized: "Move Down")) { [weak self, weak rowView] in
                guard let self, let rowView else { return false }
                self.move(row: self.table.row(for: rowView), by: 1)
                return true
            },
        ])
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        removeButton.isEnabled = table.selectedRow >= 0
    }

    // the row's own menu: Move Up / Move Down / Remove (the keyboard and VoiceOver reach the same)
    func menu(forRow row: Int) -> NSMenu? {
        guard draft.items.indices.contains(row) else { return nil }
        let menu = NSMenu()
        let up = NSMenuItem(title: String(localized: "Move Up"), action: #selector(menuMoveUp(_:)), keyEquivalent: "")
        let down = NSMenuItem(title: String(localized: "Move Down"), action: #selector(menuMoveDown(_:)), keyEquivalent: "")
        let remove = NSMenuItem(title: String(localized: "Remove"), action: #selector(menuRemove(_:)), keyEquivalent: "")
        up.isEnabled = row > 0
        down.isEnabled = row < draft.items.count - 1
        for item in [up, down, remove] {
            item.target = self
            item.tag = row
            menu.addItem(item)
        }
        return menu
    }

    @objc private func menuMoveUp(_ sender: NSMenuItem) { move(row: sender.tag, by: -1) }
    @objc private func menuMoveDown(_ sender: NSMenuItem) { move(row: sender.tag, by: 1) }
    @objc private func menuRemove(_ sender: NSMenuItem) {
        select(row: sender.tag)
        removeSelected()
    }

    // drag to reorder
    func tableView(_ tableView: NSTableView, pasteboardWriterForRow row: Int) -> NSPasteboardWriting? {
        guard draft.items.indices.contains(row) else { return nil }
        let item = NSPasteboardItem()
        item.setString(draft.items[row].id, forType: Self.rowType)
        return item
    }

    func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation operation: NSTableView.DropOperation) -> NSDragOperation {
        guard info.draggingPasteboard.string(forType: Self.rowType) != nil else { return [] }
        if operation == .on { tableView.setDropRow(row, dropOperation: .above) }
        return .move
    }

    func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
        guard let id = info.draggingPasteboard.string(forType: Self.rowType) else { return false }
        return drop(id: id, toSlot: row)
    }

    // MARK: e2e seam

    /// What the last `launcher.e2e-drag` did (`features.launcher.e2eDrag`).
    private(set) static var lastE2EDrag: [String: Any] = [:]

    /// **e2e only** (`SE_E2E=1`, command `launcher.e2e-drag`): a test cannot finish a native drag session, so it names the job in
    /// `<SE_USER_DATA>/e2e-launcher-drag.json` — `{"row": 0, "slot": 3}`: the row's own pasteboard writer is read back (what the
    /// table puts on the drag pasteboard), then the table's `validateDrop` proposal rules and `drop(id:toSlot:)` run on it, as a
    /// drop BETWEEN rows would (`slot` = the insertion index the line shows, 0…count).
    static func runE2EDrag(in window: NSWindow?) {
        struct Job: Decodable {
            var row: Int
            var slot: Int
        }
        let file = AppServices.shared.environment.userData.appendingPathComponent("e2e-launcher-drag.json")
        guard let data = try? Data(contentsOf: file), let job = try? JSONDecoder().decode(Job.self, from: data) else {
            lastE2EDrag = ["error": "no job"]
            return
        }
        guard let sheet = window?.attachedSheet?.contentViewController as? LauncherSetupSheet else {
            lastE2EDrag = ["error": "no setup sheet"]
            return
        }
        guard let writer = sheet.tableView(sheet.table, pasteboardWriterForRow: job.row) as? NSPasteboardItem,
            let id = writer.string(forType: rowType)
        else {
            lastE2EDrag = ["error": "no pasteboard writer for row \(job.row)"]
            return
        }
        lastE2EDrag = ["accepted": sheet.drop(id: id, toSlot: job.slot), "row": job.row, "slot": job.slot]
    }

    /// An item dropped between rows (slot = the table's insertion index).
    @discardableResult
    func drop(id: String, toSlot slot: Int) -> Bool {
        let moved = LauncherDraft.moved(draft.items, id: id, toSlot: slot)
        guard moved != draft.items else { return false }
        ensureCustom()
        draft.items = moved
        refresh()
        if let index = draft.items.firstIndex(where: { $0.id == id }) { select(row: index) }
        return true
    }

    // MARK: cells' controls

    @objc private func whenChanged(_ sender: NSPopUpButton) {
        let row = table.row(for: sender)
        guard draft.items.indices.contains(row) else { return }
        let tag = sender.selectedItem?.tag ?? 0
        let choice: LauncherShowWhen.Choice
        switch tag {
        case 0: choice = .always
        case 100: choice = .custom
        default: choice = LauncherWhenPreset.all.indices.contains(tag - 1) ? .preset(LauncherWhenPreset.all[tag - 1]) : .always
        }
        showProblem(nil)
        ensureCustom()
        draft.items[row].showWhen = LauncherShowWhen.from(choice: choice, previous: draft.items[row].showWhen)
        refresh()
        select(row: row)
        // choosing "Custom pattern…" asks for the pattern at once
        if choice == .custom, let cell = table.view(atColumn: 1, row: row, makeIfNecessary: true) as? LauncherWhenCell {
            view.window?.makeFirstResponder(cell.patternField)
        }
    }

    /// The row whose field is being typed in is the selected one (Remove and ⌥↑ / ⌥↓ then mean that row).
    func controlTextDidBeginEditing(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        let row = table.row(for: field)
        if row >= 0, table.selectedRow != row { table.selectRowIndexes([row], byExtendingSelection: false) }
    }

    func controlTextDidChange(_ notification: Notification) {
        guard !applying, let field = notification.object as? NSTextField else { return }
        let row = table.row(for: field)
        guard draft.items.indices.contains(row) else { return }
        showProblem(nil)
        ensureCustom()
        sameRadio.state = .off
        customRadio.state = .on
        resetButton.isEnabled = true
        inheritCheck.isEnabled = true
        switch field.identifier?.rawValue {
        case "launcher.field.pattern":
            draft.items[row].showWhen = .custom(text: field.stringValue)
            if field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty { draft.items[row].showWhen = .has([""]) }
        case "launcher.field.name":
            if case .command(_, let command) = draft.items[row].kind { draft.items[row].kind = .command(label: field.stringValue, command: command) }
        case "launcher.field.command":
            if case .command(let label, _) = draft.items[row].kind { draft.items[row].kind = .command(label: label, command: field.stringValue) }
        default: break
        }
    }
}

// MARK: - table and cells

/// The table that also takes ⌥↑ / ⌥↓ (move the row), Delete (remove it) and offers a menu on a row.
final class LauncherTable: NSTableView {
    var onMove: ((Int) -> Void)?
    var onDelete: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // arrow keys also carry .numericPad / .function: only the four real modifiers count
        if flags.intersection([.command, .shift, .option, .control]) == .option, let special = event.specialKey {
            if special == .upArrow { onMove?(-1); return }
            if special == .downArrow { onMove?(1); return }
        }
        // (forward delete carries .function, so again only the four real modifiers count)
        if flags.intersection([.command, .shift, .option, .control]).isEmpty, event.keyCode == 51 || event.keyCode == 117 {  // delete, forward delete
            onDelete?()
            return
        }
        super.keyDown(with: event)
    }

    /// A click on a command's name / command or a pattern starts typing at once (a table would select the row first and wait for a second click).
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if responder is NSTextField { return true }
        return super.validateProposedFirstResponder(responder, for: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let row = self.row(at: convert(event.locationInWindow, from: nil))
        guard row >= 0, let sheet = delegate as? LauncherSetupSheet else { return nil }
        selectRowIndexes([row], byExtendingSelection: false)
        return sheet.menu(forRow: row)
    }
}

/// The App column: an app (its icon and name) or a command (a name and the command text, both editable in place).
final class LauncherAppCell: NSTableCellView {
    let nameField = NSTextField()
    let commandField = NSTextField()
    private let icon = NSImageView()

    func configure(item: LauncherItem, dimmed: Bool) {
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.imageScaling = .scaleProportionallyDown
        addSubview(icon)
        imageView = icon

        let text = NSStackView()
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 2
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(text)
        text.addArrangedSubview(nameField)
        nameField.translatesAutoresizingMaskIntoConstraints = false
        commandField.translatesAutoresizingMaskIntoConstraints = false

        switch item.kind {
        case .app(let path, let bundleID):
            let app = LauncherApps.shared.app(path: path, bundleID: bundleID)
            icon.image = app.map { LauncherApps.shared.icon(for: $0, size: 20) } ?? AppServices.shared.icons.pathIcon("/Applications", size: 20)
            nameField.isEditable = false
            nameField.isBordered = false
            nameField.drawsBackground = false
            nameField.stringValue = app.map(\.name) ?? String(localized: "\((path as NSString).lastPathComponent) (not installed)")
            nameField.font = .systemFont(ofSize: NSFont.systemFontSize)
            nameField.textColor = app == nil ? .tertiaryLabelColor : (dimmed ? .secondaryLabelColor : .labelColor)
            nameField.lineBreakMode = .byTruncatingTail
            nameField.launcherLabel(nameField.stringValue)
            nameField.launcherIdentifier("launcher.name:\(item.id)")
            icon.alphaValue = dimmed ? 0.6 : 1
        case .command(let label, let command):
            icon.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: String(localized: "Command"))?
                .withSymbolConfiguration(.init(pointSize: 14, weight: .regular))
            icon.contentTintColor = dimmed ? .tertiaryLabelColor : .secondaryLabelColor
            for field in [nameField, commandField] {
                field.isEditable = true
                field.isBordered = false
                field.drawsBackground = false
                field.focusRingType = .default
                field.lineBreakMode = .byTruncatingTail
                field.usesSingleLineMode = true
            }
            nameField.stringValue = label
            nameField.placeholderString = String(localized: "Name (optional)")
            nameField.font = .systemFont(ofSize: NSFont.systemFontSize)
            nameField.textColor = dimmed ? .secondaryLabelColor : .labelColor
            nameField.identifier = NSUserInterfaceItemIdentifier("launcher.field.name")
            nameField.launcherIdentifier("launcher.name:\(item.id)")
            nameField.launcherLabel(String(localized: "Command name"))
            commandField.stringValue = command
            commandField.placeholderString = String(localized: "Command, for example npm run dev")
            commandField.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            commandField.textColor = .secondaryLabelColor
            commandField.identifier = NSUserInterfaceItemIdentifier("launcher.field.command")
            commandField.launcherIdentifier("launcher.command:\(item.id)")
            commandField.launcherLabel(String(localized: "Command"))
            text.addArrangedSubview(commandField)
            commandField.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
        }
        nameField.widthAnchor.constraint(equalTo: text.widthAnchor).isActive = true
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 20),
            icon.heightAnchor.constraint(equalToConstant: 20),
            text.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 8),
            text.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
}

/// The Show when column: a pop-up (Always, the ready-made conditions, Custom pattern…) and, for a custom one, its pattern field.
final class LauncherWhenCell: NSTableCellView {
    let popUp = NSPopUpButton(frame: .zero, pullsDown: false)
    let patternField = NSTextField()

    func configure(item: LauncherItem, dimmed: Bool) {
        popUp.controlSize = .small
        popUp.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        popUp.removeAllItems()
        popUp.addItem(withTitle: String(localized: "Always"))
        popUp.lastItem?.tag = 0
        for (index, preset) in LauncherWhenPreset.all.enumerated() {
            popUp.addItem(withTitle: preset.title)
            popUp.lastItem?.tag = index + 1
        }
        popUp.menu?.addItem(.separator())
        popUp.addItem(withTitle: String(localized: "Custom pattern…"))
        popUp.lastItem?.tag = 100
        switch item.showWhen.choice {
        case .always: popUp.selectItem(withTag: 0)
        case .preset(let preset): popUp.selectItem(withTag: (LauncherWhenPreset.all.firstIndex(of: preset) ?? 0) + 1)
        case .custom: popUp.selectItem(withTag: 100)
        }
        popUp.launcherIdentifier("launcher.when:\(item.id)")
        popUp.launcherLabel(String(localized: "Show when"))
        popUp.alphaValue = dimmed ? 0.6 : 1

        patternField.controlSize = .small
        patternField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        patternField.placeholderString = "*.csproj, *.sln"
        patternField.stringValue = item.showWhen.patternText
        patternField.identifier = NSUserInterfaceItemIdentifier("launcher.field.pattern")
        patternField.launcherIdentifier("launcher.pattern:\(item.id)")
        patternField.launcherLabel(String(localized: "Pattern"))
        patternField.isHidden = item.showWhen.choice != .custom
        patternField.usesSingleLineMode = true

        let stack = NSStackView(views: [popUp, patternField])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 3
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        popUp.translatesAutoresizingMaskIntoConstraints = false
        patternField.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            popUp.widthAnchor.constraint(equalTo: stack.widthAnchor),
            patternField.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }
}
