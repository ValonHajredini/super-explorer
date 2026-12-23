import AppKit

/// What the address bar's toolbar item holds: the bar, and the empty gap in front of it that brings its left edge under the first
/// tab's (TB3) — the sidebar's right edge, TB2 — so the two rows of the title bar line up.
///
/// The gap follows `TabStripView.leadingWidth` live (a divider drag, ⌃⌘S and its slide, a window resize). Where the toolbar's own
/// buttons already reach further than that (the sidebar hidden, or very narrow) the gap is 0 and the tabs start where the bar does.
///
/// Since TB5 the sidebar button in front of the bar takes that room (`SidebarToggleItemView`), so the gap here is only what is left
/// when the button cannot: taken off the toolbar, or moved elsewhere by the user.
///
/// The gap has to be inside the bar's own item: the toolbar gives every item at least 36 pt (measured), more than the 25 a sidebar of
/// default width leaves, so an empty item in front cannot do it. And the capsule the system draws covers an item's whole view
/// (its alignment rect), gap included — so the item is unbordered and the bar sits in a capsule of the same system glass here
/// (`NSGlassEffectView`, what the toolbar puts round its other items). macOS 15 draws no capsule: the bar alone, as before.
final class AddressBarItemView: NSView {
    let bar: PathBarView
    private var gap: NSLayoutConstraint?
    /// The room the toolbar keeps on either side of a capsule of its own (measured), so the bar stands as far from its neighbours.
    static let capsuleMargin: CGFloat = if #available(macOS 26, *) { 4 } else { 0 }

    init(bar: PathBarView) {
        self.bar = bar
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: PathBarView.height))
        var surface: NSView = bar
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = PathBarView.height / 2
            glass.contentView = bar
            surface = glass
        }
        setContentHuggingPriority(.init(1), for: .horizontal)
        surface.setContentHuggingPriority(.init(1), for: .horizontal)
        surface.translatesAutoresizingMaskIntoConstraints = false
        bar.translatesAutoresizingMaskIntoConstraints = false
        addSubview(surface)
        let gap = surface.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.capsuleMargin)
        self.gap = gap
        var constraints = [
            gap, surface.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.capsuleMargin), surface.topAnchor.constraint(equalTo: topAnchor),
            surface.bottomAnchor.constraint(equalTo: bottomAnchor),
        ]
        if surface !== bar {
            constraints += [
                bar.leadingAnchor.constraint(equalTo: surface.leadingAnchor), bar.trailingAnchor.constraint(equalTo: surface.trailingAnchor),
                bar.topAnchor.constraint(equalTo: surface.topAnchor), bar.bottomAnchor.constraint(equalTo: surface.bottomAnchor),
            ]
        }
        NSLayoutConstraint.activate(constraints)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// The furthest left the bar can start, in window coordinates: without the gap here and the one before the sidebar button (TB5).
    var earliestStart: CGFloat {
        convert(NSPoint(x: Self.capsuleMargin, y: 0), to: nil).x - (window.flatMap(SidebarToggleItemView.find(in:))?.push ?? 0)
    }

    static func find(in window: NSWindow) -> AddressBarItemView? {
        window.toolbar?.items.lazy.compactMap { $0.view as? AddressBarItemView }.first
    }

    /// The gap is the title bar's: a press there drags the window.
    override var mouseDownCanMoveWindow: Bool { true }

    var gapWidth: CGFloat { gap?.constant ?? 0 }

    /// Whatever moves or resizes the item (a toolbar that lays out again, items that fold away) may move the bar off the tabs' edge.
    override func layout() {
        super.layout()
        (window?.windowController as? BrowserWindowController)?.tabStrip?.alignAddressBar()
    }

    /// Bring the bar's left edge to where the first tab starts. Answers whether it changed the gap (the toolbar then lays out again).
    func align(to strip: TabStripView) -> Bool {
        guard let gap, window != nil, strip.window === window, !isHiddenOrHasHiddenAncestor, bounds.width > 0 else { return false }
        let target = strip.convert(NSPoint(x: strip.leadingWidth, y: 0), to: nil).x - convert(bounds, to: nil).minX
        // never so much that the bar gets less than its least width: the toolbar would push other items out for an empty gap
        let wanted = max(Self.capsuleMargin, min(target, bounds.width - Self.capsuleMargin - PathBarView.minimumWidth)).rounded()
        guard abs(wanted - gap.constant) >= 1 else { return false }
        gap.constant = wanted
        return true
    }

    /// What the test driver reports: the gap, and where the glass capsule the user sees begins (macOS 26+).
    var report: [String: Any] {
        var report: [String: Any] = ["gap": gapWidth, "earliestX": earliestStart]
        if #available(macOS 26, *), let glass = subviews.first as? NSGlassEffectView {
            report["glassX"] = glass.convert(glass.bounds, to: nil).minX
        }
        // a capsule of the system's own round the whole item would show the gap as part of the bar
        var view = superview
        while let current = view {
            if #available(macOS 26, *), current is NSGlassEffectView { report["systemCapsule"] = true }
            view = current.superview
        }
        return report
    }
}
