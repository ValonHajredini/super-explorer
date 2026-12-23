import AppKit
import SuperExplorerCore

/// The tab strip of the title bar (TB1): browser-style tabs beside the traffic lights, above the toolbar — the folder's icon and
/// name, the showing tab a card that runs into the toolbar, "+" after the last one.
///
/// It only DRAWS tabs. They are still the system's native window tabs (`NSWindowTabGroup`, one window controller each), so ⌘T,
/// Merge All Windows, Move Tab to New Window, tab overview and the session work as before; AppKit's own bar is kept hidden
/// (`BrowserWindow+TabStrip.swift`). Every window of a group has a strip of its own that lists the whole group.
final class TabStripView: NSView {
    /// The height of the title bar's own row in the `.expanded` toolbar style.
    static let height: CGFloat = 32
    static let tabHeight: CGFloat = 26
    /// The bottom of the row is left to the toolbar's colour: AppKit lays the toolbar's buttons flush against the top of their
    /// own row (and stretches them with it), so this is the only place their top padding can come from. X21 took 8 pt, as much
    /// as AppKit leaves under them; TB6 gives 3 of them to the tabs (the row's 32 pt are AppKit's and cannot grow).
    static let toolbarPadding: CGFloat = 5

    /// Between the traffic lights (the window's edge, in full screen) and the first tab.
    private static let leadingInset: CGFloat = 12
    private static let spacing: CGFloat = 4
    private static let preferredWidth: CGFloat = 180
    private static let minimumWidth: CGFloat = 40
    private static let addWidth: CGFloat = 28
    /// Always left free after "+", so the window can be dragged by the strip however many tabs there are.
    private static let dragRoom: CGFloat = 48

    private weak var controller: BrowserWindowController?
    private(set) var items: [TabItemView] = []
    private let addButton = NSButton()
    /// X19: what features put at the strip's right end (`titleBarItems`), left to right. An item hides itself with `isHidden` and then takes
    /// no room; one whose size changes sets `superview?.needsLayout = true`.
    private(set) var trailingItems: [NSView] = []
    private static let trailingInset: CGFloat = 12
    /// The least room above and below a trailing item, inside the title bar's band.
    private static let trailingMargin: CGFloat = 3
    /// X16: a folder's Quick Look icon arrived — the tabs showing that folder swap it in.
    private let observers = ObserverBag()
    private let sidebarObservers = ObserverBag()
    /// The places the first tab started at, in order, each once (the last 200): a test reads that it followed the sidebar's animation.
    private var leadingTrail: [CGFloat] = []

    init(controller: BrowserWindowController) {
        self.controller = controller
        super.init(frame: NSRect(x: 0, y: 0, width: 400, height: Self.height))

        addButton.image = NSImage(systemSymbolName: "plus", accessibilityDescription: String(localized: "New Tab"))
        addButton.isBordered = false
        addButton.imagePosition = .imageOnly
        addButton.toolTip = String(localized: "New Tab")
        addButton.target = self
        addButton.action = #selector(addTab)
        // a button answers accessibility through its cell
        addButton.cell?.setAccessibilityIdentifier("tab.new-button")
        addButton.cell?.setAccessibilityLabel(String(localized: "New Tab"))
        addSubview(addButton)

        trailingItems = AppRegistry.shared.titleBarItems.items.map { $0.make(controller.context) }
        for item in trailingItems { addSubview(item) }

        setAccessibilityElement(true)
        setAccessibilityRole(.tabGroup)
        setAccessibilityLabel(String(localized: "Tab Bar"))
        setAccessibilityIdentifier("tab-strip")
        observers.add(
            NotificationCenter.default.addObserver(forName: FolderIcons.didChange, object: nil, queue: .main) { [weak self] note in
                let paths = note.userInfo?["paths"] as? Set<String> ?? []
                MainActor.assumeIsolated { self?.items.forEach { $0.refreshIcon(ifIn: paths) } }
            })
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: what it shows

    /// Rebuild from the window's tab group. The views are kept by position: a reload in the middle of a hover changes nothing.
    func reload() {
        guard let controller, let window = controller.window else { return }
        let tabs = AppServices.shared.windows.tabs(of: controller)
        while items.count > tabs.count { items.removeLast().removeFromSuperview() }
        while items.count < tabs.count {
            let item = TabItemView(strip: self)
            items.append(item)
            // under "+" and the title bar items (the update capsule): with very many tabs they overlap, and the capsule must stay clickable
            sink(item)
        }
        for (index, tab) in tabs.enumerated() {
            items[index].show(tab, index: index, isActive: tab.window === window)
        }
        needsLayout = true
        needsDisplay = true
    }

    /// A tab goes under "+" and the title bar items again (a tab being carried is above them).
    func sink(_ item: TabItemView) { addSubview(item, positioned: .below, relativeTo: addButton) }

    /// TB6: a press anywhere at a tab is the tab's: the whole height of the row (the toolbar's padding under the tabs too, which the
    /// showing tab runs into) and half of the space to its neighbours, not only the card that is drawn.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit === self, let superview else { return hit }
        let local = convert(point, from: superview)
        return items.first { !$0.isHidden && clickArea(of: $0).contains(local) } ?? hit
    }

    func clickArea(of item: TabItemView) -> NSRect {
        NSRect(x: item.frame.minX - Self.spacing / 2, y: 0, width: item.frame.width + Self.spacing, height: bounds.height)
    }

    private var alignmentIsDue = false

    override func layout() {
        super.layout()
        let count = CGFloat(items.count)
        let leading = leadingWidth
        if leadingTrail.last != leading { leadingTrail = Array((leadingTrail + [leading]).suffix(200)) }
        let trailing = layoutTrailingItems()
        let room = bounds.width - leading - Self.addWidth - Self.dragRoom - Self.spacing * count - trailing
        let width = count == 0 ? 0 : min(Self.preferredWidth, max(Self.minimumWidth, (room / count).rounded(.down)))
        var x = leading
        for item in items {
            // a tab being dragged follows the pointer; the others keep their places until it is let go
            if !item.isDragging { item.frame = NSRect(x: x, y: Self.toolbarPadding, width: width, height: Self.tabHeight) }
            x += width + Self.spacing
        }
        addButton.frame = NSRect(x: x, y: Self.toolbarPadding + 1, width: Self.addWidth, height: Self.tabHeight - 2)
        needsDisplay = true
        alignAddressBar()
    }

    /// TB3: the address bar in the row below starts where the first tab does. On the next turn: the toolbar lays its items out after
    /// (or before) this strip, and a width set from inside its layout pass would be measured against places about to change. Asked
    /// for by this strip's layout and by the bar's item; a change is looked at again until it fits, a few times at most.
    func alignAddressBar(tries: Int = 4) {
        guard !alignmentIsDue else { return }
        alignmentIsDue = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            alignmentIsDue = false
            if leadingTrail.last != leadingWidth { needsLayout = true }  // the bar itself moved: the tabs start with it
            guard let window else { return }
            let titleBar = window.standardWindowButton(.closeButton)?.superview
            // the sidebar button first (TB5), then the bar takes up what is left
            let buttonMoved = SidebarToggleItemView.find(in: window)?.align(to: self) ?? false
            if buttonMoved { titleBar?.layoutSubtreeIfNeeded() }
            let barMoved = AddressBarItemView.find(in: window)?.align(to: self) ?? false
            guard buttonMoved || barMoved else { return }
            titleBar?.layoutSubtreeIfNeeded()
            if tries > 0 { alignAddressBar(tries: tries - 1) }
        }
    }

    /// Place the trailing items from the right edge; answers the room they take (0 when none shows), tabs shrink to leave it.
    private func layoutTrailingItems() -> CGFloat {
        var x = bounds.width - Self.trailingInset
        var taken: CGFloat = 0
        for item in trailingItems.reversed() where !item.isHidden {
            let size = item.fittingSize
            // centred in the title bar's band (above the toolbar's padding), never touching the line under it
            let band = bounds.height - Self.toolbarPadding
            let height = min(size.height, band - 2 * Self.trailingMargin)
            x -= size.width
            item.frame = NSRect(x: x, y: Self.toolbarPadding + ((band - height) / 2).rounded(), width: size.width, height: height)
            x -= Self.spacing
            taken += size.width + Self.spacing
        }
        return taken == 0 ? 0 : taken + Self.trailingInset - Self.spacing
    }

    /// How much width the trailing items together may take while the tabs still have their least width (`minimumWidth` each), "+" and the
    /// drag room: a capsule that is not a tab (Getting Started, ON2) gives way when its room is less than it wants.
    var roomForTrailingItems: CGFloat {
        let count = CGFloat(items.count)
        return bounds.width - leadingWidth - Self.addWidth - Self.dragRoom - (Self.spacing + Self.minimumWidth) * count - Self.trailingInset
    }

    /// Where the first tab starts (TB2): at the sidebar's right edge — where the content area begins — and never nearer the window's
    /// edge than `clearOfWindowButtons`. The address bar below starts at the same place (TB3): where it cannot come that far left — the
    /// sidebar hidden or collapsing, full screen: the toolbar's buttons are before it — the tabs start where the bar does. Without the
    /// bar (View ▸ Show Path Bar off), and in a window too narrow to give the tabs their least width, it is `clearOfWindowButtons`.
    var leadingWidth: CGFloat {
        let clear = clearOfWindowButtons
        let sidebar = window?.styleMask.contains(.fullScreen) ?? false ? nil : sidebarEdge
        guard let edge = [sidebar, addressBarStart].compactMap({ $0 }).max() else { return clear }
        // never more than leaves the tabs their least width, "+" and the drag room (the capsules give way before the tabs do)
        let capacity = bounds.width - Self.addWidth - Self.dragRoom - (Self.spacing + Self.minimumWidth) * CGFloat(items.count)
        return max(clear, min(edge, capacity))
    }

    /// The furthest left the address bar can start: right behind the toolbar's buttons. nil while there is no bar to line up with.
    private var addressBarStart: CGFloat? {
        guard let window, let item = AddressBarItemView.find(in: window), item.window === window, !item.isHiddenOrHasHiddenAncestor, item.bounds.width > 0
        else { return nil }
        return convert(NSPoint(x: item.earliestStart, y: 0), from: nil).x
    }

    /// After the traffic lights, which lie over the strip; at the edge when they are away (full screen).
    var clearOfWindowButtons: CGFloat {
        guard let window, !window.styleMask.contains(.fullScreen), let zoom = window.standardWindowButton(.zoomButton) else {
            return Self.leadingInset
        }
        return convert(zoom.bounds, from: zoom).maxX + Self.leadingInset
    }

    /// The sidebar's right edge in the strip's coordinates (the edge the user sees: where the content area begins); nil while there
    /// is no sidebar to look at.
    var sidebarEdge: CGFloat? {
        guard let item = sidebarItem, let view = item.viewController.viewIfLoaded, view.window === window, !view.isHidden else { return nil }
        let frame = convert(view.bounds, from: view)
        // A collapsed sidebar's view rests at its full size in its old place (measured), so "collapsed" alone says nothing about where
        // its edge is; while it slides (to or from the window's left edge) its view is left of that place.
        if item.isCollapsed && frame.minX >= -0.5 { return nil }
        return frame.maxX
    }

    private var sidebarItem: NSSplitViewItem? {
        (window?.contentViewController as? NSSplitViewController)?.splitViewItems.first { $0.behavior == .sidebar }
    }

    /// Follow the sidebar live (TB2): a divider drag, ⌃⌘S and its animation, a window resize all change the sidebar view's frame and
    /// the split view posts `didResizeSubviews` for each step. No polling.
    func watchSidebar() {
        guard let split = window?.contentViewController as? NSSplitViewController else { return }
        sidebarObservers.removeAll()
        let relayout: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.needsLayout = true }
        }
        sidebarObservers.add(
            NotificationCenter.default.addObserver(
                forName: NSSplitView.didResizeSubviewsNotification, object: split.splitView, queue: .main, using: relayout))
        if let view = sidebarItem?.viewController.viewIfLoaded {
            view.postsFrameChangedNotifications = true
            sidebarObservers.add(
                NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: view, queue: .main, using: relayout))
        }
    }

    /// What the test driver reports (TB2).
    var leadingReport: [String: Any] {
        [
            "leading": leadingWidth, "clearOfWindowButtons": clearOfWindowButtons, "sidebarEdge": sidebarEdge.map { $0 as Any } ?? NSNull(),
            "firstTabX": items.first?.frame.minX ?? 0, "trailingRoom": roomForTrailingItems,
            // the empty row left of the first tab is the title bar's: a press there is the strip's own (it moves the window), no drop lands
            "emptyLeadDragsWindow": mouseDownCanMoveWindow && hitTest(convert(NSPoint(x: leadingWidth / 2, y: 12), to: superview)) === self,
            "trail": leadingTrail, "registeredForDrops": !registeredDraggedTypes.isEmpty,
        ]
    }

    /// The band behind the tabs: everything except the showing tab's card, which stays the toolbar's own colour and so runs into it.
    override func draw(_ dirtyRect: NSRect) {
        let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let band = NSBezierPath(
            rect: NSRect(x: 0, y: Self.toolbarPadding, width: bounds.width, height: bounds.height - Self.toolbarPadding))
        band.windingRule = .evenOdd
        if let active = items.first(where: \.isActive), !active.isDragging { band.append(Self.card(active.frame)) }
        NSColor.shadowColor.withAlphaComponent(dark ? 0.5 : 0.08).setFill()
        band.fill()
    }

    /// A tab's outline: rounded at the top, square where it meets the toolbar.
    static func card(_ rect: NSRect, radius: CGFloat = 8) -> NSBezierPath {
        let r = min(radius, rect.width / 2)
        let path = NSBezierPath()
        path.move(to: NSPoint(x: rect.minX, y: rect.minY))
        path.line(to: NSPoint(x: rect.minX, y: rect.maxY - r))
        path.appendArc(withCenter: NSPoint(x: rect.minX + r, y: rect.maxY - r), radius: r, startAngle: 180, endAngle: 90, clockwise: true)
        path.line(to: NSPoint(x: rect.maxX - r, y: rect.maxY))
        path.appendArc(withCenter: NSPoint(x: rect.maxX - r, y: rect.maxY - r), radius: r, startAngle: 90, endAngle: 0, clockwise: true)
        path.line(to: NSPoint(x: rect.maxX, y: rect.minY))
        path.close()
        return path
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: what the user does

    @objc private func addTab() {
        guard let controller else { return }
        WindowManager.newTab(from: controller.context)
    }

    /// A tab was dragged along the bar (and let go at `x`): put it where its middle is.
    func drop(_ item: TabItemView, at x: CGFloat) {
        guard let tab = item.tab, let window = tab.window, let group = window.tabGroup, let from = items.firstIndex(of: item) else { return }
        let to = items.enumerated().filter { $0.offset != from && $0.element.frameInOrder.midX < x }.count
        if to != from {
            group.removeWindow(window)
            group.insertWindow(window, at: to)
        }
        WindowManager.show(tab)
        TabStrips.setNeedsReload()
    }
}

/// What a tab says about the work inside it (TM6). The tabs feature knows nothing of terminals: the terminal side sets `activity`
/// and calls `TabStrips.setNeedsReload()` when its answer changes.
enum TabStripSeams {
    /// What the tab's terminals are doing, and what the program that waits there asks (one plain line, may be empty).
    static var activity: ((BrowserWindowController) -> (state: TerminalActivity, note: String))?
}

/// One tab: folder icon, folder name, and a close button while the pointer is over it. A tab whose terminal works shows a spinner in
/// the icon's place; one that waits for an answer is yellow, one that finished while another tab was in front is green (TM6).
final class TabItemView: NSView, NSSpringLoadingDestination {
    private weak var strip: TabStripView?
    private(set) weak var tab: BrowserWindowController?
    private(set) var isActive = false
    private(set) var isDragging = false
    /// Where the strip laid it out (a dragged tab's `frame` follows the pointer).
    var frameInOrder: NSRect = .zero

    private let icon = NSImageView()
    private var iconPath = ""
    private var showsMap = false
    private let label = NSTextField(labelWithString: "")
    private let closeButton = NSButton()
    private var spinner: NSProgressIndicator?
    private(set) var activity: TerminalActivity = .idle
    private var activityNote = ""
    private var isHovered = false { didSet { if isHovered != oldValue { refreshLook() } } }
    private var isDropTarget = false { didSet { if isDropTarget != oldValue { needsDisplay = true } } }
    private var pressedAt: NSPoint?
    private var pressedOrigin: CGFloat = 0

    init(strip: TabStripView) {
        self.strip = strip
        super.init(frame: .zero)
        icon.imageScaling = .scaleProportionallyUpOrDown
        label.lineBreakMode = .byTruncatingTail
        label.cell?.usesSingleLineMode = true
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: String(localized: "Close Tab"))?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))
        closeButton.isBordered = false
        closeButton.imagePosition = .imageOnly
        closeButton.toolTip = String(localized: "Close Tab")
        closeButton.target = self
        closeButton.action = #selector(close)
        closeButton.cell?.setAccessibilityLabel(String(localized: "Close Tab"))
        closeButton.isHidden = true
        for view in [icon, label, closeButton] { addSubview(view) }
        icon.setAccessibilityElement(false)
        label.setAccessibilityElement(false)
        label.cell?.setAccessibilityElement(false)
        registerForDraggedTypes([.fileURL])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ tab: BrowserWindowController, index: Int, isActive: Bool) {
        self.tab = tab
        self.isActive = isActive
        let pane = tab.context.model.activePane
        let path = pane.path.path
        label.stringValue = tab.window?.title ?? ""
        iconPath = path
        showsMap = pane.isSuperDrop  // the Super Drop map (NB1) is no folder: its symbol, not a folder's icon
        let said = TabStripSeams.activity?(tab) ?? (.idle, "")
        activity = said.state
        activityNote = said.note
        showActivity()
        toolTip = [showsMap ? String(localized: "Super Drop") : path, activityWords(note: true)].filter { !$0.isEmpty }.joined(separator: "\n")
        setAccessibilityIdentifier("tab:\(index)")
        closeButton.cell?.setAccessibilityIdentifier("tab.close:\(index)")
        refreshLook()
    }

    /// The folder this tab draws and the picture it holds (the X16 test state).
    var shownFolderIcon: (path: String, image: NSImage?) { (iconPath, icon.image) }

    /// A better icon for the folder this tab shows arrived (X16).
    func refreshIcon(ifIn paths: Set<String>) {
        guard paths.contains(iconPath), stateSymbol == nil, !showsMap else { return }
        icon.image = AppServices.shared.icons.pathIcon(iconPath, size: 16)
    }

    // MARK: what the tab's terminal is doing (TM6)

    /// Yellow while a program waits for an answer, green once it finished unseen; nothing otherwise. System colours.
    private var tint: NSColor? {
        switch activity {
        case .waiting: .systemYellow
        case .finished: .systemGreen
        case .idle, .working: nil
        }
    }

    private var stateSymbol: String? {
        switch activity {
        case .waiting: "questionmark.circle.fill"
        case .finished: "checkmark.circle.fill"
        case .idle, .working: nil
        }
    }

    private func activityWords(note: Bool) -> String {
        switch activity {
        case .idle: ""
        case .working: String(localized: "A terminal is running a command")
        case .waiting:
            note && !activityNote.isEmpty
                ? String(localized: "A terminal is waiting for your answer: \(activityNote)") : String(localized: "A terminal is waiting for your answer")
        case .finished: String(localized: "A terminal has finished")
        }
    }

    /// The icon's place says it: the folder, a spinner while a terminal works, the state's mark on a disc in its colour.
    private func showActivity() {
        if let stateSymbol, let tint {
            let mark: NSColor = activity == .waiting ? NSColor.black.withAlphaComponent(0.8) : .white
            let configuration = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold).applying(.init(paletteColors: [mark, tint]))
            icon.image = NSImage(systemSymbolName: stateSymbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        } else if showsMap {
            let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .regular).applying(.init(paletteColors: [.secondaryLabelColor]))
            icon.image = NSImage(systemSymbolName: SuperDropFeature.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(configuration)
        } else {
            icon.image = AppServices.shared.icons.pathIcon(iconPath, size: 16)
        }
        if activity == .working {
            let spinner = self.spinner ?? makeSpinner()
            spinner.isHidden = false
            spinner.startAnimation(nil)
        } else if let spinner {
            spinner.stopAnimation(nil)
            spinner.isHidden = true
        }
        icon.isHidden = activity == .working
    }

    private func makeSpinner() -> NSProgressIndicator {
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.setAccessibilityElement(false)
        addSubview(spinner)
        self.spinner = spinner
        needsLayout = true
        return spinner
    }

    /// What the tab shows of its terminal (the test driver).
    var activityReport: [String: Any] {
        [
            "activity": activity.rawValue, "tint": activity == .waiting ? "yellow" : activity == .finished ? "green" : "",
            "glyph": stateSymbol ?? "", "spinner": spinner.map { !$0.isHidden } ?? false, "tooltip": toolTip ?? "",
            "label": accessibilityLabel() ?? "", "active": isActive,
        ]
    }

    private func refreshLook() {
        label.font = .systemFont(ofSize: 12, weight: isActive ? .semibold : .regular)
        label.textColor = isActive ? .labelColor : .secondaryLabelColor
        closeButton.isHidden = !isHovered || isDragging
        needsLayout = true
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        if !isDragging { frameInOrder = frame }
        let iconX = min(12, max(4, (bounds.width - 16) / 2))
        icon.frame = NSRect(x: iconX, y: (bounds.height - 16) / 2, width: 16, height: 16)
        spinner?.frame = icon.frame
        closeButton.frame = NSRect(x: bounds.width - 24, y: (bounds.height - 20) / 2, width: 20, height: 20)
        let labelX = iconX + 16 + 8
        let labelEnd = bounds.width - (closeButton.isHidden ? 10 : 26)
        let textHeight = label.intrinsicContentSize.height
        label.frame = NSRect(x: labelX, y: ((bounds.height - textHeight) / 2).rounded(), width: max(0, labelEnd - labelX), height: textHeight)
        label.isHidden = labelEnd - labelX < 12
    }

    override func draw(_ dirtyRect: NSRect) {
        // the showing tab has no fill of its own (the strip's band has a hole there) unless it is being carried
        let fill: NSColor? =
            isDropTarget ? NSColor.controlAccentColor.withAlphaComponent(0.25)
            : isDragging ? .windowBackgroundColor
            : isHovered && !isActive ? .quaternarySystemFill : nil
        // a terminal that waits or has finished colours its tab, the showing one too (the hover and drag fills go over it)
        if let tint, !isDragging {
            let contrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            tint.withAlphaComponent(contrast ? 0.55 : 0.3).setFill()
            TabStripView.card(bounds).fill()
        }
        guard let fill else { return }
        fill.setFill()
        TabStripView.card(bounds).fill()
    }

    // MARK: mouse

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview, !isHidden, frame.contains(point) else { return nil }
        let local = convert(point, from: superview)
        return !closeButton.isHidden && closeButton.frame.contains(local) ? closeButton : self
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true }
    override func mouseExited(with event: NSEvent) { isHovered = false }

    override func mouseDown(with event: NSEvent) {
        pressedAt = event.locationInWindow
        pressedOrigin = frame.minX
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressedAt, let strip, strip.items.count > 1 else { return }
        let dx = event.locationInWindow.x - pressedAt.x
        if !isDragging {
            guard abs(dx) > 4 || abs(event.locationInWindow.y - pressedAt.y) > 12 else { return }
            isDragging = true
            strip.addSubview(self)  // above its neighbours while it is carried
            refreshLook()
            strip.needsDisplay = true
        }
        setFrameOrigin(NSPoint(x: pressedOrigin + dx, y: TabStripView.toolbarPadding))
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressedAt = nil }
        guard let pressedAt, let tab else { return }
        guard isDragging else {
            if let strip, strip.clickArea(of: self).contains(strip.convert(event.locationInWindow, from: nil)) { WindowManager.show(tab) }
            return
        }
        isDragging = false
        strip?.sink(self)
        refreshLook()
        // pulled well out of the bar: the tab becomes a window of its own (Safari, Finder)
        if abs(event.locationInWindow.y - pressedAt.y) > 48 {
            tab.window?.moveTabToNewWindow(nil)
            TabStrips.setNeedsReload()
        } else {
            strip?.drop(self, at: frame.midX)
        }
    }

    /// The middle button closes the tab under it.
    override func otherMouseUp(with event: NSEvent) {
        if event.buttonNumber == 2 { close() } else { super.otherMouseUp(with: event) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let tab, let strip else { return nil }
        let menu = NSMenu()
        menu.autoenablesItems = false
        let several = strip.items.count > 1
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            item.target = self
            item.representedObject = tab
            item.isEnabled = enabled
        }
        add(String(localized: "New Tab"), #selector(menuNewTab(_:)))
        menu.addItem(.separator())
        add(String(localized: "Close Tab"), #selector(close))
        add(String(localized: "Close Other Tabs"), #selector(menuCloseOthers(_:)), enabled: several)
        add(String(localized: "Move Tab to New Window"), #selector(menuMoveToWindow(_:)), enabled: several)
        return menu
    }

    @objc private func close() { tab?.window?.performClose(nil) }

    @objc private func menuNewTab(_ sender: NSMenuItem) {
        guard let tab = sender.representedObject as? BrowserWindowController else { return }
        WindowManager.newTab(from: tab.context)
    }

    @objc private func menuCloseOthers(_ sender: NSMenuItem) {
        guard let tab = sender.representedObject as? BrowserWindowController else { return }
        WindowManager.show(tab)
        for other in AppServices.shared.windows.tabs(of: tab) where other !== tab { other.window?.performClose(nil) }
    }

    @objc private func menuMoveToWindow(_ sender: NSMenuItem) {
        (sender.representedObject as? BrowserWindowController)?.window?.moveTabToNewWindow(nil)
        TabStrips.setNeedsReload()
    }

    // MARK: files dragged onto a tab

    private var folder: URL? { tab?.context.model.activePane.path }

    private func decision(for info: NSDraggingInfo) -> NSDragOperation {
        guard let folder else { return [] }
        return FileDrop.shared.operation(for: FileDrop.shared.decide(info, into: folder))
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let operation = decision(for: sender)
        isDropTarget = !operation.isEmpty
        return operation
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { isDropTarget = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { isDropTarget = false }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDropTarget = false
        // the sheets and progress of the transfer belong to the window on screen, not to the tab that takes the files
        guard let folder, let shown = window?.windowController as? BrowserWindowController else { return false }
        return FileDrop.shared.perform(FileDrop.shared.decide(sender, into: folder), into: folder, in: shown.context)
    }

    /// Resting a drag on a tab shows that tab (the system counts down and blinks; its delay is the user's setting).
    func springLoadingEntered(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions { isActive ? .disabled : .enabled }

    func springLoadingUpdated(_ draggingInfo: NSDraggingInfo) -> NSSpringLoadingOptions { springLoadingEntered(draggingInfo) }

    func springLoadingActivated(_ activated: Bool, draggingInfo: NSDraggingInfo) {
        guard activated, let tab, let folder else { return }
        FileDrop.shared.springOpened(folder)
        WindowManager.show(tab)
    }

    func springLoadingHighlightChanged(_ draggingInfo: NSDraggingInfo) {
        isDropTarget = draggingInfo.springLoadingHighlight != .none || !decision(for: draggingInfo).isEmpty
    }

    // MARK: accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .radioButton }
    override func accessibilitySubrole() -> NSAccessibility.Subrole? { .tabButtonSubrole }
    override func accessibilityLabel() -> String? {
        let words = activityWords(note: false)
        return words.isEmpty ? label.stringValue : "\(label.stringValue), \(words)"
    }
    override func accessibilityValue() -> Any? { NSNumber(value: isActive) }
    override func accessibilityPerformPress() -> Bool {
        guard let tab else { return false }
        WindowManager.show(tab)
        return true
    }
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        [NSAccessibilityCustomAction(name: String(localized: "Close Tab")) { [weak self] in
            self?.close()
            return true
        }]
    }
}

/// Every open strip is rebuilt after anything that changes a tab: a folder, a title, the order, a tab opening or closing.
/// Coalesced to one pass, a turn later, when AppKit's tab group has settled.
enum TabStrips {
    private static var isScheduled = false

    static func setNeedsReload() {
        guard !isScheduled else { return }
        isScheduled = true
        DispatchQueue.main.async {
            isScheduled = false
            for controller in AppServices.shared.windows.controllers { controller.tabStrip?.reload() }
        }
    }
}
