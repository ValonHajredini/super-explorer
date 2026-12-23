import AppKit

/// The sidebar button of the toolbar, right in front of the address bar (TB5): it stands at the sidebar's right edge, not behind the
/// Back / Forward / Up capsule, and follows that edge as the address bar does (TB3).
///
/// The room between the capsule and the button is an empty gap inside this item: the toolbar gives an item of its own at least 36 pt
/// and the system's `.toggleSidebar` item has no view a gap could go into. An item with a gap must be unbordered (the system's capsule
/// covers the whole item), so the button sits in a circle of the system's glass here, as the address bar does (macOS 26+).
final class SidebarToggleItemView: NSView {
    static let itemID = "sidebar.toggle"
    static let label = String(localized: "Toggle Sidebar")

    let button = NSButton()
    private var gap: NSLayoutConstraint?
    /// The room the toolbar keeps on either side of a capsule of its own (as in `AddressBarItemView`).
    private static let margin = AddressBarItemView.capsuleMargin

    override init(frame: NSRect) {
        super.init(frame: frame)
        button.image = NSImage(systemSymbolName: "sidebar.leading", accessibilityDescription: Self.label)
        button.imagePosition = .imageOnly
        button.toolTip = Self.label
        button.target = self
        button.action = #selector(toggle(_:))
        if #available(macOS 26, *) {
            button.isBordered = false
            button.controlSize = .extraLarge
            button.symbolConfiguration = .init(pointSize: 13, weight: .medium, scale: .large)
            button.contentTintColor = .labelColor
        } else {
            button.bezelStyle = .toolbar
            button.showsBorderOnlyWhileMouseInside = true
            button.controlSize = .large
        }
        for element in [button, button.cell] as [NSAccessibilityProtocol?] {
            element?.setAccessibilityLabel(Self.label)
            element?.setAccessibilityIdentifier("toolbar.\(Self.itemID)")
        }
        button.translatesAutoresizingMaskIntoConstraints = false
        var surface: NSView = button
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = ToolbarItems.buttonSize / 2
            glass.contentView = button
            glass.translatesAutoresizingMaskIntoConstraints = false
            surface = glass
        }
        addSubview(surface)
        let gap = surface.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.margin)
        self.gap = gap
        NSLayoutConstraint.activate([
            gap, surface.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.margin),
            button.widthAnchor.constraint(equalToConstant: ToolbarItems.buttonSize), button.heightAnchor.constraint(equalToConstant: ToolbarItems.buttonSize),
            surface.topAnchor.constraint(equalTo: topAnchor), surface.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        if surface !== button {
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: surface.leadingAnchor), button.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
                button.topAnchor.constraint(equalTo: surface.topAnchor), button.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            ])
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    static func makeToolbarItem() -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier(itemID))
        item.label = label
        item.paletteLabel = label
        let view = SidebarToggleItemView()
        item.view = view
        item.isBordered = false  // the button has its own glass: the item's would cover the gap
        let line = NSMenuItem(title: label, action: #selector(toggle(_:)), keyEquivalent: "")
        line.target = view
        item.menuFormRepresentation = line  // in the » menu of a narrow window
        return item
    }

    static func find(in window: NSWindow) -> SidebarToggleItemView? {
        window.toolbar?.items.lazy.compactMap { $0.view as? SidebarToggleItemView }.first
    }

    /// The gap is the title bar's: a press there drags the window.
    override var mouseDownCanMoveWindow: Bool { true }

    /// What View ▸ Hide / Show Sidebar does, for the window the button is in (the » menu's line has no view in a window: the key one).
    @objc private func toggle(_ sender: Any?) {
        ((window ?? NSApp.keyWindow)?.contentViewController as? NSSplitViewController)?.toggleSidebar(sender)
    }

    /// How far the button is pushed to the right.
    var push: CGFloat { (gap?.constant ?? Self.margin) - Self.margin }

    /// Where the button's circle is, in window coordinates from the top left (the test driver). Accessibility cannot say: the toolbar makes an
    /// item that holds one control a single element with the ITEM's frame, gap included.
    var report: [String: Any] {
        guard let window, let circle = subviews.first else { return [:] }
        let frame = circle.convert(circle.bounds, to: nil)
        return ["x": frame.minX, "y": window.frame.height - frame.maxY, "width": frame.width, "height": frame.height, "push": push]
    }

    override func layout() {
        super.layout()
        (window?.windowController as? BrowserWindowController)?.tabStrip?.alignAddressBar()
    }

    /// Is the address bar the next thing after the button? Not when the bar is hidden or the user arranged the toolbar otherwise: the
    /// button then stays where the toolbar puts it. (Navigational items are drawn first wherever they are in the list.)
    private func addressBar(in window: NSWindow) -> AddressBarItemView? {
        let items = (window.toolbar?.items ?? []).filter { !$0.isNavigational && !$0.isHidden }
        guard let index = items.firstIndex(where: { $0.view === self }), index + 1 < items.count else { return nil }
        return items[index + 1].view as? AddressBarItemView
    }

    /// Bring the button to just before the place the address bar starts at. Answers whether it moved (the toolbar then lays out again).
    func align(to strip: TabStripView) -> Bool {
        guard let gap, let window, strip.window === window, !isHiddenOrHasHiddenAncestor, bounds.width > 0 else { return false }
        var wanted: CGFloat = 0
        if let bar = addressBar(in: window), bar.window === window, bar.bounds.width > 0 {
            let end = strip.convert(NSPoint(x: strip.leadingWidth, y: 0), to: nil).x - Self.margin
            // never so much that the bar gets less than its least width
            let spare = max(0, bar.bounds.width - 2 * Self.margin - PathBarView.minimumWidth)
            wanted = max(0, min(push + end - convert(bounds, to: nil).maxX, push + spare)).rounded()
        }
        guard abs(wanted - push) >= 1 else { return false }
        gap.constant = Self.margin + wanted
        return true
    }
}
