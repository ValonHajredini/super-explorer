import AppKit
import SuperExplorerCore

/// The "Open here" bar above a pane's file list: one stock accessory-bar button per app — its real icon alone (X26); the app's name
/// and the key that does the same (⌥1…⌥9) are its tooltip and its VoiceOver label —, a custom command's button with its name, an
/// "Add app" button, and — at the trailing edge — where the set that applies comes from ("Set on Projects · used by all
/// subfolders"). A click opens the pane's folder, or the one selected subfolder, in that app.
///
/// It is a `paneTops` contribution, so every pane carries its own. It hides itself while the pane searches (the search's scope bar
/// takes its place) and `NSStackView` then gives the room back to the list. The pane's top lies under the toolbar, so the bar adds
/// the toolbar's height itself (its safe area) and keeps its content beside the floating sidebar.
///
/// **A narrow pane** (a split tab's panes go down to 240 pt): the bar gives way like a toolbar and never clips — the origin text is
/// cut, then leaves; the buttons that still carry a name lose it (icons only); the ones that still do not fit move into a » menu. The order is
/// `LauncherBarFit` (Core, unit-tested); `layoutRow` measures the pieces and places what it says.
final class LauncherBarView: NSView {
    private let context: PaneContext
    private let titleLabel = NSTextField(labelWithString: String(localized: "Open here"))
    private let originLabel = NSTextField(labelWithString: "")
    private let row = LauncherRowView()
    private let overflowButton = OverflowButton()
    private var chipButtons: [ChipButton] = []
    private var addButton: NSButton?
    /// What the buttons measure with their names and as icons alone (taken when they are built).
    private var chipWidths: [(full: CGFloat, icon: CGFloat)] = []
    private var addWidths: (full: CGFloat, icon: CGFloat) = (0, 0)
    private var originText = ""
    /// How the bar is laid out now (the test driver reads it).
    private(set) var plan = LauncherBarFit.Plan(style: .full, showsTitle: true, visibleChips: 0, showsAdd: true, showsOverflow: false, originWidth: 0)
    private var loop: ObservationLoop?
    private var entriesLoop: ObservationLoop?
    /// What the buttons were built for: the bar is rebuilt only when this changes (a selection that stays on the same folder is not a change).
    private var builtSignature = ""
    private var lastTarget: URL?
    /// The patterns the shown set's conditions ask about (none = nothing conditional, the folder is never read).
    private var patterns: Set<String> = []

    private static let chipHeight: CGFloat = 24
    /// As high as the bar has always been: a button and 2 pt above and below it.
    private static let rowHeight: CGFloat = chipHeight + 4
    private static let rowInset: CGFloat = 16

    init(context: PaneContext) {
        self.context = context
        super.init(frame: .zero)

        titleLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        originLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        originLabel.textColor = .secondaryLabelColor
        originLabel.lineBreakMode = .byTruncatingMiddle
        originLabel.alignment = .right
        originLabel.launcherIdentifier("launcher.origin")

        overflowButton.bezelStyle = .accessoryBarAction
        overflowButton.controlSize = .small
        overflowButton.imagePosition = .imageOnly
        overflowButton.image = NSImage(systemSymbolName: "chevron.right.2", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        overflowButton.title = ""
        overflowButton.target = self
        overflowButton.action = #selector(showOverflow(_:))
        overflowButton.toolTip = String(localized: "More apps")
        overflowButton.launcherLabel(String(localized: "More apps"))
        overflowButton.launcherIdentifier("launcher.overflow")
        overflowButton.menuProvider = { [weak self] in self?.overflowMenu() }
        overflowButton.isHidden = true

        // the row's pieces are placed by hand (`layoutRow`): which of them show depends on the width
        row.onLayout = { [weak self] in self?.layoutRow() }
        for view in [titleLabel, originLabel, overflowButton] as [NSView] { row.addSubview(view) }
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        // the content starts under the toolbar and beside the sidebar (the pane runs under both)
        let guide = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: guide.topAnchor),
            row.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            row.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            row.bottomAnchor.constraint(equalTo: separator.topAnchor),
            row.heightAnchor.constraint(equalToConstant: Self.rowHeight),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        let menu = NSMenu()
        let setup = NSMenuItem(title: String(localized: "Set Apps…"), action: #selector(openSetup), keyEquivalent: "")
        let add = NSMenuItem(title: String(localized: "Add App…"), action: #selector(addApp), keyEquivalent: "")
        for item in [setup, add] {
            item.target = self
            menu.addItem(item)
        }
        self.menu = menu

        setAccessibilityElement(false)
        setAccessibilityIdentifier("launcher.bar")
        loop = ObservationLoop { [weak self] in self?.update() }
        entriesLoop = ObservationLoop { [weak self] in
            guard let self else { return }
            _ = self.context.model.paneEntries(self.context.paneID).entries
            self.entriesChanged()
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    deinit {
        MainActor.assumeIsolated {
            loop?.cancel()
            entriesLoop?.cancel()
        }
    }

    // MARK: model → bar

    private func update() {
        guard let pane = context.model.pane(context.paneID) else { return }
        let hidden = pane.isSearching || !pane.listsFolder
        if isHidden != hidden { isHidden = hidden }
        guard !hidden else { return }

        let store = LauncherStore.shared
        let shown = LauncherShown.current(pane: pane, model: context.model)
        patterns = LauncherRules.patterns(of: shown.resolved.items)
        // the folder is read (off the main thread) when the target changes and when a condition appears that was never checked there
        if lastTarget != shown.target || !store.covers(patterns, in: shown.target) {
            lastTarget = shown.target
            if !patterns.isEmpty { store.refreshFit(in: shown.target, patterns: patterns) }
        }

        let origin = LauncherOrigin.label(for: pane.path.path, resolved: shown.resolved, rootName: String(localized: "Macintosh HD"))
        let signature = shown.entries.map { "\($0.item.id)|\($0.app?.url.path ?? "")|\($0.title)" }.joined(separator: "\n")
            + "\n#\(pane.path.path)\n#\(origin.text)"
        guard signature != builtSignature else { return }
        builtSignature = signature
        rebuild(shown: shown, origin: origin, folder: pane.path)
    }

    /// The pane's listing changed: a project file may have appeared or gone, so the conditions are checked again.
    private func entriesChanged() {
        guard !patterns.isEmpty, let target = lastTarget else { return }
        LauncherStore.shared.refreshFit(in: target, patterns: patterns)
    }

    private func rebuild(shown: LauncherShown, origin: LauncherOrigin, folder: URL) {
        for view in chipButtons as [NSView] + [addButton].compactMap({ $0 }) { view.removeFromSuperview() }
        chipButtons = []
        chipWidths = []
        let folderName = PathUtil.folderTitle(folder, rootName: String(localized: "Macintosh HD"))
        for (index, entry) in shown.entries.enumerated() {
            let chip = ChipButton(item: entry.item)
            chip.bezelStyle = .accessoryBarAction
            chip.controlSize = .small
            chip.image = Self.icon(for: entry)
            chip.imageScaling = .scaleProportionallyDown
            let hint = index < LauncherRules.shortcutCount ? "⌥\(index + 1)" : nil
            // an app is its icon (X26); its name and ⌥N are the tooltip and the VoiceOver label below
            if chip.showsName { chip.attributedTitle = Self.title(entry.title, hint: hint) } else { chip.title = "" }
            chip.target = self
            chip.action = #selector(openWithChip(_:))
            chip.toolTip = hint.map { String(localized: "Open “\(folderName)” in \(entry.title) (\($0))") }
                ?? String(localized: "Open “\(folderName)” in \(entry.title)")
            chip.launcherLabel(String(localized: "Open here in \(entry.title)"))
            if hint != nil {
                chip.setAccessibilityHelp(String(localized: "Shortcut: Option \(index + 1)"))
                chip.cell?.setAccessibilityHelp(String(localized: "Shortcut: Option \(index + 1)"))
            }
            chip.launcherIdentifier("launcher.chip:\(entry.item.id)")
            chip.menu = menu
            chipWidths.append(Self.measure(chip, showsName: chip.showsName))
            chipButtons.append(chip)
            row.addSubview(chip)
        }
        let add = NSButton(title: "", target: self, action: #selector(addApp))
        add.bezelStyle = .accessoryBarAction
        add.controlSize = .small
        add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        add.attributedTitle = Self.title(String(localized: "Add app"), hint: nil)
        add.toolTip = String(localized: "Choose the apps for “\(folderName)”")
        add.launcherLabel(String(localized: "Add app"))
        add.launcherIdentifier("launcher.add")
        addWidths = Self.measure(add, showsName: true)
        addButton = add
        row.addSubview(add)

        originText = origin.text
        originLabel.attributedStringValue = Self.originString(origin)
        originLabel.toolTip = origin.text
        originLabel.setAccessibilityLabel(origin.text)
        row.needsLayout = true
    }

    /// A button's width as `.full` shows it and as an icon alone. A button that shows its name is left showing it; one that never
    /// does (an app, X26) is its icon in both.
    private static func measure(_ button: NSButton, showsName: Bool) -> (full: CGFloat, icon: CGFloat) {
        button.imagePosition = .imageOnly
        let icon = ceil(button.intrinsicContentSize.width)
        guard showsName else { return (icon, icon) }
        button.imagePosition = .imageLeading
        return (ceil(button.intrinsicContentSize.width), icon)
    }

    // MARK: fitting the width (see `LauncherBarFit`)

    private func layoutRow() {
        let bounds = row.bounds
        let available = bounds.width - 2 * Self.rowInset
        let titleWidth = ceil(titleLabel.intrinsicContentSize.width)
        let overflowWidth = ceil(overflowButton.intrinsicContentSize.width)
        let originWidth = originText.isEmpty ? 0 : ceil(originLabel.attributedStringValue.size().width) + 6
        let pieces = LauncherBarFit.Pieces(
            title: titleWidth, chipsFull: chipWidths.map { Double($0.full) }, chipsIcon: chipWidths.map { Double($0.icon) },
            addFull: Double(addWidths.full), addIcon: Double(addWidths.icon), overflow: Double(overflowWidth), origin: Double(originWidth))
        let plan = LauncherBarFit.plan(available: Double(max(0, available)), pieces: pieces)
        self.plan = plan
        let icons = plan.style == .icons
        var x = Self.rowInset

        func place(_ view: NSView, width: CGFloat, height: CGFloat) {
            let frame = NSRect(x: x, y: ((bounds.height - height) / 2).rounded(), width: width, height: height)
            if view.frame != frame { view.frame = frame }
        }
        func show(_ view: NSView, _ shown: Bool) { if view.isHidden == shown { view.isHidden = !shown } }
        func style(_ button: NSButton, showsName: Bool = true) {
            let position: NSControl.ImagePosition = icons || !showsName ? .imageOnly : .imageLeading
            if button.imagePosition != position { button.imagePosition = position }
        }

        show(titleLabel, plan.showsTitle)
        if plan.showsTitle {
            place(titleLabel, width: titleWidth, height: ceil(titleLabel.intrinsicContentSize.height))
            x += titleWidth + CGFloat(pieces.gap)
        }
        for (index, chip) in chipButtons.enumerated() {
            let shown = index < plan.visibleChips
            show(chip, shown)
            guard shown else { continue }
            style(chip, showsName: chip.showsName)
            let width = icons ? chipWidths[index].icon : chipWidths[index].full
            place(chip, width: width, height: Self.chipHeight)
            x += width + CGFloat(pieces.spacing)
        }
        if let addButton {
            show(addButton, plan.showsAdd)
            if plan.showsAdd {
                style(addButton)
                let width = icons ? addWidths.icon : addWidths.full
                place(addButton, width: width, height: Self.chipHeight)
                x += width + CGFloat(pieces.spacing)
            }
        }
        show(overflowButton, plan.showsOverflow)
        if plan.showsOverflow { place(overflowButton, width: overflowWidth, height: Self.chipHeight) }

        show(originLabel, plan.originWidth > 0)
        if plan.originWidth > 0 {
            x = bounds.width - Self.rowInset - CGFloat(plan.originWidth)
            place(originLabel, width: CGFloat(plan.originWidth), height: ceil(originLabel.intrinsicContentSize.height))
        }
        // where the set comes from stays one hover away when its text has no room
        let titleTip = plan.originWidth > 0 || originText.isEmpty ? nil : originText
        if titleLabel.toolTip != titleTip { titleLabel.toolTip = titleTip }
    }

    /// The » menu: the apps that have no room in the bar (with the keys that open them) and, when it has none either, "Add App…".
    private func overflowMenu() -> NSMenu? {
        guard plan.showsOverflow else { return nil }
        let shown = LauncherShown.current(pane: context.pane, model: context.model)
        let menu = NSMenu()
        for (index, entry) in shown.entries.enumerated() where index >= plan.visibleChips {
            let item = NSMenuItem(title: entry.title, action: #selector(openFromMenu(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.item.id
            item.image = Self.icon(for: entry)
            if index < LauncherRules.shortcutCount {
                // shown beside the name, as on the button; the key itself is the File menu's (`launcher.openN`)
                item.keyEquivalent = "\(index + 1)"
                item.keyEquivalentModifierMask = [.option]
            }
            menu.addItem(item)
        }
        if !plan.showsAdd {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            let add = NSMenuItem(title: String(localized: "Add App…"), action: #selector(addApp), keyEquivalent: "")
            add.target = self
            menu.addItem(add)
        }
        return menu
    }

    @objc private func showOverflow(_ sender: NSButton) {
        // a menu is modal while it is open: an e2e app never pops one up (the driver reads and picks it through `menu(for:)`)
        guard !AppServices.shared.environment.isE2E, let menu = overflowMenu() else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.maxY + 4), in: sender)
    }

    @objc private func openFromMenu(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        open(itemID: id)
    }

    /// What the test driver reports about the active pane's bar.
    var fitState: [String: Any] {
        [
            "style": plan.style.rawValue, "width": Double(row.bounds.width),
            "visible": chipButtons.prefix(plan.visibleChips).map(\.item.id),
            "overflow": chipButtons.dropFirst(plan.visibleChips).map(\.item.id),
            "addInBar": plan.showsAdd, "overflowShown": plan.showsOverflow, "originShown": plan.originWidth > 0, "titleShown": plan.showsTitle,
            // what each button shows and what a pointer resting on it says (X26: an app shows its icon alone)
            "buttons": chipButtons.prefix(plan.visibleChips).map { chip -> [String: Any] in
                ["id": chip.item.id, "showsName": chip.imagePosition != .imageOnly, "width": Double(chip.frame.width), "toolTip": chip.toolTip ?? ""]
            },
            "addShowsName": addButton.map { $0.imagePosition != .imageOnly } ?? false,
        ]
    }

    private static func icon(for entry: LauncherShown.Entry) -> NSImage {
        if let app = entry.app { return LauncherApps.shared.icon(for: app, size: 16) }
        let image = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
        return image ?? NSImage()
    }

    private static func title(_ name: String, hint: String?) -> NSAttributedString {
        let small = NSFont.smallSystemFontSize
        let text = NSMutableAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: small), .foregroundColor: NSColor.labelColor])
        if let hint {
            text.append(
                NSAttributedString(string: "  " + hint, attributes: [.font: NSFont.systemFont(ofSize: small - 1), .foregroundColor: NSColor.secondaryLabelColor]))
        }
        return text
    }

    private static func originString(_ origin: LauncherOrigin) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        // an attributed label takes its line breaking from the string: without this a text that has no room is cut at a word, with no "…"
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        paragraph.alignment = .right
        let text = NSMutableAttributedString(
            string: origin.text, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph])
        let range = (origin.text as NSString).range(of: origin.name)
        if range.location != NSNotFound, !origin.name.isEmpty {
            text.addAttributes(
                [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold), .foregroundColor: NSColor.labelColor], range: range)
        }
        return text
    }

    // MARK: actions

    @objc private func openWithChip(_ sender: ChipButton) {
        // the target is read now, not when the button was built: the selection may have changed since
        open(itemID: sender.item.id)
    }

    private func open(itemID: String) {
        let shown = LauncherShown.current(pane: context.pane, model: context.model)
        guard let entry = shown.entries.first(where: { $0.item.id == itemID }) else { return }
        LauncherLaunch.run(entry.item, folder: shown.target, in: window)
    }

    @objc private func openSetup() { runCommand("launcher.setup") }
    @objc private func addApp() { runCommand("launcher.add-app") }

    private func runCommand(_ id: String) {
        CommandDispatcher.shared.run(commandID: id, in: context.window.commandContext(paneID: context.paneID))
    }

    private final class ChipButton: NSButton {
        let item: LauncherItem
        /// A command carries its name while there is room; an app never does (`LauncherBarFit.showsName`, X26).
        let showsName: Bool
        init(item: LauncherItem) {
            self.item = item
            self.showsName = LauncherBarFit.showsName(item)
            super.init(frame: .zero)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
    }
}

/// The bar's row: its pieces are placed by hand whenever its width changes.
private final class LauncherRowView: NSView {
    var onLayout: (() -> Void)?
    override var isFlipped: Bool { true }
    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// The » button: a click pops its menu up, and so does a right-click (the same menu, built when asked).
private final class OverflowButton: NSButton {
    var menuProvider: (() -> NSMenu?)?
    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}

extension NSControl {
    /// An accessibility identifier the test driver can read: AppKit controls answer through their cell, so it gets it too.
    func launcherIdentifier(_ id: String) {
        setAccessibilityIdentifier(id)
        cell?.setAccessibilityIdentifier(id)
    }

    /// The same for the VoiceOver label (a button's cell answers for it, so a label set on the control alone is not read).
    func launcherLabel(_ label: String) {
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
    }
}
