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
    /// The keyboard went into another pane without a click or a pane key (Full Keyboard Access' Tab, a feature that focuses a view):
    /// that pane is the one the user is in now.
    var onKeyboardMoved: ((PaneID) -> Void)?
    /// Nobody has the keyboard any more (the view that had it left the window, or a field ended and AppKit found no next one), and nobody
    /// took it since: the active pane gets it, or the keys would do nothing until a click (X28).
    var onKeyboardLost: (() -> Void)?
    private var focusObservation: NSKeyValueObservation?
    /// How often the window's keyboard went from one view to another (the test driver: it must not while nobody touches the app).
    private(set) var keyboardMoves = 0
    /// How often nobody had it and the active pane got it back.
    private(set) var keyboardRescues = 0
    private var looksForKeyboard = false

    private(set) var shape = SplitShape(layout: .single, panes: [])
    private(set) var sizes = SplitSizes.equal
    /// What each pane needs at the least (SP1's 240 × 160 pt; more for a terminal that holds many shells, TM3).
    private var paneMinimums: [PaneID: (width: Double, height: Double)] = [:]
    /// How often `apply` asked for a layout (the test driver reads it).
    private(set) var layoutPasses = 0
    private var containers: [PaneID: SplitPaneContainer] = [:]
    private var root: NSView?
    private var rowSplit: DividerSplitView?
    private var columnSplits: [DividerSplitView] = []
    /// Set while this class itself moves a divider (so the delegate does not take that for the user).
    private var applying = false
    private var dragged: DividerSplitView?

    /// The thickness of a `.thin` divider.
    static let dividerThickness: CGFloat = 1

    /// Laid out against the grid's safe area and never seen: when the safe area changes with no change of the grid's own frame (the
    /// preview pane opens or closes over the panes, the sidebar is shown) Auto Layout moves this view, and so lays the grid out.
    private let safeAreaProbe = NSView()
    private var placedForInsets = NSEdgeInsetsZero

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
        safeAreaProbe.isHidden = true
        safeAreaProbe.translatesAutoresizingMaskIntoConstraints = false
        addSubview(safeAreaProbe)
        let guide = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            safeAreaProbe.topAnchor.constraint(equalTo: guide.topAnchor),
            safeAreaProbe.leadingAnchor.constraint(equalTo: guide.leadingAnchor),
            safeAreaProbe.trailingAnchor.constraint(equalTo: guide.trailingAnchor),
            safeAreaProbe.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: structure

    /// Show these panes in this shape (a pane that is no longer in it is let go, a new one is wrapped).
    func apply(
        shape newShape: SplitShape, sizes newSizes: SplitSizes, views: [PaneID: NSView], active: PaneID?,
        minimums newMinimums: [PaneID: (width: Double, height: Double)] = [:]
    ) {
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
            // A terminal beside the files closed by itself (its shell ended) while a file's name was being typed: that goes on (X28). When the
            // user arranges the panes, the name was kept before they came here (`SplitActions.finishEditing`).
            let renaming = InlineRename.suspend(in: self)
            shape = newShape
            rebuild()
            if let renaming { InlineRename.resume(renaming) }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                // more panes than the window has room for: it grows once they are laid out
                if grew { ensureRoom() }
                if keyboardWasHere, !InlineRename.isEditing(in: self) { onRearranged?() }
            }
        }
        // a terminal that was split needs more room than a list: the dividers and the window's minimum follow
        let roomChanged = newMinimums.count != paneMinimums.count
            || newMinimums.contains { id, size in paneMinimums[id].map { $0.width != size.width || $0.height != size.height } ?? true }
        paneMinimums = newMinimums
        let resized = dragged == nil && sizes != newSizes
        if dragged == nil { sizes = newSizes }
        let marked = newShape.ids.count > 1
        for (id, container) in containers { container.setActive(id == active, marked: marked) }
        // the caller runs on every change of the tab, a selection included: a layout of the grid for each of those doubled
        // what a click costs in a folder of 100,000 items
        guard structureChanged || resized || roomChanged else { return }
        layoutPasses += 1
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
        split.onPositionSet = { [weak self, weak split] in
            if let self, let split { self.adopt(split) }
        }
        // a split has laid its two panes out: this is the moment to put its divider at the tab's share
        split.afterLayout = { [weak self, weak split] in
            guard let self, let split, self.dragged == nil else { return false }
            return self.place(split, share: vertical ? self.sizes.col : self.sizes.row)
        }
        return split
    }

    // MARK: where the dividers sit

    override func layout() {
        super.layout()
        // The shares are shares of the safe area. A split view only lays out (and so puts its divider back, `afterLayout`) when its
        // own frame changes — not when something slides over the panes or away: the preview pane (P1) opening, closing or changing
        // its width, the sidebar. The grid is laid out then (`safeAreaProbe`), before its split views in the same pass.
        let insets = safeAreaInsets
        if !NSEdgeInsetsEqual(insets, placedForInsets) {
            placedForInsets = insets
            applyShares()
        }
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
        guard needsRoom, !growScheduled, let window, window.isVisible, !window.inLiveResize,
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
        focusObservation = nil
        guard let window else { return }
        NotificationCenter.default.addObserver(
            self, selector: #selector(windowShowedOrHid), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        // `firstResponder` is KVO-compliant and only ever changes on the main thread
        focusObservation = window.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated {
                self?.keyboardMoves += 1
                self?.keyboardMoved()
            }
        }
    }

    @objc private func windowShowedOrHid() { needsLayout = true }

    /// The pane the keyboard is in (a view of it, a field being edited in it), if it is in one.
    var keyboardPane: PaneID? {
        guard let view = window?.firstResponder as? NSView, view.isDescendant(of: self) else { return nil }
        return paneID(containing: view)
    }

    /// The window itself is the first responder: nobody has the keyboard. Whoever ended a field mostly hands it on in the same breath (the
    /// search field, a rename, a new arrangement of the panes), so look again a moment later.
    private func keyboardMayBeLost() {
        guard let window, window.firstResponder === window, !looksForKeyboard else { return }
        looksForKeyboard = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            guard let self else { return }
            looksForKeyboard = false
            guard let window = self.window, window.isVisible, window.firstResponder === window else { return }
            keyboardRescues += 1
            onKeyboardLost?()
        }
    }

    private func keyboardMoved() {
        keyboardMayBeLost()
        // a window that is being put on screen picks a first key view on its own (the first pane's list): that is AppKit, not the
        // user — the active pane a session saved stays, and `present` gives it the keyboard
        guard shape.ids.count > 1, window?.isVisible == true, let id = keyboardPane else { return }
        onKeyboardMoved?(id)
    }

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

    /// Returns whether the divider moved.
    @discardableResult
    private func place(_ split: DividerSplitView, share: Double) -> Bool {
        guard split.arrangedSubviews.count == 2 else { return false }
        let (lead, available) = extent(of: split)
        guard available > 0 else { return false }
        let (first, second) = minimums(of: split)
        let wanted = SplitRatio.clamp(share, available: available, first: first, second: second)
        let target = lead + CGFloat(available * wanted).rounded()
        guard abs(firstExtent(of: split) - target) >= 1 else { return false }
        applying = true
        split.setPosition(target, ofDividerAt: 0)
        applying = false
        return true
    }

    private func firstExtent(of split: NSSplitView) -> CGFloat {
        guard let first = split.arrangedSubviews.first else { return 0 }
        return split.isVertical ? first.frame.width : first.frame.height
    }

    private func paneMinimum(_ id: PaneID) -> (width: Double, height: Double) {
        paneMinimums[id] ?? (SplitMetrics.minPaneWidth, SplitMetrics.minPaneHeight)
    }

    /// What each side of a split needs along its axis: the panes on it keep what they need.
    func minimums(vertical: Bool) -> (first: Double, second: Double) {
        SplitMetrics.sides(of: shape, vertical: vertical, pane: paneMinimum)
    }

    private func minimums(of split: NSSplitView) -> (first: Double, second: Double) { minimums(vertical: split.isVertical) }

    /// The share of the first pane a split shows now.
    private func share(of split: NSSplitView) -> Double {
        let (lead, available) = extent(of: split)
        guard available > 0 else { return 0.5 }
        let (first, second) = minimums(of: split)
        return SplitRatio.clamp(Double(firstExtent(of: split) - lead) / available, available: available, first: first, second: second)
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

    /// A divider was put somewhere by neither a drag nor this class: VoiceOver sets the splitter's value. The tab takes it, as it
    /// takes a drag — or the next layout would put the divider back where it was.
    private func adopt(_ split: DividerSplitView) {
        guard !applying, dragged == nil else { return }
        var next = sizes
        if split.isVertical { next.col = round4(share(of: split)) } else { next.row = round4(share(of: split)) }
        change(to: next)
    }

    private func round4(_ x: Double) -> Double { (x * 10_000).rounded() / 10_000 }

    // MARK: NSSplitViewDelegate

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let insets = splitView.safeAreaInsets
        return proposedMinimumPosition + (splitView.isVertical ? insets.left : insets.top) + CGFloat(minimums(of: splitView).first)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        let insets = splitView.safeAreaInsets
        return proposedMaximumPosition - (splitView.isVertical ? insets.right : insets.bottom) - CGFloat(minimums(of: splitView).second)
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
    /// Several panes, or one that needs more than the standard minimum (a terminal with many shells): the window's minimum follows.
    private var needsRoom: Bool {
        shape.ids.count > 1
            || shape.ids.contains { paneMinimum($0).width > SplitMetrics.minPaneWidth || paneMinimum($0).height > SplitMetrics.minPaneHeight }
    }

    func updateWindowMinimum() {
        guard let window else { return }
        let base = Metrics.windowMinSize
        let wanted = windowMinimum(window: window)
        let minimum = NSSize(width: max(base.width, wanted.width), height: max(base.height, wanted.height))
        if window.minSize != minimum { window.minSize = minimum }
    }

    private func windowMinimum(window: NSWindow) -> NSSize {
        guard needsRoom else { return .zero }
        let grid = SplitMetrics.minimumSize(of: shape, dividerThickness: Double(Self.dividerThickness), pane: paneMinimum)
        let insets = safeAreaInsets
        // What lies over the panes' trailing edge is an inspector (the preview pane, P1), and an inspector makes room for the panes —
        // it gets narrower and then steps aside (`PreviewPaneViewController.contentMinimum`) — so it is not part of what the window
        // needs: counted in, a wide preview pane would keep a split window from being made narrow at all.
        let usable = NSSize(width: bounds.width - insets.left, height: bounds.height - insets.top - insets.bottom)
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

    /// Moves the column divider the way VoiceOver does: by setting the value of the system's splitter element.
    func e2eMoveDividerByAccessibility(by delta: Double) {
        let splitter = columnSplits.first?.accessibilityChildren()?.compactMap { $0 as? NSObject }
            .first { $0.value(forKey: "accessibilityRole") as? String == NSAccessibility.Role.splitter.rawValue }
        guard let splitter, let value = splitter.value(forKey: "accessibilityValue") as? NSNumber else { return }
        splitter.setValue(NSNumber(value: value.doubleValue + delta), forKey: "accessibilityValue")
    }

    var activeMarkVisible: Bool { containers.values.contains { $0.isMarked } }

    func dividerReport() -> [[String: Any]] {
        var out: [[String: Any]] = []
        for split in columnSplits + (rowSplit.map { [$0] } ?? []) {
            guard split.arrangedSubviews.count == 2 else { continue }
            let first = split.arrangedSubviews[0].frame, second = split.arrangedSubviews[1].frame
            let line = split.isVertical ? NSRect(x: first.maxX, y: first.minY, width: second.minX - first.maxX, height: first.height)
                : NSRect(x: first.minX, y: first.maxY, width: first.width, height: second.minY - first.maxY)
            let onScreen = split.convert(line, to: nil)
            // where the split view draws the divider's line (a layer of its own): 0 = in the gap between the two panes, where it belongs
            let drawn = (split.layer?.sublayers ?? []).first { $0.delegate === split && $0 !== split.layer }?.frame
            let lineOffset: Any = drawn.map { Double(split.isVertical ? abs($0.minX - first.maxX) : abs($0.minY - first.maxY)) } ?? NSNull()
            out.append([
                "axis": split.isVertical ? "column" : "row",
                "share": share(of: split),
                "lineOffset": lineOffset,
                "x": onScreen.midX, "yFromTop": (window.map { $0.contentView?.bounds.height ?? 0 } ?? 0) - onScreen.midY,
            ])
        }
        return out
    }

    /// Every pane gets a right safe-area inset far wider than itself, or loses it again (e2e only: `split.e2e-impossible-insets`).
    func e2eToggleImpossibleInsets() {
        for container in containers.values {
            let on = container.additionalSafeAreaInsets.right == 0
            container.additionalSafeAreaInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: on ? 4000 : 0)
        }
    }

    /// Each pane's frame in window coordinates (from the top left); `visible`: only the part the toolbar, the sidebar and the bars leave.
    func containerFrames(visible: Bool = false) -> [PaneID: NSRect] {
        var out: [PaneID: NSRect] = [:]
        for (id, container) in containers {
            let r = container.convert(visible ? container.safeAreaRect : container.bounds, to: nil)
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
    /// `setPosition` was called: by the grid itself, or by accessibility.
    var onPositionSet: (() -> Void)?
    /// Called when the split has laid its panes out; answers whether it moved the divider.
    var afterLayout: (() -> Bool)?

    override func layout() {
        super.layout()
        // The split view keeps the line it draws for a divider (a layer of its own) where ITS layout put the divider — after a
        // window resize, the proportional place. Moved from here, the panes go to the tab's share but that line would stay behind,
        // straight through a pane (the panes are see-through): lay out once more, so the line follows the panes.
        if afterLayout?() == true { super.layout() }
    }

    override func setPosition(_ position: CGFloat, ofDividerAt dividerIndex: Int) {
        super.setPosition(position, ofDividerAt: dividerIndex)
        onPositionSet?()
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

/// A pane's view with the mark that says it is the active one: a frame in the system's focus-ring colour inside the pane's visible
/// area (below the toolbar, above the bars — its safe area), drawn only while the tab is split. It takes no clicks.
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

/// The frame of the active pane, in the colour of the system's own focus ring (`keyboardFocusIndicatorColor`: the user's accent,
/// half transparent) — the pane "has the focus" the way a focused list does with Full Keyboard Access. With Increase Contrast it is
/// the full accent colour; while the window is not the key one, a quiet grey.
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

    /// The colour the frame has now (the test driver reads which of the three it is).
    static func color(windowIsKey: Bool) -> (name: String, color: NSColor) {
        // an e2e app is never the active one, and still shows the frame as a key window does
        guard windowIsKey || AppServices.shared.environment.isE2E else { return ("inactive", .tertiaryLabelColor) }
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast { return ("accent", .controlAccentColor) }
        return ("focus", .keyboardFocusIndicatorColor)
    }

    override func updateLayer() {
        let color = Self.color(windowIsKey: window?.isKeyWindow ?? false).color
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.borderColor = color.cgColor }
    }

    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.removeObserver(self, name: name, object: nil)
        }
        center.removeObserver(self, name: NSColor.systemColorsDidChangeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.addObserver(self, selector: #selector(looksChanged), name: name, object: window)
        }
        // the accent colour or Increase Contrast was changed in System Settings
        center.addObserver(self, selector: #selector(looksChanged), name: NSColor.systemColorsDidChangeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(looksChanged), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        needsDisplay = true
    }

    @objc private func looksChanged() { needsDisplay = true }
}
