import AppKit
import SuperExplorerCore
import UniformTypeIdentifiers

/// One row of the archive's tree for the outline view (a class, as `NSOutlineView` wants identity); its children are made when the
/// row is first opened.
final class ZipOutlineItem: NSObject {
    let node: ZipNode
    private(set) lazy var children: [ZipOutlineItem] = node.children.map { ZipOutlineItem($0) }
    init(_ node: ZipNode) { self.node = node }
}

/// What the preview pane shows for a ZIP archive: the contents as a tree (name, size; the selected row's packed size and date under
/// it), read from the archive's table of contents without unpacking anything, with **Extract Here** and **Extract To…** under it.
///
/// - The table of contents is read OFF the main thread (`ZipPreviewLoader`, at most 10,000 entries — "and N more" for the rest —
///   through a gate so arrowing through a folder of archives never reads more than two at once), and the read ends the moment the
///   selection moves on (`isolated deinit` cancels it; the reader checks every 1,024 entries).
/// - A damaged archive, a file that is no archive and an archive split into parts get one plain sentence, never a blank pane.
/// - It reads well from 240 pt wide: the Size column is narrow and the names truncate in the middle; it never resizes the pane.
final class ZipPreviewViewController: NSViewController, PreviewRendering, NSOutlineViewDataSource, NSOutlineViewDelegate {
    private(set) var entry: FileEntry
    private let headerLabel = NSTextField(labelWithString: ArchiveText.listHeader)
    private let countLabel = NSTextField(labelWithString: "")
    private let card = PreviewCardView()
    private let scrollView = NSScrollView()
    private let outline = NSOutlineView()
    private let detailLabel = NSTextField(labelWithString: "")
    private let moreLabel = NSTextField(labelWithString: "")
    private let hereButton = NSButton(title: String(localized: "Extract Here"), target: nil, action: nil)
    private let toButton = NSButton(title: String(localized: "Extract To…"), target: nil, action: nil)
    private let buttons = NSStackView()
    private let message = PreviewMessage.label()
    private let spinner = NSProgressIndicator()
    private var loadTask: Task<Void, Never>?
    private var loadState = "loading"
    private var tree: ZipTree?
    private var roots: [ZipOutlineItem] = []
    private var messageText: String?

    private static let gate = LIFOGate(limit: 2)
    private static let nameColumn = NSUserInterfaceItemIdentifier("name")
    private static let sizeColumn = NSUserInterfaceItemIdentifier("size")

    init(entry: FileEntry) {
        self.entry = entry
        super.init(nibName: nil, bundle: nil)
        ArchiveStats.shared.liveRenderers += 1
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// The pane lets go of a renderer the moment the selection moves on: its read of the table of contents ends with it.
    isolated deinit {
        loadTask?.cancel()
        ArchiveStats.shared.liveRenderers -= 1
    }

    // MARK: view

    override func loadView() {
        let root = NSView()
        root.setAccessibilityIdentifier("preview.archive")
        root.setAccessibilityElement(false)
        view = root

        headerLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        headerLabel.textColor = .secondaryLabelColor
        headerLabel.lineBreakMode = .byTruncatingTail
        headerLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        headerLabel.setAccessibilityIdentifier("preview.archive.header")
        countLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        countLabel.textColor = .tertiaryLabelColor
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.setAccessibilityIdentifier("preview.archive.count")
        let headerRow = NSStackView(views: [headerLabel, countLabel])
        headerRow.orientation = .horizontal
        headerRow.spacing = 6
        headerRow.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(headerRow)

        let nameColumn = NSTableColumn(identifier: Self.nameColumn)
        nameColumn.title = String(localized: "Name")
        nameColumn.minWidth = 80
        nameColumn.resizingMask = .autoresizingMask
        let sizeColumn = NSTableColumn(identifier: Self.sizeColumn)
        sizeColumn.title = String(localized: "Size")
        sizeColumn.width = 64
        sizeColumn.minWidth = 52
        sizeColumn.maxWidth = 90
        sizeColumn.resizingMask = .userResizingMask
        sizeColumn.headerCell.alignment = .right
        outline.addTableColumn(nameColumn)
        outline.addTableColumn(sizeColumn)
        outline.outlineTableColumn = nameColumn
        outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        outline.rowSizeStyle = .small
        outline.style = .plain
        outline.indentationPerLevel = 14
        outline.autoresizesOutlineColumn = false
        outline.allowsMultipleSelection = false
        outline.allowsEmptySelection = true
        outline.usesAutomaticRowHeights = false
        outline.rowHeight = 20
        outline.floatsGroupRows = false
        outline.backgroundColor = .clear
        outline.dataSource = self
        outline.delegate = self
        outline.target = self
        outline.doubleAction = #selector(doubleClicked)
        outline.setAccessibilityIdentifier("preview.archive.outline")
        outline.setAccessibilityLabel(String(localized: "Contents of “\(entry.name)”"))

        scrollView.documentView = outline
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        card.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(scrollView)
        root.addSubview(card)

        detailLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.translatesAutoresizingMaskIntoConstraints = false
        detailLabel.setAccessibilityIdentifier("preview.archive.detail")
        root.addSubview(detailLabel)

        moreLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        moreLabel.textColor = .tertiaryLabelColor
        moreLabel.translatesAutoresizingMaskIntoConstraints = false
        moreLabel.setAccessibilityIdentifier("preview.archive.more")
        root.addSubview(moreLabel)

        for (button, action, identifier) in [
            (hereButton, #selector(extractHere), "preview.archive.extract-here"), (toButton, #selector(extractTo), "preview.archive.extract-to"),
        ] {
            button.target = self
            button.action = action
            button.bezelStyle = .rounded
            button.controlSize = .regular
            button.setAccessibilityIdentifier(identifier)
        }
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.distribution = .fillEqually
        buttons.setViews([hereButton, toButton], in: .leading)
        buttons.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(buttons)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(spinner)

        message.isHidden = true
        PreviewMessage.center(message, in: root)
        // a text field is seen through its cell by the accessibility tree: the identifier goes on both
        for label in [headerLabel, countLabel, detailLabel, moreLabel, message] { label.cell?.setAccessibilityIdentifier(label.accessibilityIdentifier()) }

        NSLayoutConstraint.activate([
            headerRow.topAnchor.constraint(equalTo: root.topAnchor),
            headerRow.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            headerRow.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            card.topAnchor.constraint(equalTo: headerRow.bottomAnchor, constant: 6),
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: card.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            detailLabel.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 6),
            detailLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            detailLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            moreLabel.topAnchor.constraint(equalTo: detailLabel.bottomAnchor, constant: 2),
            moreLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            moreLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            buttons.topAnchor.constraint(equalTo: moreLabel.bottomAnchor, constant: 8),
            buttons.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            buttons.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            spinner.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: root.centerYAnchor),
        ])
        showLoading()
        load()
    }

    // MARK: loading

    private func load() {
        loadTask?.cancel()
        loadState = "loading"
        let url = entry.url
        ArchiveStats.shared.listings += 1
        loadTask = Task { [weak self] in
            let outcome = await Self.read(url)
            guard !Task.isCancelled, let self else {
                if Task.isCancelled { ArchiveStats.shared.listingsCancelled += 1 }
                return
            }
            switch outcome {
            case .tree(let tree): show(tree)
            case .failed(let text): showFailure(text)
            case .cancelled: ArchiveStats.shared.listingsCancelled += 1
            }
        }
    }

    private enum Outcome: Sendable {
        case tree(ZipTree)
        case failed(String)
        case cancelled
    }

    /// Off the main thread, two at a time, the newest request first.
    private static func read(_ url: URL) async -> Outcome {
        do { try await gate.acquire() } catch { return .cancelled }
        let outcome = await Self.readBlocking(url)
        await gate.release()
        return outcome
    }

    @concurrent private static func readBlocking(_ url: URL) async -> Outcome {
        do {
            return .tree(try ZipPreviewLoader.load(url, isCancelled: { Task.isCancelled }))
        } catch is CancellationError {
            return .cancelled
        } catch let error as ZipError {
            return .failed(ArchiveText.previewMessage(for: error))
        } catch {
            return .failed(ArchiveText.previewMessage(for: .unreadable(error.localizedDescription)))
        }
    }

    private func showLoading() {
        card.isHidden = true
        detailLabel.isHidden = true
        moreLabel.isHidden = true
        buttons.isHidden = true
        countLabel.isHidden = true
        headerLabel.isHidden = true
        message.isHidden = true
        spinner.startAnimation(nil)
    }

    private func showFailure(_ text: String) {
        loadState = "failed"
        spinner.stopAnimation(nil)
        card.isHidden = true
        detailLabel.isHidden = true
        moreLabel.isHidden = true
        buttons.isHidden = true
        countLabel.isHidden = true
        headerLabel.isHidden = true
        messageText = text
        message.stringValue = text
        message.isHidden = false
    }

    private func show(_ tree: ZipTree) {
        self.tree = tree
        roots = tree.roots.map { ZipOutlineItem($0) }
        spinner.stopAnimation(nil)
        message.isHidden = true
        headerLabel.isHidden = false
        countLabel.isHidden = false
        card.isHidden = false
        detailLabel.isHidden = false
        buttons.isHidden = false
        countLabel.stringValue = ArchiveText.itemsLabel(tree.itemCount)
        if tree.isEmpty {
            loadState = "empty"
            card.isHidden = true
            detailLabel.stringValue = ""
            moreLabel.isHidden = true
            messageText = String(localized: "This archive is empty.")
            message.stringValue = messageText ?? ""
            message.isHidden = false
            return
        }
        loadState = "loaded"
        outline.reloadData()
        for id in tree.initiallyExpanded {
            if let item = find(id) { outline.expandItem(item) }
        }
        if let note = ArchiveText.moreNote(shown: tree.shown, total: tree.total) {
            moreLabel.stringValue = note
            moreLabel.isHidden = false
        } else {
            moreLabel.isHidden = true
        }
        updateDetail()
    }

    private func find(_ id: String) -> ZipOutlineItem? {
        var level = roots
        var found: ZipOutlineItem?
        var path = ""
        for part in id.split(separator: "/") {
            path = path.isEmpty ? String(part) : path + "/" + part
            guard let next = level.first(where: { $0.node.id == path }) else { return nil }
            found = next
            level = next.children
        }
        return found
    }

    // MARK: PreviewRendering

    func update(entry new: FileEntry) -> Bool {
        // the file changed on disk (an archive still being written): read it again, keep the pane
        guard new.url == entry.url else { return false }
        let changed = new.modified != entry.modified || new.size != entry.size
        entry = new
        if changed, isViewLoaded {
            showLoading()
            load()
        }
        return true
    }

    var testState: [String: Any] {
        var rows: [[String: Any]] = []
        for row in 0..<min(outline.numberOfRows, 300) {
            guard let item = outline.item(atRow: row) as? ZipOutlineItem else { continue }
            rows.append([
                "name": item.node.name, "id": item.node.id, "depth": outline.level(forItem: item), "folder": item.node.isFolder,
                "size": item.node.size, "expanded": outline.isItemExpanded(item),
            ])
        }
        let selected = (outline.selectedRow >= 0 ? outline.item(atRow: outline.selectedRow) as? ZipOutlineItem : nil)?.node.id
        return [
            "state": loadState, "items": tree?.itemCount ?? 0, "total": tree?.total ?? 0, "shown": tree?.shown ?? 0, "truncated": (tree.map { $0.total > $0.shown }) ?? false,
            "header": headerLabel.isHidden ? "" : headerLabel.stringValue, "count": countLabel.isHidden ? "" : countLabel.stringValue,
            "detail": detailLabel.isHidden ? "" : detailLabel.stringValue, "more": moreLabel.isHidden ? "" : moreLabel.stringValue,
            "message": messageText ?? "", "buttons": buttons.isHidden ? [] : [hereButton.title, toButton.title],
            "rowCount": outline.numberOfRows, "rows": rows, "selected": selected ?? NSNull(),
            "expanded": (tree?.initiallyExpanded ?? []).filter { id in find(id).map(outline.isItemExpanded) ?? false },
        ]
    }

    // MARK: data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        guard let item = item as? ZipOutlineItem else { return roots.count }
        return item.node.children.count
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        guard let item = item as? ZipOutlineItem else { return roots[index] }
        return item.children[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        (item as? ZipOutlineItem)?.node.isFolder == true && !(item as! ZipOutlineItem).node.children.isEmpty
    }

    // MARK: delegate

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let item = item as? ZipOutlineItem, let column = tableColumn else { return nil }
        if column.identifier == Self.sizeColumn {
            let cell = (outlineView.makeView(withIdentifier: Self.sizeColumn, owner: self) as? ZipSizeCell) ?? ZipSizeCell()
            cell.identifier = Self.sizeColumn
            cell.configure(item.node)
            return cell
        }
        let cell = (outlineView.makeView(withIdentifier: Self.nameColumn, owner: self) as? ZipNameCell) ?? ZipNameCell()
        cell.identifier = Self.nameColumn
        cell.configure(item.node)
        return cell
    }

    func outlineViewSelectionDidChange(_ notification: Notification) { updateDetail() }

    private func updateDetail() {
        guard let tree else { return }
        if outline.selectedRow >= 0, let item = outline.item(atRow: outline.selectedRow) as? ZipOutlineItem {
            let node = item.node
            detailLabel.stringValue = ArchiveText.details(
                size: node.size, packed: node.packedSize, isFolder: node.isFolder, itemCount: node.descendantCount, modified: node.modified)
        } else if tree.total > tree.shown {
            detailLabel.stringValue = ""  // the sum of a cut list would be taken for the archive's
        } else {
            let size = tree.roots.reduce(UInt64(0)) { ZipSizes.add($0, $1.size) }
            let packed = tree.roots.reduce(UInt64(0)) { ZipSizes.add($0, $1.packedSize) }
            detailLabel.stringValue = ArchiveText.totals(size: size, packed: packed)
        }
    }

    // MARK: actions

    @objc private func doubleClicked() {
        guard let item = outline.item(atRow: outline.clickedRow) as? ZipOutlineItem, item.node.isFolder else { return }
        if outline.isItemExpanded(item) { outline.collapseItem(item) } else { outline.expandItem(item) }
    }

    /// The window controller of the window this view is in (the pane belongs to it): the extraction acts for its active pane.
    private func commandContext() -> CommandContext? {
        (view.window?.windowController as? BrowserWindowController)?.context.commandContext()
    }

    @objc private func extractHere() {
        // the command (the menu's Extract Here) when the selection is this archive, as it is while the pane shows it
        guard let ctx = commandContext() else { return }
        if ctx.selection.map(\.url) == [entry.url], CommandDispatcher.shared.run(commandID: "archive.extract-here", in: ctx) { return }
        ArchiveExtractRunner.extractHere([entry.url], ctx: ctx)
    }

    @objc private func extractTo() {
        guard let ctx = commandContext() else { return }
        if ctx.selection.map(\.url) == [entry.url], CommandDispatcher.shared.run(commandID: "archive.extract-to", in: ctx) { return }
        ArchiveExtractRunner.extractTo([entry.url], ctx: ctx)
    }
}

// MARK: cells

/// "▸ [icon] name" — a folder or a file with the icon its kind has in the Finder, the name truncated in the middle.
private final class ZipNameCell: NSTableCellView {
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private nonisolated(unsafe) static var icons: [String: NSImage] = [:]

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        icon.imageScaling = .scaleProportionallyDown
        icon.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byTruncatingMiddle
        label.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(icon)
        addSubview(label)
        textField = label
        imageView = icon
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 2),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 16),
            icon.heightAnchor.constraint(equalToConstant: 16),
            label.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 5),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -2),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ node: ZipNode) {
        label.stringValue = node.name
        icon.image = Self.icon(folder: node.isFolder, ext: (node.name as NSString).pathExtension.lowercased())
        setAccessibilityIdentifier("archive.row:\(node.id)")
        setAccessibilityLabel(node.name)
    }

    @MainActor private static func icon(folder: Bool, ext: String) -> NSImage {
        let key = folder ? "/" : ext
        if let cached = MainActor.assumeIsolated({ icons[key] }) { return cached }
        let type = folder ? UTType.folder : (UTType(filenameExtension: ext) ?? .data)
        let image = NSWorkspace.shared.icon(for: type)
        image.size = NSSize(width: 16, height: 16)
        icons[key] = image
        return image
    }
}

/// The Size column: right-aligned, secondary colour, tabular digits.
private final class ZipSizeCell: NSTableCellView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.alignment = .right
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .regular)
        label.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingHead
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        textField = label
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func configure(_ node: ZipNode) {
        label.stringValue = Formatting.formatSize(Int64(clamping: node.size))
        // a text field is seen through its cell by the accessibility tree: the identifier goes on both
        label.setAccessibilityIdentifier("archive.size:\(node.id)")
        label.cell?.setAccessibilityIdentifier("archive.size:\(node.id)")
    }
}
