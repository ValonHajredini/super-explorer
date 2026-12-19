import AppKit
import SuperExplorerCore

/// The strip on top of each pane of a split tab (the SplitView artboard's pane header): the pane's number — which is also its
/// ⌥⌘ key — the Back button of THIS pane, "parent › folder", how many items it holds (and how many are selected), and ✕ to close it.
/// A `paneTops` contribution: it is out of the way (hidden, no height) while the tab has one pane. The active pane's header is
/// tinted with the accent colour and its number is filled.
///
/// The window's path bar and status bar (bottom) follow the ACTIVE pane; this strip is what every pane says about itself.
final class PaneHeaderView: NSView {
    private let context: PaneContext
    private let badge = NSImageView()
    private let backButton = NSButton()
    private let crumbs = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private let closeButton = PaneCloseButton()
    /// A terminal's "Follow folder" (TM2): it and the file pane beside it go to the same folder.
    private let followBox = NSButton(checkboxWithTitle: String(localized: "Follow folder"), target: nil, action: nil)
    /// A terminal's "Split Terminal Right / Down" (TM3): the pane's focused shell is split. A lone terminal pane has no other place for
    /// them than the menu and the right-click menu, so the strip — which a terminal shows even alone — carries two small buttons.
    private let splitRightButton = NSButton()
    private let splitDownButton = NSButton()
    private let tint = NSView()
    private var loop: ObservationLoop?
    /// What `crumbs` was last written for: the folder, and whether it is a terminal's title (TM1).
    private var crumbsKey = ""

    static let height = CGFloat(TerminalSplitLimits.paneStripHeight)

    init(context: PaneContext) {
        self.context = context
        super.init(frame: .zero)
        setAccessibilityElement(false)
        setAccessibilityIdentifier("split.header")

        tint.wantsLayer = true
        tint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(tint)

        badge.imageScaling = .scaleProportionallyDown
        badge.setContentHuggingPriority(.required, for: .horizontal)
        badge.setAccessibilityElement(true)  // a cell-based control exposes its cell; the view itself carries our label and identifier
        badge.setAccessibilityIdentifier("split.badge")

        for control in [crumbs, count] as [NSView] { control.setAccessibilityElement(true) }
        configure(button: backButton, symbol: "chevron.backward", action: #selector(back))
        backButton.setAccessibilityLabel(String(localized: "Back"))
        backButton.setAccessibilityIdentifier("split.back")
        backButton.toolTip = String(localized: "Back")

        configure(button: closeButton, symbol: "xmark", action: #selector(close))
        closeButton.setAccessibilityIdentifier("split.close")
        closeButton.setContentHuggingPriority(.required, for: .horizontal)

        crumbs.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
        crumbs.lineBreakMode = .byTruncatingHead
        crumbs.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        crumbs.setContentHuggingPriority(.init(1), for: .horizontal)
        crumbs.setAccessibilityIdentifier("split.crumbs")

        count.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        count.textColor = .secondaryLabelColor
        count.lineBreakMode = .byTruncatingTail
        count.alignment = .right
        count.setContentCompressionResistancePriority(.init(2), for: .horizontal)  // it goes first when the pane is narrow
        count.setContentHuggingPriority(.required, for: .horizontal)
        count.setAccessibilityIdentifier("split.count")

        followBox.controlSize = .small
        followBox.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        followBox.target = self
        followBox.action = #selector(toggleFollow)
        followBox.setContentHuggingPriority(.required, for: .horizontal)
        followBox.isHidden = true

        configure(button: splitRightButton, symbol: "rectangle.split.2x1", action: #selector(splitRight))
        configure(button: splitDownButton, symbol: "rectangle.split.1x2", action: #selector(splitDown))
        splitRightButton.toolTip = String(localized: "Split Terminal Right")
        splitRightButton.setAccessibilityLabel(String(localized: "Split Terminal Right"))
        splitDownButton.toolTip = String(localized: "Split Terminal Down")
        splitDownButton.setAccessibilityLabel(String(localized: "Split Terminal Down"))
        for button in [splitRightButton, splitDownButton] {
            button.isHidden = true
            button.setContentHuggingPriority(.required, for: .horizontal)
        }

        let stack = NSStackView(views: [badge, backButton, crumbs, count, followBox, splitRightButton, splitDownButton, closeButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 0, left: 8, bottom: 0, right: 6)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        let separator = NSBox()
        separator.boxType = .separator
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        // the pane runs under the toolbar and the floating sidebar: the strip's content starts where they end (the safe area), as the groups strip does
        let guide = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: guide.topAnchor),
            stack.heightAnchor.constraint(equalToConstant: Self.height - 1),
            stack.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            stack.bottomAnchor.constraint(equalTo: separator.topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
            tint.topAnchor.constraint(equalTo: guide.topAnchor),
            tint.leadingAnchor.constraint(equalTo: leadingAnchor),
            tint.trailingAnchor.constraint(equalTo: trailingAnchor),
            tint.bottomAnchor.constraint(equalTo: bottomAnchor),
            badge.widthAnchor.constraint(equalToConstant: 18),
            badge.heightAnchor.constraint(equalToConstant: 18),
            backButton.widthAnchor.constraint(equalToConstant: 18),
            closeButton.widthAnchor.constraint(equalToConstant: 18),
            splitRightButton.widthAnchor.constraint(equalToConstant: 18),
            splitDownButton.widthAnchor.constraint(equalToConstant: 18),
        ])
        loop = ObservationLoop { [weak self] in self?.update() }
        // the accent colour was changed in System Settings: the tint is made of it
        NotificationCenter.default.addObserver(
            self, selector: #selector(systemColorsChanged), name: NSColor.systemColorsDidChangeNotification, object: nil)
    }

    @objc private func systemColorsChanged() { update() }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric) }

    /// A pane's stack of strips lays its views out by their own width; this one is as wide as the pane.
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        guard let superview else { return }
        translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            leadingAnchor.constraint(equalTo: superview.leadingAnchor),
            trailingAnchor.constraint(equalTo: superview.trailingAnchor),
        ])
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        update()
    }

    private func configure(button: NSButton, symbol: String, action: Selector) {
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 10, weight: .semibold))
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = action
        button.focusRingType = .default
        button.setAccessibilityElement(true)
    }

    // MARK: what it shows

    private func update() {
        let model = context.model
        let tab = model.activeTab
        guard let pane = model.pane(context.paneID) else { return }
        let split = tab.panes.count > 1
        // a terminal says which shell it is and where, and can be closed, also when it is the only pane
        let terminal = pane.isTerminal
        let map = pane.isSuperDrop  // NB1: the Super Drop map has no folder to go back in and no items to count
        let shown = split || terminal
        if isHidden == shown { isHidden = !shown }
        guard shown else { return }
        badge.isHidden = !split
        backButton.isHidden = terminal || map
        count.isHidden = terminal || map
        followBox.isHidden = !terminal
        splitRightButton.isHidden = !terminal
        splitDownButton.isHidden = !terminal
        let number = SplitPaneNumbering.number(of: context.paneID, in: tab)
        let active = tab.activePaneID == context.paneID

        badge.image = NSImage(systemSymbolName: "\(number).square\(active ? ".fill" : "")", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 15, weight: .regular))
        badge.contentTintColor = active ? .controlAccentColor : .secondaryLabelColor
        badge.setAccessibilityLabel(String(localized: "Pane \(number)"))

        // the names are asked of the file system: once per folder, not with every selection change of any pane
        let key = "\(terminal) \(map) \(pane.path.path)"
        if crumbsKey != key {
            crumbsKey = key
            let title =
                terminal
                ? TerminalTitle.make(
                    shell: TerminalSession.userShellName, folder: pane.path.path, home: AppServices.shared.environment.home.path)
                : nil
            let name = map ? String(localized: "Super Drop") : nil
            crumbs.stringValue = name ?? title ?? SplitPaneNumbering.crumbs(of: pane.path)
            crumbs.toolTip = map ? nil : pane.path.path
            crumbs.setAccessibilityLabel(name ?? title ?? pane.path.path)
        }
        crumbs.textColor = active ? .labelColor : .secondaryLabelColor

        let entries = model.paneEntries(context.paneID).entries.count
        var text = StatusText.items(entries)
        if !pane.selection.isEmpty { text += " · " + StatusText.selected(pane.selection.count) }
        count.stringValue = text

        if terminal {
            followBox.state = TerminalSettings.shared.follow ? .on : .off
            let follows = tab.followTarget(of: context.paneID) != nil
            followBox.isEnabled = follows
            followBox.toolTip =
                follows
                ? String(localized: "The terminal and the file list beside it go to the same folder")
                : String(localized: "There is no file list for this terminal to follow")
            splitRightButton.setAccessibilityIdentifier("terminal.header-split-right:\(number)")
            splitDownButton.setAccessibilityIdentifier("terminal.header-split-down:\(number)")
            followBox.setAccessibilityIdentifier("terminal.follow:\(number)")
            followBox.cell?.setAccessibilityIdentifier("terminal.follow:\(number)")
        }

        backButton.isEnabled = pane.canGoBack
        let closeTitle = terminal ? String(localized: "Close Terminal") : String(localized: "Close Pane \(number)")
        closeButton.setAccessibilityLabel(closeTitle)
        closeButton.toolTip = closeTitle
        closeButton.setAccessibilityIdentifier("split.close:\(number)")
        backButton.setAccessibilityIdentifier("split.back:\(number)")

        // a wash of the accent colour; stronger with Increase Contrast, where 12 % is hard to tell from none
        let wash = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast ? 0.28 : 0.12
        effectiveAppearance.performAsCurrentDrawingAppearance {
            tint.layer?.backgroundColor = active ? NSColor.controlAccentColor.withAlphaComponent(wash).cgColor : nil
        }
    }

    // MARK: actions (on THIS pane, whichever is active)

    @objc private func toggleFollow() {
        CommandDispatcher.shared.run(commandID: "terminal.follow", in: context.window.commandContext(paneID: context.paneID))
    }

    /// Split the pane's focused shell (the pane need not be the active one: the new shell activates it).
    @objc private func splitRight() { split(.columns) }
    @objc private func splitDown() { split(.rows) }

    private func split(_ axis: TerminalSplitAxis) {
        guard let pane = context.model.pane(context.paneID), pane.isTerminal else { return }
        TerminalActions.split(axis, shell: pane.focusedShell, in: context.window.commandContext(paneID: context.paneID))
    }

    @objc private func back() {
        CommandDispatcher.shared.run(commandID: "go.back", in: context.window.commandContext(paneID: context.paneID))
    }

    @objc private func close() {
        if context.model.pane(context.paneID)?.isTerminal == true {
            let context = context
            TerminalCloseGuard.shared.whenAllowed(ending: [context.paneID], on: context.window.window) {
                SplitActions.finishEditing(in: context.window)
                context.model.closeTerminal(context.paneID)  // alone in its tab it turns back into the folder's list
            }
        } else {
            SplitActions.close(context.paneID, in: context.window)
        }
    }
}

/// The ✕ of a pane header. The activation monitor leaves a click on it alone: closing a pane that is not the active one keeps the
/// active one active.
final class PaneCloseButton: NSButton {}

/// Pane numbers and the words about them.
enum SplitPaneNumbering {
    /// 1…4, in reading order (the order the panes are in).
    static func number(of id: PaneID, in tab: TabState) -> Int {
        (tab.shape.ids.firstIndex(of: id) ?? tab.panes.firstIndex { $0.id == id } ?? 0) + 1
    }

    /// "parent › folder" — the folder's own name and the one it is in; the root is "/" alone.
    static func crumbs(of url: URL) -> String {
        let name = FileManager.default.displayName(atPath: url.path)
        let parent = url.deletingLastPathComponent()
        guard url.path != "/", parent.path != url.path else { return name }
        let parentName = FileManager.default.displayName(atPath: parent.path)
        return "\(parentName) › \(name)"
    }
}
