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
///
/// **The buttons are kept** (X28): a folder with other apps changes what they show, and the ones it has no use for are hidden. Never make
/// them anew: AppKit keeps some 2.5 KB for every control that was in a window and is dropped, until that window goes (macOS 27).
final class LauncherBarView: NSView {
    private let context: PaneContext
    private let titleLabel = NSTextField(labelWithString: String(localized: "Open here"))
    private let originLabel = NSTextField(labelWithString: "")
    private let row = LauncherRowView()
    private let overflowButton = OverflowButton()
    /// Every app button this bar has made, in the order they stand; the first `chipButtons.count` of them show an app, the rest wait hidden.
    private var madeButtons: [ChipButton] = []
    private var chipButtons: [ChipButton] = []
    private let addButton = NSButton(title: "", target: nil, action: nil)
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
    /// What the folder the bar opens holds, when the shown set asks about it (nil = nothing conditional, the folder is never read).
    /// The bar follows only this one folder's answers, and holding them keeps them from being forgotten (X28).
    private var fit: LauncherFolderFit?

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

        addButton.target = self
        addButton.action = #selector(addApp)
        addButton.bezelStyle = .accessoryBarAction
        addButton.controlSize = .small
        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        addButton.attributedTitle = Self.title(String(localized: "Add app"), hint: nil)
        addButton.launcherLabel(String(localized: "Add app"))
        addButton.launcherIdentifier("launcher.add")
        addWidths = Self.measure(addButton, showsName: true)

        // the row's pieces are placed by hand (`layoutRow`): which of them show depends on the width
        row.onLayout = { [weak self] in self?.layoutRow() }
        for view in [titleLabel, addButton, originLabel, overflowButton] as [NSView] { row.addSubview(view) }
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

        let shown = LauncherShown.current(pane: pane, model: context.model)
        follow(shown.fit, patterns: LauncherRules.patterns(of: shown.resolved.items))

        let origin = LauncherOrigin.label(for: pane.path.path, resolved: shown.resolved, rootName: String(localized: "Macintosh HD"))
        let signature = shown.entries.map { "\($0.item.id)|\($0.app?.url.path ?? "")|\($0.title)" }.joined(separator: "\n")
            + "\n#\(pane.path.path)\n#\(origin.text)"
        guard signature != builtSignature else { return }
        builtSignature = signature
        rebuild(shown.entries, origin: origin, folder: pane.path)
    }

    /// The folder is read (off the main thread) when the bar comes to it — again when it was read before, it may have changed since —
    /// and when a condition appears that was never checked there. Nothing else asks for a read here, so a bar at rest asks for none.
    private func follow(_ next: LauncherFolderFit?, patterns: Set<String>) {
        let arrived = fit !== next
        fit = next
        guard let next else { return }
        let fits = LauncherStore.shared.fits
        if arrived, next.covers(patterns) { fits.readAgain(next) } else { fits.want(patterns, in: next) }
    }

    /// The pane's listing changed: a project file may have appeared or gone, so the conditions are checked again.
    private func entriesChanged() {
        if let fit { LauncherStore.shared.fits.readAgain(fit) }
    }

    /// How often a bar changed what its buttons show, all bars together (the test driver: a bar at rest never does).
    private(set) static var rebuilds = 0

    /// Fill the buttons anew `count` times, each on a turn of its own so that it is laid out and drawn like a real change (the test
    /// driver: a change leaves no memory behind). Every other time without the last app, as in a folder where its condition is not met.
    func e2eRebuild(_ count: Int) {
        guard let pane = context.model.pane(context.paneID) else { return }
        let shown = LauncherShown.current(pane: pane, model: context.model)
        let entries = count % 2 == 1 ? Array(shown.entries.dropLast()) : shown.entries
        rebuild(entries, origin: LauncherOrigin.label(for: pane.path.path, resolved: shown.resolved, rootName: String(localized: "Macintosh HD")), folder: pane.path)
        guard count > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.002) { [weak self] in self?.e2eRebuild(count - 1) }
    }

    /// The button at a place of the bar: the one that is there already, else a new one.
    private func button(at index: Int) -> ChipButton {
        if madeButtons.indices.contains(index) { return madeButtons[index] }
        let chip = ChipButton(frame: .zero)
        chip.bezelStyle = .accessoryBarAction
        chip.controlSize = .small
        chip.imageScaling = .scaleProportionallyDown
        chip.target = self
        chip.action = #selector(openWithChip(_:))
        chip.menu = menu
        madeButtons.append(chip)
        // VoiceOver walks the row in the order of its views: the apps, then "Add app"
        row.addSubview(chip, positioned: .below, relativeTo: addButton)
        return chip
    }

    private func rebuild(_ entries: [LauncherShown.Entry], origin: LauncherOrigin, folder: URL) {
        Self.rebuilds += 1
        chipButtons = entries.indices.map(button(at:))
        for spare in madeButtons.dropFirst(entries.count) where !spare.isHidden { spare.isHidden = true }
        let folderName = PathUtil.folderTitle(folder, rootName: String(localized: "Macintosh HD"))
        chipWidths = zip(chipButtons, entries).enumerated().map { index, pair in
            let (chip, entry) = pair
            chip.item = entry.item
            chip.image = Self.icon(for: entry)
            let hint = index < LauncherRules.shortcutCount ? "⌥\(index + 1)" : nil
            // an app is its icon (X26); its name and ⌥N are the tooltip and the VoiceOver label below
            if chip.showsName { chip.attributedTitle = Self.title(entry.title, hint: hint) } else { chip.title = "" }
            chip.toolTip = hint.map { String(localized: "Open “\(folderName)” in \(entry.title) (\($0))") }
                ?? String(localized: "Open “\(folderName)” in \(entry.title)")
            chip.launcherLabel(String(localized: "Open here in \(entry.title)"))
            let help = hint == nil ? nil : String(localized: "Shortcut: Option \(index + 1)")
            chip.setAccessibilityHelp(help)
            chip.cell?.setAccessibilityHelp(help)
            chip.launcherIdentifier("launcher.chip:\(entry.item.id)")
            return Self.measure(chip, showsName: chip.showsName)
        }
        addButton.toolTip = String(localized: "Choose the apps for “\(folderName)”")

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
        show(addButton, plan.showsAdd)
        if plan.showsAdd {
            style(addButton)
            let width = icons ? addWidths.icon : addWidths.full
            place(addButton, width: width, height: Self.chipHeight)
            x += width + CGFloat(pieces.spacing)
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
            "visible": chipButtons.prefix(plan.visibleChips).compactMap(\.item?.id),
            "overflow": chipButtons.dropFirst(plan.visibleChips).compactMap(\.item?.id),
            "addInBar": plan.showsAdd, "overflowShown": plan.showsOverflow, "originShown": plan.originWidth > 0, "titleShown": plan.showsTitle,
            // what each button shows and what a pointer resting on it says (X26: an app shows its icon alone)
            "buttons": chipButtons.prefix(plan.visibleChips).map { chip -> [String: Any] in
                ["id": chip.item?.id ?? "", "showsName": chip.imagePosition != .imageOnly, "width": Double(chip.frame.width), "toolTip": chip.toolTip ?? ""]
            },
            "addShowsName": addButton.imagePosition != .imageOnly,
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
        // the target is read now, not when the button was filled: the selection may have changed since
        if let item = sender.item { open(itemID: item.id) }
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
        /// What the button opens now.
        var item: LauncherItem?
        /// A command carries its name while there is room; an app never does (`LauncherBarFit.showsName`, X26).
        var showsName: Bool { item.map(LauncherBarFit.showsName) ?? false }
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
