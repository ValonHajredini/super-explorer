import AppKit
import SuperExplorerCore

/// The shells of one terminal pane (TM3): the pane's split tree drawn with **stock `NSSplitView`s with thin dividers**, as SP1's
/// `SplitGridView` draws the panes — one shell is just its container; every split is a split view of two halves, each a shell or
/// another split view. The system draws the hairline, the resize cursor and the drag; `DividerSplitView` (SP1's) tells a drag from a
/// window resize and a double-click on a divider.
///
/// **The tab owns the positions, not the split views**: every layout puts each divider back at the share the pane's tree says
/// (`place`), and a drag, a double-click or VoiceOver writes the new share back when it is done (`onShare` → the model → the session).
@MainActor
final class TerminalSplitHostView: NSView, NSSplitViewDelegate {
    /// A divider was dragged, double-clicked or set by accessibility: where (from the root) and the new share of its first half.
    var onShare: ((TerminalSplitPath, Double) -> Void)?

    private(set) var tree: TerminalSplitTree = .leaf(TerminalShellID())
    private var structure = ""
    private var containers: [TerminalShellID: TerminalShellContainer] = [:]
    private var splits: [TerminalSplitPath: DividerSplitView] = [:]
    private var paths: [ObjectIdentifier: TerminalSplitPath] = [:]
    private var root: NSView?
    /// Set while this class itself moves a divider (so the delegate does not take that for the user).
    private var applying = false
    private var dragged: DividerSplitView?
    /// The keyboard went into another shell of the pane (a click, a key of the menu, VoiceOver, Full Keyboard Access): that one is the
    /// pane's focused shell now.
    var onKeyboardMoved: ((TerminalShellID) -> Void)?
    private var focusObservation: NSKeyValueObservation?

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(false)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusObservation = nil
        guard let window else { return }
        // `firstResponder` is KVO-compliant and only ever changes on the main thread
        focusObservation = window.observe(\.firstResponder) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.keyboardMoved() }
        }
    }

    private func keyboardMoved() {
        // a window that is being put on screen picks a first key view on its own: that is AppKit, not the user — the focus a session
        // saved stays, and the pane's view gives it the keyboard
        guard window?.isVisible == true, let view = window?.firstResponder as? NSView, view.isDescendant(of: self),
            let id = shellID(containing: view)
        else { return }
        onKeyboardMoved?(id)
    }

    // MARK: structure

    /// Show `tree` with these screens. A shell that is no longer in it is let go; the dividers move when only a share changed.
    func apply(tree newTree: TerminalSplitTree, screens: [TerminalShellID: TerminalPaneView], focused: TerminalShellID, paneActive: Bool) {
        let leaves = newTree.leaves
        for id in containers.keys where !leaves.contains(id) { containers.removeValue(forKey: id)?.removeFromSuperview() }
        for id in leaves where containers[id] == nil {
            guard let screen = screens[id] else { continue }
            containers[id] = TerminalShellContainer(shellID: id, screen: screen)
        }
        let key = newTree.structure
        let rebuilt = key != structure || root == nil
        tree = newTree
        if rebuilt {
            structure = key
            rebuild()
        }
        let several = leaves.count > 1
        for (index, id) in leaves.enumerated() {
            containers[id]?.update(marked: several && id == focused, paneActive: paneActive)
            screens[id]?.setAccessibilityLabel(several ? String(localized: "Terminal \(index + 1) of \(leaves.count)") : String(localized: "Terminal"))
        }
        if !rebuilt, dragged == nil { applyShares() }
        needsLayout = true
    }

    private func rebuild() {
        // take the old structure apart (the containers stay: a shell keeps its screen and its process)
        for container in containers.values { container.removeFromSuperview() }
        root?.removeFromSuperview()
        root = nil
        splits = [:]
        paths = [:]
        let top = build(tree, path: [])
        top.frame = bounds
        top.autoresizingMask = [.width, .height]
        addSubview(top)
        root = top
    }

    private func build(_ node: TerminalSplitTree, path: TerminalSplitPath) -> NSView {
        switch node {
        case .leaf(let id):
            return containers[id] ?? NSView()
        case .split(let axis, _, let first, let second):
            let split = DividerSplitView()
            split.isVertical = axis == .columns
            split.dividerStyle = .thin
            split.delegate = self
            split.setAccessibilityElement(false)
            split.setAccessibilityIdentifier(split.isVertical ? "terminal.split.columns" : "terminal.split.rows")
            split.addArrangedSubview(build(first, path: path + [0]))
            split.addArrangedSubview(build(second, path: path + [1]))
            split.onDragBegan = { [weak self, weak split] in self?.dragged = split }
            split.onDragEnded = { [weak self, weak split] in if let self, let split { self.endDrag(of: split) } }
            split.onDoubleClick = { [weak self, weak split] in
                if let self, let split, let at = self.paths[ObjectIdentifier(split)] { self.onShare?(at, 0.5) }
            }
            split.onPositionSet = { [weak self, weak split] in
                if let self, let split { self.adopt(split) }
            }
            // a split has laid its two halves out: this is the moment to put its divider at the tree's share
            split.afterLayout = { [weak self, weak split] in
                guard let self, let split, self.dragged == nil else { return false }
                return self.place(split)
            }
            splits[path] = split
            paths[ObjectIdentifier(split)] = path
            return split
        }
    }

    // MARK: where the dividers sit

    /// Put every divider at the share the tree says (within what the minimum shell sizes allow).
    func applyShares() {
        guard dragged == nil else { return }
        for split in splits.values { place(split) }
    }

    private func node(at path: TerminalSplitPath) -> TerminalSplitTree? {
        var node = tree
        for step in path {
            guard case .split(_, _, let first, let second) = node else { return nil }
            node = step == 0 ? first : second
        }
        return node
    }

    /// The room each half of a split needs along its axis (`TerminalSplitTree.minimumSize`).
    private func minimums(of split: NSSplitView) -> (first: Double, second: Double) {
        guard let path = paths[ObjectIdentifier(split)], case .split(_, _, let first, let second)? = node(at: path) else { return (0, 0) }
        let a = first.minimumSize, b = second.minimumSize
        return split.isVertical ? (a.width, b.width) : (a.height, b.height)
    }

    private func available(of split: NSSplitView) -> Double {
        Double((split.isVertical ? split.bounds.width : split.bounds.height) - split.dividerThickness)
    }

    private func firstExtent(of split: NSSplitView) -> CGFloat {
        guard let first = split.arrangedSubviews.first else { return 0 }
        return split.isVertical ? first.frame.width : first.frame.height
    }

    /// Returns whether the divider moved.
    @discardableResult
    private func place(_ split: DividerSplitView) -> Bool {
        guard split.arrangedSubviews.count == 2, let path = paths[ObjectIdentifier(split)], let share = tree.share(at: path) else { return false }
        let room = available(of: split)
        guard room > 0 else { return false }
        let (a, b) = minimums(of: split)
        let wanted = TerminalSplitTree.clampedShare(share, available: room, firstMinimum: a, secondMinimum: b)
        let target = CGFloat(room * wanted).rounded()
        guard abs(firstExtent(of: split) - target) >= 1 else { return false }
        applying = true
        split.setPosition(target, ofDividerAt: 0)
        applying = false
        return true
    }

    /// The share of the first half a split shows now.
    private func share(of split: NSSplitView) -> Double {
        let room = available(of: split)
        guard room > 0 else { return 0.5 }
        let (a, b) = minimums(of: split)
        return TerminalSplitTree.clampedShare(Double(firstExtent(of: split)) / room, available: room, firstMinimum: a, secondMinimum: b)
    }

    private func endDrag(of split: DividerSplitView) {
        dragged = nil
        if let path = paths[ObjectIdentifier(split)] { onShare?(path, share(of: split)) }
        // the halves that were squeezed along while it was dragged go back to their own shares
        for other in splits.values { other.needsLayout = true }
    }

    /// A divider was put somewhere by neither a drag nor this class (VoiceOver sets the splitter's value): the tree takes it, or the
    /// next layout would put the divider back where it was.
    private func adopt(_ split: DividerSplitView) {
        guard !applying, dragged == nil, let path = paths[ObjectIdentifier(split)] else { return }
        onShare?(path, share(of: split))
    }

    // MARK: NSSplitViewDelegate

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposedMinimumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        proposedMinimumPosition + CGFloat(minimums(of: splitView).first)
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposedMaximumPosition: CGFloat, ofSubviewAt dividerIndex: Int) -> CGFloat {
        proposedMaximumPosition - CGFloat(minimums(of: splitView).second)
    }

    func splitView(_ splitView: NSSplitView, canCollapseSubview subview: NSView) -> Bool { false }

    /// A hairline is hard to grab: the pointer finds it from 3 points either side.
    func splitView(
        _ splitView: NSSplitView, effectiveRect proposedEffectiveRect: NSRect, forDrawnRect drawnRect: NSRect, ofDividerAt dividerIndex: Int
    ) -> NSRect {
        splitView.isVertical ? drawnRect.insetBy(dx: -3, dy: 0) : drawnRect.insetBy(dx: 0, dy: -3)
    }

    // MARK: asked by the view controller and the test driver

    /// The screen of the shell (the one whose container is `id`), when it is shown.
    func container(of id: TerminalShellID) -> TerminalShellContainer? { containers[id] }

    /// The size the shell has now (for "is there room to split it?").
    func size(of id: TerminalShellID) -> CGSize? {
        guard let container = containers[id], container.superview != nil else { return nil }
        return container.bounds.size
    }

    /// The shell the view `view` is in.
    func shellID(containing view: NSView) -> TerminalShellID? {
        var current: NSView? = view
        while let v = current {
            if let container = v as? TerminalShellContainer { return container.shellID }
            current = v.superview
        }
        return nil
    }

    /// Each shell's frame in window coordinates, from the top-left of the window's content.
    func shellFrames() -> [TerminalShellID: NSRect] {
        var out: [TerminalShellID: NSRect] = [:]
        for (id, container) in containers where container.superview != nil {
            let r = container.convert(container.bounds, to: nil)
            out[id] = NSRect(x: r.minX, y: (window?.contentView?.bounds.height ?? 0) - r.maxY, width: r.width, height: r.height)
        }
        return out
    }

    func dividerReport() -> [[String: Any]] {
        var out: [[String: Any]] = []
        for (path, split) in splits.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) {
            guard split.arrangedSubviews.count == 2 else { continue }
            let first = split.arrangedSubviews[0].frame, second = split.arrangedSubviews[1].frame
            let line =
                split.isVertical
                ? NSRect(x: first.maxX, y: first.minY, width: second.minX - first.maxX, height: first.height)
                : NSRect(x: first.minX, y: first.maxY, width: first.width, height: second.minY - first.maxY)
            let onScreen = split.convert(line, to: nil)
            out.append([
                "path": path.map(String.init).joined(separator: "."),
                "axis": split.isVertical ? "columns" : "rows",
                "share": tree.share(at: path) ?? 0.5,
                "shown": share(of: split),
                "x": onScreen.midX, "yFromTop": (window.map { $0.contentView?.bounds.height ?? 0 } ?? 0) - onScreen.midY,
            ])
        }
        return out
    }
}

// MARK: one shell inside the pane

/// A shell's screen with the mark that says it is the pane's focused shell: a frame in the system's focus-ring colour, drawn only
/// while the pane holds several shells. It takes no clicks.
final class TerminalShellContainer: NSView {
    let shellID: TerminalShellID
    private let marker = TerminalShellMarker()

    init(shellID: TerminalShellID, screen: TerminalPaneView) {
        self.shellID = shellID
        super.init(frame: .zero)
        setAccessibilityElement(false)
        screen.removeFromSuperview()
        screen.translatesAutoresizingMaskIntoConstraints = false
        addSubview(screen)
        marker.translatesAutoresizingMaskIntoConstraints = false
        addSubview(marker)
        NSLayoutConstraint.activate([
            screen.topAnchor.constraint(equalTo: topAnchor, constant: 4),
            screen.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            screen.trailingAnchor.constraint(equalTo: trailingAnchor),
            screen.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -2),
            marker.topAnchor.constraint(equalTo: topAnchor),
            marker.leadingAnchor.constraint(equalTo: leadingAnchor),
            marker.trailingAnchor.constraint(equalTo: trailingAnchor),
            marker.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func update(marked: Bool, paneActive: Bool) {
        marker.isHidden = !marked
        marker.paneActive = paneActive
    }

    var isMarked: Bool { !marker.isHidden }
    var markColor: String { marker.colorName }
}

/// The frame of the focused shell, in the colour of the system's own focus ring (`keyboardFocusIndicatorColor`); a quiet grey while
/// the pane or the window is not the one the user is in. System colours only, re-read when the accent colour or Increase Contrast
/// changes.
final class TerminalShellMarker: NSView {
    var paneActive = true { didSet { if paneActive != oldValue { needsDisplay = true } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.borderWidth = 2
        setAccessibilityElement(false)
        setAccessibilityIdentifier("terminal.shell-mark")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private var colour: (name: String, color: NSColor) {
        guard paneActive else { return ("inactive", .tertiaryLabelColor) }
        return ActivePaneMarker.color(windowIsKey: window?.isKeyWindow ?? false)
    }

    /// Which colour the frame has now: `focus`, `accent` (Increase Contrast) or `inactive` (the test driver).
    var colorName: String { colour.name }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let color = colour.color
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.borderColor = color.cgColor }
    }

    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        guard let window else { return }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            center.addObserver(self, selector: #selector(looksChanged), name: name, object: window)
        }
        center.addObserver(self, selector: #selector(looksChanged), name: NSColor.systemColorsDidChangeNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(looksChanged), name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        needsDisplay = true
    }

    @objc private func looksChanged() { needsDisplay = true }
}
