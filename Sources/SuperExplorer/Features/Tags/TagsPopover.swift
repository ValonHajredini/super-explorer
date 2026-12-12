import AppKit
import SuperExplorerCore

/// A tag as the token field holds it (`NSTokenField` wants an object; `FinderTag` is a struct).
final class TagToken: NSObject {
    let tag: FinderTag
    init(_ tag: FinderTag) { self.tag = tag }
}

/// File ▸ Tags… / right-click ▸ Tags ▸ Tags…: a small popover on the selected item (Finder's): a **token field** where the tags of
/// the item are tokens — type a name, the field completes from the tags it knows, Return (or a comma) makes a token, Delete removes
/// one — and under it the list of tags to pick from (a click adds or removes one). Changes are applied as they are made and when the
/// popover closes. With several items selected the tokens are the tags EVERY item has; a tag only some have shows a dash in the list.
@MainActor
final class TagsPopover: NSObject, NSPopoverDelegate, NSTokenFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    /// The popover that is up (one at a time).
    private(set) static var current: TagsPopover?

    private let urls: [URL]
    private let popover = NSPopover()
    private let field = NSTokenField()
    private let table = NSTableView()
    private let title = NSTextField(labelWithString: "")
    private weak var window: NSWindow?
    /// The names every item has right now (what the field shows is compared with it).
    private var applied: [String] = []
    private var typed = ""
    private var shown: [FinderTag] = []
    /// The tags of each item (`nil` = not read: a huge selection, `TagStore.readNowBudget`), read when the popover opens and again
    /// after each change it writes — never once per row it draws.
    private var perItem: [[FinderTag]?] = []
    private var pendingApply = false
    /// How many times the field's changes were written (the test driver reports it).
    private(set) var applies = 0

    static func show(for urls: [URL], in context: WindowContext) {
        guard !urls.isEmpty else { return }
        current?.close()
        let controller = TagsPopover(urls: urls, window: context.window)
        current = controller
        controller.present(in: context)
    }

    private init(urls: [URL], window: NSWindow?) {
        self.urls = urls
        self.window = window
        super.init()
    }

    // MARK: building

    private func present(in context: WindowContext) {
        let content = buildContent()
        let controller = NSViewController()
        controller.view = content
        controller.preferredContentSize = content.frame.size
        popover.contentViewController = controller
        popover.behavior = AppServices.shared.environment.isE2E ? .applicationDefined : .transient
        popover.delegate = self
        let (anchor, rect) = anchorView(in: context)
        guard let anchor else { Self.current = nil; return }
        popover.show(relativeTo: rect, of: anchor, preferredEdge: .maxY)
        popover.contentViewController?.view.window?.makeFirstResponder(field)
    }

    private func buildContent() -> NSView {
        perItem = TagStore.shared.tagsNow(for: urls)
        applied = commonNames(perItem)

        title.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        title.textColor = .secondaryLabelColor
        title.stringValue =
            urls.count == 1
            ? String(localized: "Tags for “\(urls[0].lastPathComponent)”") : String(localized: "Tags for \(urls.count) items")
        title.lineBreakMode = .byTruncatingMiddle
        title.setAccessibilityIdentifier("tags.popover.title")

        field.delegate = self
        field.placeholderString = String(localized: "Add a tag…")
        field.tokenizingCharacterSet = CharacterSet(charactersIn: ",")
        field.completionDelay = 0.05
        field.cell?.wraps = true
        field.cell?.isScrollable = false
        field.lineBreakMode = .byWordWrapping
        field.objectValue = applied.map { name in TagToken(tagNamed(name, in: perItem)) }
        field.setAccessibilityIdentifier("tags.popover.field")
        field.cell?.setAccessibilityIdentifier("tags.popover.field")
        field.setAccessibilityLabel(String(localized: "Tags"))

        table.headerView = nil
        table.style = .plain
        table.selectionHighlightStyle = .none
        table.refusesFirstResponder = true  // a click picks a tag; the keyboard stays in the field
        table.rowHeight = 22
        table.intercellSpacing = NSSize(width: 0, height: 0)
        table.backgroundColor = .clear
        table.addTableColumn(NSTableColumn(identifier: NSUserInterfaceItemIdentifier("tag")))
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.action = #selector(rowClicked(_:))
        table.setAccessibilityIdentifier("tags.popover.list")
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        // laid out by hand: a token field's height depends on its width and on its tokens, and Auto Layout inside a popover (which
        // sizes itself from its content) then asks for another pass for ever
        let width: CGFloat = 280, inset: CGFloat = 12, listHeight: CGFloat = 22 * 10, fieldHeight: CGFloat = 48
        let inner = width - 2 * inset
        var y = inset
        let container = FlippedView(frame: NSRect(x: 0, y: 0, width: width, height: 0))
        container.setAccessibilityIdentifier("tags.popover")
        title.frame = NSRect(x: inset, y: y, width: inner, height: 16)
        y += 16 + 8
        field.frame = NSRect(x: inset, y: y, width: inner, height: fieldHeight)
        y += fieldHeight + 8
        scroll.frame = NSRect(x: inset, y: y, width: inner, height: listHeight)
        y += listHeight + inset
        container.frame.size.height = y
        for v in [title, field, scroll] as [NSView] { container.addSubview(v) }
        table.frame = NSRect(x: 0, y: 0, width: inner, height: listHeight)
        reloadList()
        return container
    }

    /// What the item (or the selected items) shows the popover under: the first selected row / tile, else the window's content.
    private func anchorView(in context: WindowContext) -> (NSView?, NSRect) {
        guard let content = context.window?.contentView else { return (nil, .zero) }
        let id = "entry:\(urls[0].fileNormalized.path)"
        func find(_ view: NSView) -> NSView? {
            if view.accessibilityIdentifier() == id { return view }
            for sub in view.subviews { if let hit = find(sub) { return hit } }
            return nil
        }
        if let item = find(content), item.window != nil, item.bounds.height > 0 { return (item, item.bounds) }
        return (content, NSRect(x: content.bounds.midX - 1, y: content.bounds.maxY - 60, width: 2, height: 2))
    }

    // MARK: the tags

    private func allTags() -> [FinderTag] {
        var list = TagSidebarModel.shared.rows
        for case let tags? in perItem {
            for tag in tags where !list.contains(where: { TagNames.same($0.name, tag.name) }) { list.append(tag) }
        }
        return list
    }

    /// The names every item wears — none while some items' tags are not known (a token is a promise that EVERY item has the tag).
    private func commonNames(_ perItem: [[FinderTag]?]) -> [String] {
        let known = perItem.compactMap { $0 }
        guard known.count == perItem.count, let first = known.first else { return [] }
        return first.filter { tag in known.allSatisfy { $0.contains { TagNames.same($0.name, tag.name) } } }.map(\.name)
    }

    private func tagNamed(_ name: String, in perItem: [[FinderTag]?]) -> FinderTag {
        for case let tags? in perItem { if let tag = tags.first(where: { TagNames.same($0.name, name) }) { return tag } }
        return FinderTag(name: name, color: TagStore.shared.color(named: name))
    }

    /// The names the field holds as tokens right now (what is still being typed is no tag yet).
    private func fieldNames() -> [String] {
        var names: [String] = []
        for case let token as TagToken in (field.objectValue as? [Any]) ?? [] {
            if !names.contains(where: { TagNames.same($0, token.tag.name) }) { names.append(token.tag.name) }
        }
        return names
    }

    private func reloadList() {
        shown = TagSuggestions.matching(typed, in: allTags())
        table.reloadData()
    }

    // MARK: applying

    /// Write the difference between the field and what the items have.
    func apply() {
        pendingApply = false
        let wanted = fieldNames()
        let add = wanted.filter { name in !applied.contains { TagNames.same($0, name) } }
        let remove = applied.filter { name in !wanted.contains { TagNames.same($0, name) } }
        guard !add.isEmpty || !remove.isEmpty else { return }
        applied = wanted
        applies += 1
        let urls = urls
        let known = allTags()
        let window = window
        Task {
            for name in remove { await TagStore.shared.apply(.remove(name), to: urls, alertOn: window) }
            for name in add {
                let tag = known.first { TagNames.same($0.name, name) } ?? FinderTag(name: name)
                await TagStore.shared.apply(.add(tag), to: urls, alertOn: window)
            }
            perItem = TagStore.shared.tagsNow(for: urls)
            reloadList()
        }
    }

    private func applySoon() {
        guard !pendingApply else { return }
        pendingApply = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            MainActor.assumeIsolated { self?.apply() }
        }
    }

    func close() {
        popover.close()
    }

    func popoverWillClose(_ notification: Notification) {
        // what is still being typed becomes a token (a token field tokenises when editing ends), then it is applied
        popover.contentViewController?.view.window?.makeFirstResponder(nil)
        apply()
    }

    func popoverDidClose(_ notification: Notification) {
        apply()
        if Self.current === self { Self.current = nil }
    }

    // MARK: NSTokenFieldDelegate

    func tokenField(
        _ tokenField: NSTokenField, completionsForSubstring substring: String, indexOfToken tokenIndex: Int,
        indexOfSelectedItem selectedIndex: UnsafeMutablePointer<Int>?
    ) -> [Any]? {
        typed = substring
        let matches = TagSuggestions.matching(substring, in: allTags())
        selectedIndex?.pointee = -1
        return matches.map(\.name)
    }

    // What is being typed stays a plain `String` in the field (no `representedObjectForEditing`); `shouldAdd` turns it into a `TagToken`
    // when Return, a comma or leaving the field makes it a token — so "the tokens" are exactly the committed tags.

    func tokenField(_ tokenField: NSTokenField, displayStringForRepresentedObject representedObject: Any) -> String? {
        (representedObject as? TagToken)?.tag.name
    }

    func tokenField(_ tokenField: NSTokenField, editingStringForRepresentedObject representedObject: Any) -> String? {
        (representedObject as? TagToken)?.tag.name
    }

    func tokenField(_ tokenField: NSTokenField, shouldAdd tokens: [Any], at index: Int) -> [Any] {
        var seen = fieldNames()
        var accepted: [Any] = []
        for token in tokens {
            guard let name = (token as? TagToken)?.tag.name ?? (token as? String).flatMap(TagNames.clean) else { continue }
            if seen.contains(where: { TagNames.same($0, name) }) { continue }
            seen.append(name)
            accepted.append(token is TagToken ? token : TagToken(TagSuggestions.tagToAdd(name, in: allTags()) ?? FinderTag(name: name)))
        }
        applySoon()
        return accepted
    }

    func controlTextDidChange(_ obj: Notification) {
        let text = (field.currentEditor()?.string ?? "").replacingOccurrences(of: "\u{FFFC}", with: "")
        typed = text
        reloadList()
        applySoon()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        typed = ""
        reloadList()
        applySoon()
    }

    // MARK: the list

    func numberOfRows(in tableView: NSTableView) -> Int { shown.count }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard row < shown.count else { return nil }
        let tag = shown[row]
        let id = NSUserInterfaceItemIdentifier("tag-row")
        let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? TagListCell) ?? TagListCell()
        cell.identifier = id
        let names = Set(fieldNames().map(TagNames.fold))
        let held = names.contains(TagNames.fold(tag.name))
        let partly = !held && TagCoverage.of(tag.name, inPartlyKnown: perItem) == .some
        cell.configure(tag: tag, state: held ? .on : (partly ? .mixed : .off))
        return cell
    }

    @objc private func rowClicked(_ sender: Any?) {
        let row = table.clickedRow
        guard row >= 0, row < shown.count else { return }
        let tag = shown[row]
        var tokens = ((field.objectValue as? [Any]) ?? []).compactMap { $0 as? TagToken }
        if let at = tokens.firstIndex(where: { TagNames.same($0.tag.name, tag.name) }) {
            tokens.remove(at: at)
        } else {
            tokens.append(TagToken(tag))
        }
        field.objectValue = tokens
        typed = ""
        apply()
        reloadList()
        // the keyboard goes back to the field, so typing and Delete keep working after a click in the list
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.field.window, window.firstResponder !== self.field.currentEditor() else { return }
            window.makeFirstResponder(self.field)
            // the caret after the last token (not every token selected, as a fresh focus would have it)
            if let editor = self.field.currentEditor() { editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0) }
        }
    }

    // MARK: test state

    var snapshot: [String: Any] {
        [
            "open": popover.isShown, "title": title.stringValue, "tokens": fieldNames(), "applied": applied,
            "suggestions": shown.map { $0.name }, "typed": typed, "applies": applies, "items": urls.map(\.path),
            "keyboard": popoverWindow?.firstResponder.map { NSStringFromClass(type(of: $0)) } ?? "none",
            // the driver reaches the popover's own window by this number (`app.overlay(_:)`, G1's seam)
            "windowNumber": popoverWindow?.windowNumber ?? 0,
        ]
    }

    /// The popover's own window (a test types into it: `app.overlay(windowNumber)`).
    var popoverWindow: NSWindow? { popover.contentViewController?.view.window }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

/// A row of the popover's list: the tag's colour chip, its name, a check (every item has it) or a dash (some do). Laid out by hand.
private final class TagListCell: NSTableCellView {
    private let chip = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let mark = NSImageView()

    override init(frame: NSRect) {
        super.init(frame: frame)
        for v in [chip, name, mark] as [NSView] { addSubview(v) }
        name.font = .systemFont(ofSize: NSFont.systemFontSize)
        name.lineBreakMode = .byTruncatingTail
        mark.contentTintColor = .controlAccentColor
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        let h = bounds.height
        chip.frame = NSRect(x: 4, y: ((h - 12) / 2).rounded(), width: 12, height: 12)
        mark.frame = NSRect(x: bounds.width - 20, y: ((h - 14) / 2).rounded(), width: 14, height: 14)
        let nameHeight = ceil(name.intrinsicContentSize.height)
        name.frame = NSRect(x: 24, y: ((h - nameHeight) / 2).rounded(), width: max(0, mark.frame.minX - 30), height: nameHeight)
    }

    func configure(tag: FinderTag, state: NSControl.StateValue) {
        chip.image = TagImages.chip(for: tag)
        name.stringValue = tag.name
        switch state {
        case .on: mark.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: String(localized: "Has this tag"))
        case .mixed: mark.image = NSImage(systemSymbolName: "minus", accessibilityDescription: String(localized: "Some have this tag"))
        default: mark.image = nil
        }
        setAccessibilityLabel(tag.name)
        setAccessibilityValue(state == .on ? "on" : (state == .mixed ? "mixed" : "off"))
        setAccessibilityIdentifier("tags.popover.row:\(tag.name)")
        needsLayout = true
    }
}
