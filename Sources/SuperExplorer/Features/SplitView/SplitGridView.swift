import AppKit
import SuperExplorerCore

/// The grid the panes of a split tab sit in (SP1): stock `NSSplitView`s — one pane is just its container; two side by side are a
/// vertical-divider split; two stacked a horizontal-divider split; four (or three: two on top, one spanning the bottom) are an outer
/// split of rows whose rows are inner splits. So the dividers are the system's: a thin hairline, the resize cursor, drag, and the
/// delegate's minimums. `PaneAreaViewController` owns the pane view controllers and hands their views here with the tab's shape,
/// divider sizes and active pane.
///
/// The dividers' positions are the TAB's (`TabState.split`: the share of the first column and of the first row), not the split
/// views': whatever changes the structure or the size of the grid puts every divider back at its share (`applyShares`), and a drag
/// writes the new share back (`onUserResize`, once, when the mouse goes up). In a grid the vertical divider is ONE line through both
/// rows, so the two inner splits follow each other while one is dragged.
@MainActor
final class SplitGridView: NSView, NSSplitViewDelegate {
    /// A divider was dragged, double-clicked or moved by a key: the new shares, to be kept with the tab.
    var onUserResize: ((SplitSizes) -> Void)?
    /// The panes were put into a new arrangement while the keyboard was in them (or nowhere): AppKit dropped the focus with the
    /// views that moved, so whoever owns the active pane gives it back.
    var onRearranged: (() -> Void)?

    private(set) var shape = SplitShape(layout: .single, panes: [])
    private(set) var sizes = SplitSizes.equal
    private var containers: [PaneID: SplitPaneContainer] = [:]
    private var root: NSView?
    private var rowSplit: DividerSplitView?
    private var columnSplits: [DividerSplitView] = []
    /// Set while this class itself moves a divider (so the delegate does not take that for the user).
    private var applying = false
    private var dragged: DividerSplitView?

    /// The thickness of a `.thin` divider.
    static let dividerThickness: CGFloat = 1

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: structure

    /// Show these panes in this shape (a pane that is no longer in it is let go, a new one is wrapped).
    func apply(shape newShape: SplitShape, sizes newSizes: SplitSizes, views: [PaneID: NSView], active: PaneID?) {
        for id in containers.keys where !newShape.ids.contains(id) {
            containers.removeValue(forKey: id)?.removeFromSuperview()
        }
        for id in newShape.ids where containers[id] == nil {
            guard let view = views[id] else { continue }
            containers[id] = SplitPaneContainer(paneID: id, content: view)
        }
        let structureChanged = newShape != shape || root == nil
        if structureChanged {
            let grew = newShape.ids.count > shape.ids.count && !shape.ids.isEmpty
            let keyboardWasHere = (window?.firstResponder as? NSView).map { $0.isDescendant(of: self) } ?? true
            shape = newShape
            rebuild()
            DispatchQueue.main.async { [weak self] in
                // more panes than the window has room for: it grows once they are laid out
                if grew { self?.ensureRoom() }
                if keyboardWasHere { self?.onRearranged?() }
            }
        }
        if dragged == nil { sizes = newSizes }
        let marked = newShape.ids.count > 1
        for (id, container) in containers { container.setActive(id == active, marked: marked) }
        needsLayout = true
    }

    private func rebuild() {
        // take the old structure apart (the containers stay: their panes keep their place in the responder chain's memory)
        for container in containers.values { container.removeFromSuperview() }
        root?.removeFromSuperview()
        root = nil
        rowSplit = nil
        columnSplits = []
        let rows = shape.rows
        guard !rows.isEmpty else { return }

        func rowView(_ ids: [PaneID]) -> NSView? {
            let views = ids.compactMap { containers[$0] }
            if views.count == 1 { return views[0] }
            guard views.count == 2 else { return nil }
            let split = makeSplit(vertical: true)
            views.forEach { split.addArrangedSubview($0) }
            columnSplits.append(split)
            return split
        }

        let top: NSView?
        if rows.count == 1 {
            top = rowView(rows[0])
        } else {
            let outer = makeSplit(vertical: false)
            for row in rows { if let v = rowView(row) { outer.addArrangedSubview(v) } }
            rowSplit = outer
            top = outer
        }
        guard let top else { return }
        top.frame = bounds
        top.autoresizingMask = [.width, .height]
        addSubview(top)
        root = top
    }

    private func makeSplit(vertical: Bool) -> DividerSplitView {
        let split = DividerSplitView()
        split.isVertical = vertical
        split.dividerStyle = .thin
        split.delegate = self
        split.setAccessibilityElement(false)
        split.setAccessibilityIdentifier(vertical ? "split.columns" : "split.rows")
        split.onDragBegan = { [weak self, weak split] in self?.dragged = split }
        split.onDragEnded = { [weak self] in self?.endDrag() }
        split.onDoubleClick = { [weak self] in self?.equalize(vertical: vertical) }
        // a split has laid its two panes out: this is the moment to put its divider at the tab's share
        split.afterLayout = { [weak self, weak split] in
            guard let self, let split, self.dragged == nil else { return }
            self.place(split, share: vertical ? self.sizes.col : self.sizes.row)
        }
        return split
    }

    // MARK: where the dividers sit

    override func layout() {
        super.layout()
        updateWindowMinimum()
        growIfTooSmall()
    }

    private var growScheduled = false
    /// The minimum the window was last grown for (one try per minimum: a screen too small for it must not make a loop).
    private var grownFor: NSSize?

    /// A window that shows a split tab and is smaller than its panes need grows to the minimum: `NSWindow.minSize` only stops the
    /// user's own drag, so a tab that was split and then came forward in a window made small behind another tab, a frame set by
    /// code or a restored one would otherwise show panes under their minimum. Never during a live resize or in full screen.
    private func growIfTooSmall() {
        guard shape.ids.count > 1, !growScheduled, let window, window.isVisible, !window.inLiveResize,
            !window.styleMask.contains(.fullScreen)
        else { return }
        let minimum = window.minSize
        guard window.frame.width < minimum.width - 0.5 || window.frame.height < minimum.height - 0.5 else {
            grownFor = nil
            return
        }
        guard grownFor != minimum else { return }
        grownFor = minimum
        growScheduled = true
        DispatchQueue.main.async { [weak self] in
            self?.growScheduled = false
            self?.ensureRoom()
        }
    }

    /// A tab's window is hidden while another tab of its window shows; when it comes forward its panes are measured again.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        guard let window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowShowedOrHid), name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }

    @objc private func windowShowedOrHid() { needsLayout = true }

    /// Put every divider at the share the tab remembers (within what the minimum pane sizes allow).
    func applyShares() {
        guard dragged == nil else { return }
        for split in columnSplits { place(split, share: sizes.col) }
        if let rowSplit { place(rowSplit, share: sizes.row) }
    }

    /// The part of a split the user can see along its axis: the content runs under the floating sidebar, the toolbar and the bottom bars
    /// (`lead` / `trail` are those insets), so a share is a share of what lies between them, never of the full width.
    private func extent(of split: NSSplitView) -> (lead: CGFloat, available: Double) {
        let insets = split.safeAreaInsets
        let (lead, trail) = split.isVertical ? (insets.left, insets.right) : (insets.top, insets.bottom)
        let total = split.isVertical ? split.bounds.width : split.bounds.height
        return (lead, Double(total - lead - trail - split.dividerThickness))
    }

    private func place(_ split: DividerSplitView, share: Double) {
        guard split.arrangedSubviews.count == 2 else { return }
        let (lead, available) = extent(of: split)
        guard available > 0 else { return }
        let wanted = SplitRatio.clamp(share, available: available, min: minimum(of: split))
        let target = lead + CGFloat(available * wanted).rounded()
        guard abs(firstExtent(of: split) - target) >= 1 else { return }
        applying = true
        split.setPosition(target, ofDividerAt: 0)
        applying = false
    }

    private func firstExtent(of split: NSSplitView) -> CGFloat {
        guard let first = split.arrangedSubviews.first else { return 0 }
        return split.isVertical ? first.frame.width : first.frame.height
    }

    private func minimum(of split: NSSplitView) -> Double {
        split.isVertical ? SplitMetrics.minPaneWidth : SplitMetrics.minPaneHeight
    }

    /// The share of the first pane a split shows now.
    private func share(of split: NSSplitView) -> Double {
        let (lead, available) = extent(of: split)
        guard available > 0 else { return 0.5 }
        return SplitRatio.clamp(Double(firstExtent(of: split) - lead) / available, available: available, min: minimum(of: split))
    }

    /// Double-click on a divider: its axis goes back to 50 / 50.
    private func equalize(vertical: Bool) {
        var next = sizes
        if vertical { next.col = 0.5 } else { next.row = 0.5 }
        change(to: next)
    }

    /// The shares to these (a key, the menu, a double-click) and keep them with the tab.
    func change(to next: SplitSizes) {
        guard next != sizes else { return }
        sizes = next
        applyShares()
        onUserResize?(next)
    }

    /// The pixels the dividers can move in, per axis (the keyboard steps and the menu ask).
    func available(vertical: Bool) -> Double {
        guard let split = vertical ? columnSplits.first : rowSplit else { return 0 }
        return extent(of: split).available
    }

    var hasColumnDivider: Bool { !columnSplits.isEmpty }
    var hasRowDivider: Bool { rowSplit != nil }

    private func endDrag() {
        var next = sizes
        for split in columnSplits where split === dragged { next.col = round4(share(of: split)) }
        if let rowSplit, rowSplit === dragged { next.row = round4(share(of: rowSplit)) }
        dragged = nil
        sizes = next
        applyShares()  // both halves of a grid's vertical divider end on the same pixel
        onUserResize?(next)
    }

    private func round4(_ x: Double) -> Double { (x * 10_000).rounded() / 10_000 }

    // MARK: NSSplitViewDelegate

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let insets = splitView.safeAreaInsets
        return proposedMinimumPosition + (splitView.isVertical ? insets.left : insets.top) + CGFloat(minimum(of: splitView))
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let insets = splitView.safeAreaInsets
        return proposedMaximumPosition - (splitView.isVertical ? insets.right : insets.bottom) - CGFloat(minimum(of: splitView))
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }

    /// A hairline is hard to grab: the pointer finds it from 3 points either side.
    func splitView(
        _ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int
    ) -> NSRect {
        splitView.isVertical ? drawnRect.insetBy(dx: -3, dy: 0) : drawnRect.insetBy(dx: 0, dy: -3)
    }

    /// A drag of a divider (and only that — `applying` is this class moving one, and a window resize never has a `dragged` split):
    /// in a grid the other row's vertical divider follows at once.
    func splitViewDidResizeSubviews(_ notification: Notification) {
        guard !applying, let split = notification.object as? DividerSplitView, split === dragged else { return }
        let share = share(of: split)
        if split.isVertical {
            sizes.col = round4(share)
            for other in columnSplits where other !== split { place(other, share: share) }
        } else {
            sizes.row = round4(share)
        }
    }

    // MARK: the window around the grid

    /// What the window needs so that every pane keeps its minimum width and height: the grid's own minimum plus whatever of the window
    /// is not grid (the sidebar, the toolbar, the bars). A window never gets a minimum below the app's own.
    func updateWindowMinimum() {
        guard let window else { return }
        let base = Metrics.windowMinSize
        let wanted = windowMinimum(window: window)
        let minimum = NSSize(width: max(base.width, wanted.width), height: max(base.height, wanted.height))
        if window.minSize != minimum { window.minSize = minimum }
    }

    private func windowMinimum(window: NSWindow) -> NSSize {
        guard shape.ids.count > 1 else { return .zero }
        let grid = SplitMetrics.minimumSize(of: shape, dividerThickness: Double(Self.dividerThickness))
        let insets = safeAreaInsets
        let usable = NSSize(
            width: bounds.width - insets.left - insets.right, height: bounds.height - insets.top - insets.bottom)
        let outside = NSSize(width: window.frame.width - usable.width, height: window.frame.height - usable.height)
        return NSSize(width: outside.width + CGFloat(grid.width), height: outside.height + CGFloat(grid.height))
    }

    /// After a layout with more panes: a window too small for them grows (to the right and down, back onto the screen), as the
    /// minimum size says it must.
    func ensureRoom() {
        guard let window else { return }
        layoutSubtreeIfNeeded()
        updateWindowMinimum()
        var frame = window.frame
        let min = window.minSize
        guard frame.width < min.width || frame.height < min.height else { return }
        let grownTop = frame.maxY
        frame.size.width = Swift.max(frame.width, min.width)
        frame.size.height = Swift.max(frame.height, min.height)
        frame.origin.y = grownTop - frame.height
        if let visible = (window.screen ?? NSScreen.main)?.visibleFrame {
            if frame.maxX > visible.maxX { frame.origin.x = Swift.max(visible.minX, visible.maxX - frame.width) }
            if frame.minY < visible.minY { frame.origin.y = visible.minY }
        }
        window.setFrame(frame, display: true, animate: false)
    }

    /// The pane whose container holds `view`.
    func paneID(containing view: NSView) -> PaneID? {
        var current: NSView? = view
        while let v = current {
            if let container = v as? SplitPaneContainer { return container.paneID }
            current = v.superview
        }
        return nil
    }

    // MARK: for the test driver

    var activeMarkVisible: Bool { containers.values.contains { $0.isMarked } }

    func dividerReport() -> [[String: Any]] {
        var out: [[String: Any]] = []
        for split in columnSplits + (rowSplit.map { [$0] } ?? []) {
            guard split.arrangedSubviews.count == 2 else { continue }
            let first = split.arrangedSubviews[0].frame, second = split.arrangedSubviews[1].frame
            let line = split.isVertical ? NSRect(x: first.maxX, y: first.minY, width: second.minX - first.maxX, height: first.height)
                : NSRect(x: first.minX, y: first.maxY, width: first.width, height: second.minY - first.maxY)
            let onScreen = split.convert(line, to: nil)
            out.append([
                "axis": split.isVertical ? "column" : "row",
                "share": share(of: split),
                "x": onScreen.midX, "yFromTop": (window.map { $0.contentView?.bounds.height ?? 0 } ?? 0) - onScreen.midY,
            ])
        }
        return out
    }

    func containerFrames() -> [PaneID: NSRect] {
        var out: [PaneID: NSRect] = [:]
        for (id, container) in containers {
            let r = container.convert(container.bounds, to: nil)
            out[id] = NSRect(x: r.minX, y: (window?.contentView?.bounds.height ?? 0) - r.maxY, width: r.width, height: r.height)
        }
        return out
    }
}

// MARK: a divider the grid can hear about

/// A stock split view that says when the mouse takes a divider (so a drag is told from a window resize) and when a divider is
/// double-clicked.
final class DividerSplitView: NSSplitView {
    var onDragBegan: (() -> Void)?
    var onDragEnded: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var afterLayout: (() -> Void)?

    override func layout() {
        super.layout()
        afterLayout?()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let onDivider = dividerIndex(at: point) != nil
        guard onDivider else { return super.mouseDown(with: event) }
        if event.clickCount >= 2 {
            onDoubleClick?()
            return
        }
        onDragBegan?()
        super.mouseDown(with: event)  // AppKit tracks the drag here, until the mouse goes up
        onDragEnded?()
    }

    private func dividerIndex(at point: NSPoint) -> Int? {
        let views = arrangedSubviews
        guard views.count > 1 else { return nil }
        for i in 0..<(views.count - 1) {
            let a = views[i].frame, b = views[i + 1].frame
            let line =
                isVertical
                ? NSRect(x: a.maxX - 3, y: 0, width: (b.minX - a.maxX) + 6, height: bounds.height)
                : NSRect(x: 0, y: a.maxY - 3, width: bounds.width, height: (b.minY - a.maxY) + 6)
            if line.contains(point) { return i }
        }
        return nil
    }
}

// MARK: one pane inside the grid

/// A pane's view with the mark that says it is the active one: an accent-coloured frame inside the pane's visible area (below the
/// toolbar, above the bars — its safe area), drawn only while the tab is split. It takes no clicks.
final class SplitPaneContainer: NSView {
    let paneID: PaneID
    private let marker = ActivePaneMarker()

    init(paneID: PaneID, content: NSView) {
        self.paneID = paneID
        super.init(frame: .zero)
        setAccessibilityElement(false)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        marker.translatesAutoresizingMaskIntoConstraints = false
        addSubview(marker)
        let guide = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor),
            content.leadingAnchor.constraint(equalTo: leadingAnchor),
            content.trailingAnchor.constraint(equalTo: trailingAnchor),
            content.bottomAnchor.constraint(equalTo: bottomAnchor),
            marker.topAnchor.constraint(equalTo: guide.topAnchor),
            marker.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            marker.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            marker.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func setActive(_ active: Bool, marked: Bool) {
        marker.isHidden = !(active && marked)
    }

    var isMarked: Bool { !marker.isHidden }
}

/// The accent frame of the active pane.
final class ActivePaneMarker: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.borderWidth = 2
        setAccessibilityElement(false)
        setAccessibilityIdentifier("split.active-mark")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func updateLayer() {
        // the system accent while the window is the active one (an e2e app never is, and still shows it), a quiet grey otherwise
        let active = (window?.isKeyWindow ?? false) || AppServices.shared.environment.isE2E
        let color: NSColor = active ? .controlAccentColor : .tertiaryLabelColor
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.borderColor = color.cgColor }
    }

    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.needsDisplay = true }
            }
        }
        needsDisplay = true
    }
}
