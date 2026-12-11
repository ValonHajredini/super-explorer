import AppKit
import SuperExplorerCore

/// The "Open here" bar above a pane's file list: one stock accessory-bar button per app (its real icon, its name and the key that
/// does the same, ⌥1…⌥9), an "Add app" button, and — at the trailing edge — where the set that applies comes from ("Set on Projects ·
/// used by all subfolders"). A click opens the pane's folder, or the one selected subfolder, in that app.
///
/// It is a `paneTops` contribution, so every pane carries its own. It hides itself while the pane searches (the search's scope bar
/// takes its place) and `NSStackView` then gives the room back to the list. The pane's top lies under the toolbar, so the bar adds
/// the toolbar's height itself (its safe area) and keeps its content beside the floating sidebar.
final class LauncherBarView: NSView {
    private let context: PaneContext
    private let titleLabel = NSTextField(labelWithString: String(localized: "Open here"))
    private let chips = NSStackView()
    private let scroll = NSScrollView()
    private let originLabel = NSTextField(labelWithString: "")
    private let row = NSStackView()
    private var loop: ObservationLoop?
    private var entriesLoop: ObservationLoop?
    /// What the buttons were built for: the bar is rebuilt only when this changes (a selection that stays on the same folder is not a change).
    private var builtSignature = ""
    private var lastTarget: URL?
    /// The patterns the shown set's conditions ask about (none = nothing conditional, the folder is never read).
    private var patterns: Set<String> = []

    private static let chipHeight: CGFloat = 24

    init(context: PaneContext) {
        self.context = context
        super.init(frame: .zero)

        titleLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        titleLabel.textColor = .secondaryLabelColor
        titleLabel.setContentHuggingPriority(.required, for: .horizontal)
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        chips.orientation = .horizontal
        chips.spacing = 6
        chips.alignment = .centerY
        chips.translatesAutoresizingMaskIntoConstraints = false

        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.horizontalScrollElasticity = .allowed
        scroll.verticalScrollElasticity = .none
        scroll.documentView = chips
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.setContentHuggingPriority(.init(1), for: .horizontal)
        scroll.setContentCompressionResistancePriority(.init(1), for: .horizontal)
        scroll.setAccessibilityElement(false)
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            chips.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            chips.topAnchor.constraint(equalTo: clip.topAnchor),
            chips.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
            scroll.heightAnchor.constraint(equalToConstant: Self.chipHeight + 4),
        ])

        originLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        originLabel.textColor = .secondaryLabelColor
        originLabel.lineBreakMode = .byTruncatingMiddle
        originLabel.alignment = .right
        originLabel.setContentHuggingPriority(.init(250), for: .horizontal)
        originLabel.setContentCompressionResistancePriority(.init(250), for: .horizontal)
        originLabel.launcherIdentifier("launcher.origin")

        row.orientation = .horizontal
        row.spacing = 8
        row.alignment = .centerY
        row.edgeInsets = NSEdgeInsets(top: 6, left: 16, bottom: 6, right: 16)
        row.setViews([titleLabel, scroll, originLabel], in: .leading)
        row.setClippingResistancePriority(.defaultLow, for: .horizontal)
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
        let hidden = pane.isSearching
        if isHidden != hidden { isHidden = hidden }
        guard !hidden else { return }

        let store = LauncherStore.shared
        let shown = LauncherShown.current(pane: pane, selection: context.model.selectedEntries(context.paneID))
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
        for view in chips.arrangedSubviews {
            chips.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        let folderName = PathUtil.folderTitle(folder, rootName: String(localized: "Macintosh HD"))
        for (index, entry) in shown.entries.enumerated() {
            let chip = ChipButton(item: entry.item)
            chip.bezelStyle = .accessoryBarAction
            chip.controlSize = .small
            chip.imagePosition = .imageLeading
            chip.image = Self.icon(for: entry)
            chip.imageScaling = .scaleProportionallyDown
            let hint = index < LauncherRules.shortcutCount ? "⌥\(index + 1)" : nil
            chip.attributedTitle = Self.title(entry.title, hint: hint)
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
            chip.heightAnchor.constraint(equalToConstant: Self.chipHeight).isActive = true
            chips.addArrangedSubview(chip)
        }
        let add = NSButton(title: "", target: self, action: #selector(addApp))
        add.bezelStyle = .accessoryBarAction
        add.controlSize = .small
        add.imagePosition = .imageLeading
        add.image = NSImage(systemSymbolName: "plus", accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 11, weight: .semibold))
        add.attributedTitle = Self.title(String(localized: "Add app"), hint: nil)
        add.toolTip = String(localized: "Choose the apps for “\(folderName)”")
        add.launcherLabel(String(localized: "Add app"))
        add.launcherIdentifier("launcher.add")
        add.heightAnchor.constraint(equalToConstant: Self.chipHeight).isActive = true
        chips.addArrangedSubview(add)

        originLabel.attributedStringValue = Self.originString(origin)
        originLabel.toolTip = origin.text
        originLabel.setAccessibilityLabel(origin.text)
        chips.needsLayout = true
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
        let text = NSMutableAttributedString(string: origin.text, attributes: [.font: font, .foregroundColor: NSColor.secondaryLabelColor])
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
        let shown = LauncherShown.current(pane: context.pane, selection: context.model.selectedEntries(context.paneID))
        guard let entry = shown.entries.first(where: { $0.item.id == sender.item.id }) else { return }
        LauncherLaunch.run(entry.item, folder: shown.target, in: window)
    }

    @objc private func openSetup() { runCommand("launcher.setup") }
    @objc private func addApp() { runCommand("launcher.add-app") }

    private func runCommand(_ id: String) {
        CommandDispatcher.shared.run(commandID: id, in: context.window.commandContext(paneID: context.paneID))
    }

    private final class ChipButton: NSButton {
        let item: LauncherItem
        init(item: LauncherItem) {
            self.item = item
            super.init(frame: .zero)
        }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }
    }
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
