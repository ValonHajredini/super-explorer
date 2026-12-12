import AppKit
import SuperExplorerCore

/// The strip above a pane while it lists the files of one tag: a colour chip, "Files tagged “Urgent”", how many, and a button that
/// closes the list (Back and Escape do the same). Hidden — and out of the layout — in every other pane.
final class TagListBanner: NSView {
    private let context: PaneContext
    private let chip = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let count = NSTextField(labelWithString: "")
    private let close = NSButton()
    private let separator = NSBox()
    private var loop: ObservationLoop?
    /// The strip is 34 points tall below the toolbar: the panes run under the (glass) toolbar, so the strip is as tall as the toolbar's
    /// safe area PLUS that, and its content sits in the lower 34 points.
    private static let stripHeight: CGFloat = 34
    private var heightConstraint: NSLayoutConstraint?
    private var leadingConstraint: NSLayoutConstraint?
    private var trailingConstraint: NSLayoutConstraint?

    init(context: PaneContext) {
        self.context = context
        super.init(frame: .zero)
        setAccessibilityIdentifier("tags.banner")
        setAccessibilityRole(.group)
        build()
        isHidden = true
        loop = ObservationLoop { [weak self] in self?.refresh() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    private func build() {
        title.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        title.lineBreakMode = .byTruncatingTail
        title.setAccessibilityIdentifier("tags.banner.title")
        title.cell?.setAccessibilityIdentifier("tags.banner.title")
        count.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        count.textColor = .secondaryLabelColor
        count.setAccessibilityIdentifier("tags.banner.count")
        count.cell?.setAccessibilityIdentifier("tags.banner.count")
        close.bezelStyle = .accessoryBarAction
        close.isBordered = false
        close.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: String(localized: "Close the tag list"))
        close.contentTintColor = .secondaryLabelColor
        close.target = self
        close.action = #selector(closeList)
        close.toolTip = String(localized: "Back to the folder")
        close.setAccessibilityIdentifier("tags.banner.close")
        close.cell?.setAccessibilityIdentifier("tags.banner.close")
        close.setAccessibilityLabel(String(localized: "Close the tag list"))
        separator.boxType = .separator

        for v in [chip, title, count, close, separator] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        title.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        NSLayoutConstraint.activate([
            chip.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 0),
            chip.centerYAnchor.constraint(equalTo: bottomAnchor, constant: -Self.stripHeight / 2),
            chip.widthAnchor.constraint(equalToConstant: 12),
            chip.heightAnchor.constraint(equalToConstant: 12),
            title.leadingAnchor.constraint(equalTo: chip.trailingAnchor, constant: 8),
            title.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            count.leadingAnchor.constraint(equalTo: title.trailingAnchor, constant: 8),
            count.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            count.trailingAnchor.constraint(lessThanOrEqualTo: close.leadingAnchor, constant: -8),
            close.trailingAnchor.constraint(equalTo: trailingAnchor, constant: 0),
            close.centerYAnchor.constraint(equalTo: chip.centerYAnchor),
            close.widthAnchor.constraint(equalToConstant: 20),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        // the content area runs under the glass sidebar (and the toolbar): the strip keeps its content inside the safe area
        leadingConstraint = constraints.first { $0.firstItem === chip && $0.firstAttribute == .leading }
        trailingConstraint = constraints.first { $0.firstItem === close && $0.firstAttribute == .trailing }
        let height = heightAnchor.constraint(equalToConstant: Self.stripHeight)
        height.isActive = true
        heightConstraint = height
    }

    override func layout() {
        super.layout()
        // AppKit has no "safe area changed" callback: ask at every layout (the toolbar's height does not change while it runs)
        let wanted = Self.stripHeight + safeAreaInsets.top
        if heightConstraint?.constant != wanted { heightConstraint?.constant = wanted }
        let leading = 14 + safeAreaInsets.left, trailing = -(10 + safeAreaInsets.right)
        if leadingConstraint?.constant != leading { leadingConstraint?.constant = leading }
        if trailingConstraint?.constant != trailing { trailingConstraint?.constant = trailing }
    }

    /// Reads the pane and its entries (observable), so it follows the list as files arrive and leave.
    private func refresh() {
        let model = context.model
        guard let pane = model.pane(context.paneID), let tag = pane.taggedFiles else {
            isHidden = true
            return
        }
        let entries = model.paneEntries(context.paneID)
        let n = entries.entries.count
        let loading = entries.loadState == .loading
        let store = TagStore.shared
        let found = FinderTag(name: tag, color: store.color(named: tag))
        isHidden = false
        chip.image = TagImages.chip(for: found)
        title.stringValue = String(localized: "Files tagged “\(tag)”")
        if loading {
            count.stringValue = String(localized: "Searching…")
        } else if n == 0 {
            count.stringValue = String(localized: "Nothing is tagged “\(tag)”")
        } else {
            count.stringValue = n == 1 ? String(localized: "1 item") : String(localized: "\(n) items")
        }
        setAccessibilityLabel(String(localized: "Files tagged “\(tag)”"))
    }

    /// The ✕ is the command `tags.close` (Esc), like every other way of doing something.
    @objc private func closeList() {
        _ = CommandDispatcher.shared.run(commandID: "tags.close", in: context.window.commandContext(paneID: context.paneID))
    }
}
