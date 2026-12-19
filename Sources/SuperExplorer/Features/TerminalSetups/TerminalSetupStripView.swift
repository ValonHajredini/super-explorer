import AppKit
import SuperExplorerCore

/// The footer's strip of saved terminal setups (TM5): a "Save Setup" button while the tab can be saved, then one chip per saved setup, and a
/// "»" menu for the chips that do not fit. All stock controls — borderless-until-hovered recessed `NSButton`s (the look of Finder's search
/// scope bar: the setup this tab is shows pressed in), SF Symbols, a small `NSProgressIndicator` where a chip's glyph is while a shell of
/// that setup is working. A chip whose program waits for an answer is tinted yellow with a question mark, one whose work ended while
/// nobody looked green with a check mark (TM6; system colours — macOS has no control that says this).
/// Laid out by hand so the room is decided from the real widths (`TerminalSetupChipFit`, Core), never guessed.
final class TerminalSetupStripView: NSView {
    struct Chip: Equatable {
        var id: String
        var name: String
        var activity: TerminalActivity = .idle
        /// What the waiting program asks, in its own words (the tooltip).
        var note = ""
        var selected: Bool

        var busy: Bool { activity == .working }
    }

    /// What the strip's buttons ask for; the window's `TerminalSetupActions` answer.
    struct Handlers {
        var save: () -> Void = {}
        /// The footer's "Update Setup": save this tab's arrangement over the setup it is (TM8).
        var updateThisTab: () -> Void = {}
        var choose: (String) -> Void = { _ in }
        var openInNewTab: (String) -> Void = { _ in }
        var rename: (String) -> Void = { _ in }
        var update: (String) -> Void = { _ in }
        var remove: (String) -> Void = { _ in }
    }

    static let height: CGFloat = 20
    static let gap: CGFloat = 4

    var handlers = Handlers()
    /// "Update with This Tab" needs a tab that has a terminal to take the arrangement from.
    var canUpdate = true { didSet { if canUpdate != oldValue { refreshMenus() } } }
    private(set) var chips: [Chip] = []
    private(set) var showsSave = false
    /// The name of the setup this tab is while it has moved away from what was saved: the footer then offers "Update Setup" where "Save Setup" sits (TM8).
    private(set) var updatesName: String?
    /// The chips shown, in order; the ones left out are behind the "»" menu (`overflow`).
    private(set) var visibleIDs: [String] = []
    private(set) var overflowIDs: [String] = []
    /// The save button shows only its glyph when there is no room for its words.
    private(set) var saveIsCompact = false

    private var buttons: [String: SetupChipButton] = [:]
    private let save = SetupStripButton(toggle: false)
    private let updateButton = SetupStripButton(toggle: false)
    private let overflow = SetupStripButton(toggle: false)

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Terminal setups"))
        setAccessibilityIdentifier("terminal-setups")

        save.title = String(localized: "Save Setup")
        save.setSymbol("square.and.arrow.down")
        save.toolTip = String(localized: "Save this window's panes and terminals as a setup you can bring back from any window")
        save.identify("terminal-setup.save", label: String(localized: "Save Setup"))
        save.target = self
        save.action = #selector(saveClicked)

        updateButton.title = String(localized: "Update Setup")
        updateButton.setSymbol("arrow.triangle.2.circlepath")
        updateButton.toolTip = String(localized: "Save this tab's panes, terminals, splits and folders over the setup it is")
        updateButton.identify("terminal-setup.update", label: String(localized: "Update Setup"))
        updateButton.target = self
        updateButton.action = #selector(updateClicked)

        overflow.title = ""
        overflow.setSymbol("chevron.forward.2")
        overflow.toolTip = String(localized: "More setups")
        overflow.identify("terminal-setup.overflow", label: String(localized: "More setups"))
        overflow.target = self
        overflow.action = #selector(overflowClicked)

        addSubview(save)
        addSubview(updateButton)
        addSubview(overflow)
        save.isHidden = true
        updateButton.isHidden = true
        overflow.isHidden = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    // MARK: content

    /// The button at the strip's start: "Save Setup" for a tab that is no setup, "Update Setup" for one that moved away from its own.
    private var leading: SetupStripButton? { showsSave ? save : (updatesName != nil ? updateButton : nil) }

    func update(chips newChips: [Chip], showsSave newShowsSave: Bool, updatesName newUpdatesName: String? = nil) {
        let changedSet = newChips.map(\.id) != chips.map(\.id) || newChips.map(\.name) != chips.map(\.name)
        guard changedSet || newChips != chips || newShowsSave != showsSave || newUpdatesName != updatesName else { return }
        chips = newChips
        showsSave = newShowsSave
        updatesName = newShowsSave ? nil : newUpdatesName
        updateButton.identify("terminal-setup.update", label: String(localized: "Update “\(updatesName ?? "")” with this tab"))
        let ids = Set(newChips.map(\.id))
        for (id, button) in buttons where !ids.contains(id) {
            button.removeFromSuperview()
            buttons[id] = nil
        }
        for chip in newChips {
            let button = buttons[chip.id] ?? makeButton(chip.id)
            button.apply(chip)
            button.menu = menu(for: chip.id)
        }
        save.isHidden = !newShowsSave
        updateButton.isHidden = updatesName == nil
        invalidateIntrinsicContentSize()
        needsLayout = true
        // the tooltip of "»" and the menu behind it name what is in them now
        overflow.menu = overflowMenu()
    }

    private func makeButton(_ id: String) -> SetupChipButton {
        let button = SetupChipButton()
        button.target = self
        button.action = #selector(chipClicked(_:))
        button.setIdentifier(id)
        buttons[id] = button
        addSubview(button)
        return button
    }

    // MARK: size and layout

    /// The width the strip would like: the save button, every chip, no "»".
    var naturalWidth: CGFloat {
        var width: CGFloat = 0
        if let leading { width += leading.naturalWidth(compact: false) }
        let chipWidths = chips.map { buttons[$0.id]?.naturalWidth ?? 0 }
        if leading != nil, !chipWidths.isEmpty { width += Self.gap }
        return width + chipWidths.reduce(0, +) + Self.gap * CGFloat(max(chipWidths.count - 1, 0))
    }

    override var intrinsicContentSize: NSSize { NSSize(width: naturalWidth, height: Self.height) }

    override func layout() {
        super.layout()
        var x: CGFloat = 0
        // the save button gives up its words before a chip gives up its place
        saveIsCompact = false
        if let leading {
            let full = leading.naturalWidth(compact: false)
            let chipsNeed = chips.isEmpty ? 0 : Self.gap + (chips.map { buttons[$0.id]?.naturalWidth ?? 0 }.min() ?? 0)
            saveIsCompact = bounds.width < full + chipsNeed
            let width = min(leading.naturalWidth(compact: saveIsCompact), bounds.width)
            leading.setCompact(saveIsCompact)
            leading.frame = NSRect(x: 0, y: 0, width: width, height: Self.height)
            x = width + Self.gap
        }
        let widths = chips.map { Double(buttons[$0.id]?.naturalWidth ?? 0) }
        let overflowWidth = Double(overflow.naturalWidth(compact: true))
        let selected = chips.firstIndex { $0.selected }
        let shown = TerminalSetupChipFit.visible(
            widths: widths, available: Double(max(bounds.width - x, 0)), overflow: overflowWidth, gap: Double(Self.gap), selected: selected)
        visibleIDs = shown.map { chips[$0].id }
        overflowIDs = chips.map(\.id).filter { !visibleIDs.contains($0) }
        for chip in chips {
            guard let button = buttons[chip.id] else { continue }
            if visibleIDs.contains(chip.id) {
                let width = CGFloat(widths[chips.firstIndex(of: chip) ?? 0])
                button.isHidden = false
                button.frame = NSRect(x: x, y: 0, width: width, height: Self.height)
                x += width + Self.gap
            } else {
                button.isHidden = true
            }
        }
        let hasOverflow = !overflowIDs.isEmpty
        overflow.isHidden = !hasOverflow
        if hasOverflow {
            overflow.frame = NSRect(x: x, y: 0, width: CGFloat(overflowWidth), height: Self.height)
            // "»" says what the chips behind it would: its own glyph stays
            overflow.setActivity(TerminalActivity.combined(chips.filter { overflowIDs.contains($0.id) }.map(\.activity)), swapsGlyph: false)
            overflow.menu = overflowMenu()
        }
    }

    // MARK: clicks

    @objc private func saveClicked() { handlers.save() }
    @objc private func updateClicked() { handlers.updateThisTab() }

    @objc private func chipClicked(_ sender: SetupChipButton) {
        // a chip is a button, not a switch: what it shows (pressed = this tab's setup) is the model's to say, never the click's
        sender.apply(chips.first { $0.id == sender.setupID } ?? Chip(id: sender.setupID, name: sender.title, selected: false))
        handlers.choose(sender.setupID)
    }

    @objc private func overflowClicked() {
        // a menu that pops up is modal: an e2e app reads it through the context-menu verb instead
        guard !AppServices.shared.environment.isE2E else { return }
        overflowMenu().popUp(positioning: nil, at: NSPoint(x: 0, y: overflow.bounds.height + 2), in: overflow)
    }

    // MARK: menus

    private func menu(for id: String) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (title, action, enabled) in [
            (String(localized: "Open in New Tab"), #selector(menuOpenInNewTab(_:)), true),
            (String(localized: "Rename…"), #selector(menuRename(_:)), true),
            (String(localized: "Update with This Tab"), #selector(menuUpdate(_:)), canUpdate),
            (String(localized: "Remove"), #selector(menuRemove(_:)), true),
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = id
            item.isEnabled = enabled
            menu.addItem(item)
        }
        return menu
    }

    private func refreshMenus() {
        for chip in chips { buttons[chip.id]?.menu = menu(for: chip.id) }
    }

    /// The setups that do not fit, as a menu: choosing one is clicking its chip.
    private func overflowMenu() -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for chip in chips where overflowIDs.contains(chip.id) {
            let item = NSMenuItem(title: chip.name, action: #selector(menuChoose(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = chip.id
            item.image = NSImage(systemSymbolName: "terminal", accessibilityDescription: nil)
            item.state = chip.selected ? .on : .off
            switch chip.activity {
            case .working: item.badge = NSMenuItemBadge(string: String(localized: "Running"))
            case .waiting: item.badge = NSMenuItemBadge(string: String(localized: "Waiting"))
            case .finished: item.badge = NSMenuItemBadge(string: String(localized: "Finished"))
            case .idle: break
            }
            menu.addItem(item)
        }
        return menu
    }

    @objc private func menuChoose(_ item: NSMenuItem) { if let id = item.representedObject as? String { handlers.choose(id) } }
    @objc private func menuOpenInNewTab(_ item: NSMenuItem) { if let id = item.representedObject as? String { handlers.openInNewTab(id) } }
    @objc private func menuRename(_ item: NSMenuItem) { if let id = item.representedObject as? String { handlers.rename(id) } }
    @objc private func menuUpdate(_ item: NSMenuItem) { if let id = item.representedObject as? String { handlers.update(id) } }
    @objc private func menuRemove(_ item: NSMenuItem) { if let id = item.representedObject as? String { handlers.remove(id) } }

    // MARK: window

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { TerminalSetupsModel.shared.stripAppeared(self) }
    }

    // MARK: the test driver

    var report: [String: Any] {
        func frame(_ view: NSView) -> [String: Double] {
            let rect = view.convert(view.bounds, to: nil)
            let height = window?.contentView?.frame.height ?? 0
            return ["x": rect.minX, "y": height - rect.maxY, "width": rect.width, "height": rect.height]
        }
        return [
            "chips": chips.map { chip -> [String: Any] in
                let button = buttons[chip.id]
                return [
                    "id": chip.id, "name": chip.name, "busy": chip.busy, "selected": chip.selected,
                    "activity": chip.activity.rawValue, "tint": button?.tintName ?? "", "glyph": button?.shownSymbol ?? "",
                    "tooltip": button?.toolTip ?? "",
                    "shown": visibleIDs.contains(chip.id), "spinner": button?.spinnerIsShown ?? false,
                    "pressed": button?.state == .on, "frame": button.map(frame) ?? [:],
                ]
            },
            "visible": visibleIDs, "overflow": overflowIDs, "overflowBusy": overflow.spinnerIsShown, "overflowTint": overflow.tintName,
            "saveShown": showsSave && !save.isHidden, "saveCompact": saveIsCompact, "saveFrame": frame(save),
            "updateShown": updatesName != nil && !updateButton.isHidden, "updateTitle": updateButton.title, "updateLabel": updateButton.accessibilityLabel() ?? "",
            "updateFrame": frame(updateButton),
            "width": bounds.width, "naturalWidth": naturalWidth,
        ]
    }
}

// MARK: the buttons

/// A recessed button that shows only its glyph and title, borderless until the pointer is over it, and never takes the keyboard (the
/// shell keeps it while a chip is clicked).
class SetupStripButton: NSButton {
    private var symbolName = ""
    private let spinner = NSProgressIndicator()
    private var placeholder: NSImage?
    private(set) var spinnerIsShown = false
    private(set) var activity: TerminalActivity = .idle
    private var swapsGlyph = true

    /// The colour a state gives the button: a question that waits is yellow, work that ended unseen is green.
    private var tint: NSColor? {
        switch activity {
        case .waiting: .systemYellow
        case .finished: .systemGreen
        case .idle, .working: nil
        }
    }

    /// "yellow" / "green" / "" (the test driver).
    var tintName: String {
        switch activity {
        case .waiting: "yellow"
        case .finished: "green"
        case .idle, .working: ""
        }
    }

    /// The symbol shown now ("" while the spinner has its place).
    var shownSymbol: String { spinnerIsShown ? "" : stateSymbol }

    private var stateSymbol: String {
        guard swapsGlyph else { return symbolName }
        switch activity {
        case .waiting: return "questionmark.circle.fill"
        case .finished: return "checkmark.circle.fill"
        case .idle, .working: return symbolName
        }
    }

    init(toggle: Bool) {
        super.init(frame: .zero)
        bezelStyle = .recessed
        setButtonType(toggle ? .pushOnPushOff : .momentaryPushIn)
        showsBorderOnlyWhileMouseInside = true
        controlSize = .small
        font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        imagePosition = .imageLeading
        imageHugsTitle = true
        lineBreakMode = .byTruncatingTail
        spinner.style = .spinning
        spinner.controlSize = .mini
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        spinner.isHidden = true
        addSubview(spinner)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Both the control and its cell carry the identifier, so the driver and VoiceOver find it (see "Test driver" in CLAUDE.md).
    func identify(_ identifier: String, label: String) {
        setAccessibilityIdentifier(identifier)
        cell?.setAccessibilityIdentifier(identifier)
        setAccessibilityLabel(label)
        cell?.setAccessibilityLabel(label)
        spinner.setAccessibilityIdentifier("\(identifier).spinner")
        spinner.setAccessibilityLabel(String(localized: "Running a command"))
    }

    func setSymbol(_ name: String) {
        symbolName = name
        showGlyph()
    }

    private func glyph() -> NSImage? {
        var configuration = NSImage.SymbolConfiguration(pointSize: 10, weight: .regular)
        // a state's glyph is a disc in the state's colour with its mark cut clear on it — dark on yellow, white on green, as the
        // system draws its own badges (a palette image is no template: the button leaves its colours alone)
        if swapsGlyph, let tint {
            let mark: NSColor = activity == .waiting ? NSColor.black.withAlphaComponent(0.8) : .white
            configuration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold).applying(.init(paletteColors: [mark, tint]))
        }
        return NSImage(systemSymbolName: stateSymbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
    }

    private func showGlyph() {
        let image = glyph()
        if spinnerIsShown {
            // the spinner takes the glyph's place: a blank image of its size keeps the title where it is
            placeholder = NSImage(size: NSSize(width: max(image?.size.width ?? 12, 12), height: image?.size.height ?? 12))
            self.image = placeholder
        } else {
            self.image = image
        }
    }

    /// What the setup is doing: while a shell works the glyph gives way to a spinner of the same room; a question that waits and
    /// work that ended unseen tint the button and (a chip) change its glyph.
    func setActivity(_ new: TerminalActivity, swapsGlyph swaps: Bool = true) {
        guard new != activity || swaps != swapsGlyph else { return }
        activity = new
        swapsGlyph = swaps
        let busy = new == .working
        let spinnerChanged = busy != spinnerIsShown
        spinnerIsShown = busy
        showGlyph()
        if spinnerChanged {
            spinner.isHidden = !busy
            if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        }
        showTint()
        needsLayout = true
    }

    /// The tint is a soft fill of the state's system colour behind the button's own drawing.
    private func showTint() {
        guard let tint else {
            layer?.backgroundColor = nil
            return
        }
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let strength = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.55 : 0.3
            layer?.backgroundColor = tint.withAlphaComponent(strength).cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        showTint()
        showGlyph()
    }

    /// The glyph only (no room for the words).
    func setCompact(_ compact: Bool) {
        imagePosition = compact ? .imageOnly : .imageLeading
    }

    var naturalWidth: CGFloat { naturalWidth(compact: false) }

    func naturalWidth(compact: Bool) -> CGFloat {
        let saved = imagePosition
        imagePosition = compact ? .imageOnly : .imageLeading
        let width = ceil(cell?.cellSize.width ?? fittingSize.width)
        imagePosition = saved
        return width + 2
    }

    override func layout() {
        super.layout()
        guard spinnerIsShown else { return }
        let slot = cell?.imageRect(forBounds: bounds) ?? NSRect(x: 8, y: 4, width: 12, height: 12)
        let size = spinner.fittingSize
        spinner.frame = NSRect(
            x: slot.midX - size.width / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }
}

/// One chip: the setup's terminal glyph and name. Pressed in while it is the setup of the tab in front.
final class SetupChipButton: SetupStripButton {
    private(set) var setupID = ""

    init() {
        super.init(toggle: true)
        setSymbol("terminal")
        // a chip is wider than a word and never wider than a long name's worth
        cell?.truncatesLastVisibleLine = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func setIdentifier(_ id: String) {
        setupID = id
        identify("terminal-setup:\(id)", label: title)
    }

    func apply(_ chip: TerminalSetupStripView.Chip) {
        setupID = chip.id
        title = chip.name
        state = chip.selected ? .on : .off
        setActivity(chip.activity)
        let label: String
        switch chip.activity {
        case .working:
            label = String(localized: "\(chip.name), running a command")
            toolTip = String(localized: "\(chip.name) — a terminal is running a command")
        case .waiting:
            label = String(localized: "\(chip.name), waiting for your answer")
            toolTip =
                chip.note.isEmpty
                ? String(localized: "\(chip.name) — a terminal is waiting for your answer")
                : String(localized: "\(chip.name) — a terminal is waiting for your answer: \(chip.note)")
        case .finished:
            label = String(localized: "\(chip.name), finished")
            toolTip = String(localized: "\(chip.name) — a terminal has finished")
        case .idle:
            label = chip.name
            toolTip = chip.name
        }
        identify("terminal-setup:\(chip.id)", label: label)
        setAccessibilityValue(chip.selected ? String(localized: "This tab") : nil)
    }

    override func naturalWidth(compact: Bool) -> CGFloat { min(super.naturalWidth(compact: false), 180) }
}
