import AppKit
import SuperExplorerCore

/// **Seams of the icon view's header for other features** (G1 — groups): nothing here needs an edit in `IconView`.
enum IconViewSeams {
    /// How many groups the pane's folder shows: the header then reads "3 groups · 4 folders · 5 files". G1 sets it; read inside the
    /// icon view's observation loop, so an `@Observable` store read here keeps the line live.
    static var groupCount: ((PaneState) -> Int)?
    /// More controls at the right of the header, after the sort pull-down (G1's "Groups first" toggle). One stock control each.
    static var headerAccessories: [(PaneContext) -> NSView] = []
}

/// The line above the icon grid (GridView artboard): "4 folders · 5 files" in secondary text on the left, the sort pull-down
/// ("Sort: Kind, then name") on the right. Stock controls only — a label and a small pull-down `NSPopUpButton`; it is the top
/// of the grid's section header (`IconSectionHeaderView`).
final class IconGridHeaderBar: NSView {
    static let height: CGFloat = 30

    let summaryLabel = NSTextField(labelWithString: "")
    let sortButton = NSPopUpButton(frame: .zero, pullsDown: true)
    private let stack = NSStackView()
    private var shownSort: SortSpec?
    /// Runs the command with this id (the pull-down's items are commands: `icon-view.sort.name`…).
    var onCommand: ((String) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        summaryLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        summaryLabel.setAccessibilityIdentifier("icon-grid.summary")
        summaryLabel.cell?.setAccessibilityIdentifier("icon-grid.summary")

        sortButton.controlSize = .small
        sortButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        sortButton.autoenablesItems = false
        sortButton.setContentHuggingPriority(.required, for: .horizontal)
        for element in [sortButton, sortButton.cell] as [NSAccessibilityProtocol?] {
            element?.setAccessibilityIdentifier("icon-grid.sort")  // its title ("Sort: Name") is its label
        }

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = 8
        stack.setViews([summaryLabel, spacer, sortButton], in: .leading)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: Self.height),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    private(set) var accessories: [NSView] = []
    func addAccessory(_ view: NSView) {
        accessories.append(view)
        stack.addView(view, in: .leading)
    }

    /// `nil` hides the count (the folder is loading or could not be read).
    func show(summary: String?) {
        summaryLabel.stringValue = summary ?? ""
        summaryLabel.isHidden = summary == nil
    }

    /// The pull-down for `sort`: its title, the four keys and the direction, the current ones ticked.
    func show(sort: SortSpec) {
        guard sort != shownSort else { return }
        shownSort = sort
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.addItem(NSMenuItem(title: GridSort.title(for: sort), action: nil, keyEquivalent: ""))  // a pull-down's first item is its title
        for key in GridSort.keys {
            menu.addItem(item(GridSort.label(key), command: IconViewFeature.sortCommandID(key), on: sort.key == key))
        }
        menu.addItem(.separator())
        menu.addItem(item(String(localized: "Ascending"), command: IconViewFeature.sortAscendingID, on: sort.ascending))
        menu.addItem(item(String(localized: "Descending"), command: IconViewFeature.sortDescendingID, on: !sort.ascending))
        sortButton.menu = menu
        // An explicit label (X25): once a toolbar holds an `NSMenuToolbarItem` AppKit answers an EMPTY AXDescription for a pull-down
        // popup button (its AXTitle, "Sort: Name", stays), so the pull-down says its name itself instead of relying on that default.
        let label = GridSort.title(for: sort)
        sortButton.setAccessibilityLabel(label)
        sortButton.cell?.setAccessibilityLabel(label)
    }

    private func item(_ title: String, command: String, on: Bool) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(pick(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = command
        item.state = on ? .on : .off
        item.setAccessibilityIdentifier(command)
        return item
    }

    @objc private func pick(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String { onCommand?(id) }
    }
}

/// The header of the grid's section, a flow-layout supplementary view (so it scrolls with the tiles and runs under the toolbar
/// like them): the header line (`IconGridHeaderBar`) and under it the section's title — "Folders and files". G1 adds "Groups" as a
/// section of its own before it, with the same view (`showsBar` only on the first section).
final class IconSectionHeaderView: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("icon-section-header")
    static let titleHeight: CGFloat = 22
    static var height: CGFloat { IconGridHeaderBar.height + titleHeight }

    let bar = IconGridHeaderBar()
    let label = NSTextField(labelWithString: "")
    var accessoriesAdded = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.setAccessibilityIdentifier("icon-grid.section-title")
        label.cell?.setAccessibilityIdentifier("icon-grid.section-title")
        bar.translatesAutoresizingMaskIntoConstraints = false
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(bar)
        addSubview(label)
        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: topAnchor),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: trailingAnchor),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 20),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -16),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// `nil` = no title (an empty folder has no section to name).
    func show(title: String?) {
        label.stringValue = title ?? ""
        label.isHidden = title == nil
    }

    /// Only the controls take a click; anywhere else on the header is the grid's empty space (a click there deselects, a drag
    /// starts the rubber band).
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        var view: NSView? = hit
        while let v = view, v !== self {
            if v is NSControl, !(v is NSTextField) { return hit }
            view = v.superview
        }
        return nil
    }

    /// What VoiceOver (and the test driver) finds in the header, in reading order.
    var accessibilityParts: [NSView] {
        var parts: [NSView] = bar.summaryLabel.isHidden ? [] : [bar.summaryLabel]
        parts.append(bar.sortButton)
        parts += bar.accessories
        if !label.isHidden { parts.append(label) }
        return parts
    }
}

/// The kind badge on a file tile ("PDF", "MD"…): white bold capitals on a small rounded rectangle in the kind's system colour.
final class KindBadgeView: NSView {
    private static let font = NSFont.systemFont(ofSize: 9, weight: .bold)
    private static let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
    private static var widths: [String: CGFloat] = [:]

    private(set) var text = ""
    private var tone = KindBadge.Tone.gray

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    func show(_ text: String, tone: KindBadge.Tone) {
        guard text != self.text || tone != self.tone else { return }
        self.text = text
        self.tone = tone
        needsDisplay = true
    }

    /// The badge's size for `text`.
    static func size(for text: String) -> NSSize {
        let width = widths[text] ?? {
            let w = ceil((text as NSString).size(withAttributes: attributes).width)
            widths[text] = w
            return w
        }()
        return NSSize(width: width + 10, height: 15)
    }

    static func color(_ tone: KindBadge.Tone) -> NSColor {
        switch tone {
        case .red: .systemRed
        case .green: .systemGreen
        case .gray: .systemGray
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .teal: .systemTeal
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty else { return }
        Self.color(tone).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 4, yRadius: 4).fill()
        let size = (text as NSString).size(withAttributes: Self.attributes)
        (text as NSString).draw(
            at: NSPoint(x: ((bounds.width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded()),
            withAttributes: Self.attributes)
    }
}
