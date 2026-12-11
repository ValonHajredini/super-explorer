import AppKit
import SuperExplorerCore

/// Go to Folder (⇧⌘G, and Hap's ⌘L): a sheet to type or paste a path. `~` expands, a pasted file path opens its folder with
/// the file selected, and a dropdown suggests matching subfolders while you type (↓ / ↑ move, Tab or → complete, a click picks).
/// Enter goes exactly where you typed (Q2.12) — see `GoToFolderViewController` for how late answers are kept from changing that.
enum GoToFolder {
    static func present(in context: CommandContext) {
        guard let window = context.window.window, window.attachedSheet == nil else { return }
        let sheet = GoToFolderViewController(context: context)
        (window.contentViewController ?? window.windowController?.contentViewController)?.presentAsSheet(sheet)
    }
}

final class GoToFolderViewController: NSViewController, NSTextFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    typealias Rules = PathFieldRules

    private let context: CommandContext
    private let field = NSTextField()
    private let errorLabel = NSTextField(labelWithString: "")
    private let table = NSTableView()
    private let scroll = NSScrollView()
    private var listHeight: NSLayoutConstraint!
    private let goButton = NSButton(title: String(localized: "Go"), target: nil, action: nil)
    private let cancelButton = NSButton(title: String(localized: "Cancel"), target: nil, action: nil)

    // The field never trusts "the list on screen": answers come back later than the keystroke that asked and in any order
    // (a busy machine, a slow disk), so every question and every Enter carries a ticket and the text it was for.
    private var list: Rules.Suggestions?
    private var highlight = -1
    private var askTicket = 0
    /// The text a suggestion question is out for (waiting out its debounce, or in flight); nil = none.
    private var asking: String?
    /// ↓ / ↑ pressed while the list for the current text was still on its way, replayed when it lands.
    private var moves: [Int] = []
    /// Enter pressed after such a ↓ / ↑: it goes where they land, once the list has arrived.
    private var enterWaits = false
    /// Ticket of the newest Enter / click: only its answer navigates; typing on or closing voids it.
    private var goTicket = 0
    private var suggestTask: Task<Void, Never>?

    private static let rowHeight: CGFloat = 22
    private static let maxVisibleRows = 6

    init(context: CommandContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: view

    override func loadView() {
        let title = NSTextField(labelWithString: String(localized: "Go to the folder:"))
        title.font = .boldSystemFont(ofSize: NSFont.systemFontSize)

        field.placeholderString = String(localized: "~/Documents")
        field.stringValue = Self.initialText(for: context.pane.path)
        field.delegate = self
        field.bezelStyle = .roundedBezel
        field.lineBreakMode = .byTruncatingHead
        field.cell?.sendsActionOnEndEditing = false
        Self.identify(field, "gotofolder.field", label: String(localized: "Folder path"))
        (field.cell as? NSTextFieldCell)?.usesSingleLineMode = true

        errorLabel.textColor = .systemRed
        errorLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        errorLabel.lineBreakMode = .byTruncatingMiddle
        errorLabel.isHidden = true
        Self.identify(errorLabel, "gotofolder.error")

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("name"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = Self.rowHeight
        table.style = .plain
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked)
        table.refusesFirstResponder = true  // the keyboard stays in the field
        table.focusRingType = .none
        table.allowsEmptySelection = true
        table.setAccessibilityIdentifier("gotofolder.list")
        table.setAccessibilityLabel(String(localized: "Folder suggestions"))
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .bezelBorder
        scroll.isHidden = true

        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.target = self
        cancelButton.action = #selector(cancel(_:))
        Self.identify(cancelButton, "gotofolder.cancel", label: String(localized: "Cancel"))
        goButton.keyEquivalent = "\r"
        goButton.target = self
        goButton.action = #selector(goPressed(_:))
        Self.identify(goButton, "gotofolder.go", label: String(localized: "Go"))
        let buttons = NSStackView(views: [NSView(), cancelButton, goButton])
        buttons.orientation = .horizontal
        buttons.spacing = 12

        let stack = NSStackView(views: [title, field, errorLabel, scroll, buttons])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.setCustomSpacing(16, after: scroll)
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 20, bottom: 16, right: 20)
        for row in [field, errorLabel, scroll, buttons] {
            row.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -40).isActive = true
        }

        let root = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        listHeight = scroll.heightAnchor.constraint(equalToConstant: 0)
        listHeight.isActive = true
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            root.widthAnchor.constraint(equalToConstant: 480),
        ])
        view = root
        view.setAccessibilityIdentifier("gotofolder")
    }

    /// A control is seen by accessibility through its cell: the identifier goes on both (a test finds controls by it).
    private static func identify(_ control: NSControl, _ id: String, label: String? = nil) {
        control.setAccessibilityIdentifier(id)
        control.cell?.setAccessibilityIdentifier(id)
        if let label {
            control.setAccessibilityLabel(label)
            control.cell?.setAccessibilityLabel(label)
        }
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        view.window?.makeFirstResponder(field)
        field.currentEditor()?.selectAll(nil)  // the whole path is selected: typing replaces it, an arrow edits it
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        suggestTask?.cancel()
        goTicket += 1  // an answer that comes back now finds nobody to navigate for
        askTicket += 1
    }

    /// The text the sheet opens with: the folder the pane is in, with a trailing slash so typing continues inside it.
    static func initialText(for folder: URL) -> String { PathInput.completion(for: folder) }

    // MARK: what the field holds

    /// What is in the field right now (the last callback can be a keystroke behind).
    private var liveText: String { field.currentEditor()?.string ?? field.stringValue }

    private var cwd: URL { context.pane.path }
    private var home: URL { context.services.environment.home }

    // MARK: typing

    func controlTextDidChange(_ obj: Notification) {
        setError(nil)
        highlight = -1  // the highlighted row belonged to the previous text
        moves = []
        enterWaits = false
        goTicket += 1  // an Enter for the older text must not navigate under a newer one
        suggest(liveText)
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        let text = textView.string
        // a list for an older text is never acted on; one for this text may be on its way
        let target = Rules.completionTarget(list, highlight: highlight, text: text)
        let waiting = asking == text
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            enter(text)
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            close()
            return true
        case #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)):
            let direction = selector == #selector(NSResponder.moveDown(_:)) ? 1 : -1
            if Rules.answers(list, text), let list, !list.items.isEmpty {
                highlight = Rules.moveHighlight(highlight, count: list.items.count, direction: direction)
                showHighlight()
                return true
            }
            if waiting {
                Rules.queueMove(&moves, direction)  // the list for this text is on its way: replay on arrival
                return true
            }
            return false
        case #selector(NSResponder.insertTab(_:)):
            guard target != nil || waiting else { return false }  // a fast `/Us<Tab>` must not tab out of the field
            if let target { complete(target) } else { completeTyped(text) }
            return true
        case #selector(NSResponder.moveRight(_:)):
            let atEnd = textView.selectedRange.length == 0 && textView.selectedRange.location == (text as NSString).length
            guard atEnd, target != nil || waiting else { return false }
            if let target { complete(target) } else { completeTyped(text) }
            return true
        default:
            return false
        }
    }

    // MARK: Enter

    /// Enter goes where the text in the field says right now. A suggestion counts only when the user moved onto it (↓ / ↑) on a
    /// list computed for exactly this text; otherwise a list that is late, or for older text, changes nothing (Q2.12).
    private func enter(_ text: String) {
        if let picked = Rules.pickedSuggestion(list, highlight: highlight, text: text) {
            go(picked.path)
        } else if asking == text, !moves.isEmpty {
            enterWaits = true  // ↓ landed on a list that is still coming: Enter follows it, and never an older list
            suggest(text, immediate: true)
        } else {
            go(text)
        }
    }

    @objc private func goPressed(_ sender: Any?) { enter(liveText) }
    @objc private func cancel(_ sender: Any?) { close() }

    @objc private func rowClicked() {
        // clicking a row is a pick (hovering never is)
        guard table.clickedRow >= 0, let list, table.clickedRow < list.items.count else { return }
        go(list.items[table.clickedRow].path)
    }

    private func close() { presentingViewController?.dismiss(self) }

    private func go(_ input: String) {
        // drop the pending / in-flight suggestion: its answer must not land behind an error or after we left
        suggestTask?.cancel()
        askTicket += 1
        asking = nil
        moves = []
        enterWaits = false
        goTicket += 1
        let mine = goTicket
        let (from, home) = (cwd, home)
        Task { [weak self] in
            let result = await Self.resolve(input, cwd: from, home: home)
            guard let self, mine == goTicket else { return }  // typed on, a newer Enter, or the sheet closed meanwhile
            let ctx = context
            switch result {
            case .folder(let url):
                close()
                ctx.model.navigate(ctx.paneID, to: url)
            case .file(let dir, let file):
                close()
                ctx.model.navigate(ctx.paneID, to: dir, select: [file])
            case .failure(let message):
                askTicket += 1
                setList(nil)
                setError(message)
                view.window?.makeFirstResponder(field)
            }
        }
    }

    @concurrent
    private static func resolve(_ input: String, cwd: URL, home: URL) async -> PathInput.Resolution {
        PathInput.resolve(input, cwd: cwd, home: home)
    }

    // MARK: suggestions

    /// Ask for the folders matching `input` (debounced unless `immediate`); the answer is kept only if still wanted.
    private func suggest(_ input: String, immediate: Bool = false) {
        suggestTask?.cancel()
        askTicket += 1
        let mine = askTicket
        if input.trimmingCharacters(in: .whitespaces).isEmpty {
            asking = nil
            moves = []
            setList(nil)
            return
        }
        asking = input
        let (from, home) = (cwd, home)
        let hold = context.services.environment.suggestDelayMilliseconds
        suggestTask = Task { [weak self] in
            if !immediate { try? await Task.sleep(for: .milliseconds(100)) }
            if Task.isCancelled { return }
            let items = await Self.suggestions(input, cwd: from, home: home)
            if hold > 0 { try? await Task.sleep(for: .milliseconds(hold)) }  // e2e only: a busy machine, a slow disk
            guard let self, !Task.isCancelled else { return }
            // a newer keystroke or question superseded this answer: the latest text wins
            guard Rules.takesAnswer(asked: .init(text: input, ticket: mine), now: .init(text: liveText, ticket: askTicket)) else { return }
            asking = nil
            let row = Rules.replayMoves(count: items.count, moves)
            moves = []
            setList(Rules.Suggestions(text: input, items: items), highlight: row)
            if enterWaits {
                enterWaits = false
                go(row >= 0 ? items[row].path : input)
            }
        }
    }

    @concurrent
    private static func suggestions(_ input: String, cwd: URL, home: URL) async -> [URL] {
        PathInput.suggestions(for: input, cwd: cwd, home: home)
    }

    /// Tab / → pressed before the suggestions for the current text arrived: ask now, complete the row they point at.
    private func completeTyped(_ input: String) {
        suggestTask?.cancel()
        askTicket += 1
        let mine = askTicket
        asking = input
        let (from, home) = (cwd, home)
        suggestTask = Task { [weak self] in
            let items = await Self.suggestions(input, cwd: from, home: home)
            guard let self, !Task.isCancelled else { return }
            guard Rules.takesAnswer(asked: .init(text: input, ticket: mine), now: .init(text: liveText, ticket: askTicket)) else { return }
            asking = nil
            let row = Rules.replayMoves(count: items.count, moves)
            moves = []
            if items.isEmpty {
                setList(Rules.Suggestions(text: input, items: items))
            } else {
                complete(items[row >= 0 ? row : 0])
            }
        }
    }

    /// Put the folder (and a slash) into the field and keep drilling: show its subfolders at once.
    private func complete(_ folder: URL) {
        let next = PathInput.completion(for: folder)
        field.stringValue = next
        if let editor = field.currentEditor() { editor.selectedRange = NSRange(location: (next as NSString).length, length: 0) }
        setError(nil)
        setList(nil)
        moves = []
        goTicket += 1
        suggest(next, immediate: true)
    }

    // MARK: showing state

    private func setError(_ message: String?) {
        errorLabel.stringValue = message ?? ""
        errorLabel.isHidden = message == nil
    }

    private func setList(_ new: Rules.Suggestions?, highlight row: Int = -1) {
        list = new
        highlight = row
        table.reloadData()
        let rows = min(new?.items.count ?? 0, Self.maxVisibleRows)
        scroll.isHidden = rows == 0
        listHeight.constant = rows == 0 ? 0 : CGFloat(rows) * Self.rowHeight + 4
        showHighlight()
    }

    private func showHighlight() {
        if highlight >= 0 {
            table.selectRowIndexes([highlight], byExtendingSelection: false)
            table.scrollRowToVisible(highlight)
        } else {
            table.deselectAll(nil)
        }
    }

    // MARK: table

    func numberOfRows(in tableView: NSTableView) -> Int { list?.items.count ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let items = list?.items, row < items.count else { return nil }
        let url = items[row]
        let id = NSUserInterfaceItemIdentifier("suggestion")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? SuggestionCell) ?? SuggestionCell()
        cell.identifier = id
        cell.configure(name: url.lastPathComponent, icon: context.services.icons.pathIcon(url.path, size: Metrics.rowIconSize))
        cell.setAccessibilityIdentifier("gotofolder.suggestion:\(url.path)")
        cell.toolTip = url.path
        return cell
    }
}

/// One suggested folder: its icon and name, in system colours (the table flips the text on the highlighted row).
private final class SuggestionCell: NSTableCellView {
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
