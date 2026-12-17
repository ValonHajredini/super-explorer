import AppKit
import Observation
import SuperExplorerCore
import SwiftUI

/// The preview pane: an inspector split item at the right edge of the window. It follows the active pane's selection (one
/// item → the best `previewRenderers` match or the info card; several → "3 items"; none → the pane's own folder), keeps ONE width
/// whatever is selected (Hap's Q2.2: the list never moves under the pointer between the two clicks of a double-click), and
/// remembers its width and whether it is shown in the `preview` settings namespace.
final class PreviewPaneViewController: NSViewController, InspectorHosting {
    let context: WindowContext
    let state: PreviewPaneState
    private let hosting: NSHostingController<PreviewPaneView>
    private var loop: ObservationLoop?
    private var counter: PreviewFolderCounter!
    private weak var item: NSSplitViewItem?
    private weak var split: NSSplitViewController?
    private var statGeneration = 0
    private var rendererKey: String?
    private var folderEntry: FileEntry?
    private var observers: [NSObjectProtocol] = []

    // width
    /// The width the user chose and settings remember.
    private var savedWidth: Double?
    /// A width the user is dragging to right now; it becomes `savedWidth` once the drag has rested (a drag that ends by
    /// shutting the pane is not a width to come back to).
    private var draggedWidth: Double?
    private var appliedShown: Bool?
    private var applyingWidth = false
    private var lastWidth: CGFloat = 0
    private var saveTask: Task<Void, Never>?

    init(context: WindowContext) {
        self.context = context
        let settings = AppServices.shared.settings.get(PreviewSettings.namespace, fallback: PreviewSettings())
        state = PreviewPaneState(userWants: settings.visible)
        savedWidth = settings.width
        hosting = NSHostingController(rootView: PreviewPaneView(state: state, context: context))
        hosting.sizingOptions = []
        super.init(nibName: nil, bundle: nil)
        counter = PreviewFolderCounter { [weak self] count in self?.state.itemCount = count }
        PreviewPanes.register(self, for: context)
        loop = ObservationLoop { [weak self] in self?.follow() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    isolated deinit {
        loop?.cancel()
        counter.stop()
        saveTask?.cancel()
        sizeTask?.cancel()
        for token in observers { NotificationCenter.default.removeObserver(token) }
    }

    override func loadView() {
        let root = NSView()
        root.setAccessibilityElement(true)
        root.setAccessibilityRole(.group)
        root.setAccessibilityLabel(String(localized: "Preview"))
        root.setAccessibilityIdentifier("preview.pane")
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: root.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        view = root
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if appliedShown == true, !widthApplied, view.window != nil { applyWidth() }
        // a window resize distributes the change over the panes after our last word: say it once more when the layout is done
        if appliedShown == true, widthApplied, !applyingWidth, !userIsDraggingDivider, abs(wantedWidth() - view.frame.width) > 0.5 {
            Task { @MainActor [weak self] in self?.windowResized() }
        }
    }

    private var userIsDraggingDivider: Bool {
        guard let type = NSApp.currentEvent?.type else { return false }
        return [.leftMouseDragged, .leftMouseDown].contains(type) && view.window?.inLiveResize == false
    }

    // MARK: following the selection

    /// Runs now and whenever something it read changes: the active pane's selection / folder / view, the listing, the
    /// settings of what hides the pane.
    private func follow() {
        let model = context.model
        let pane = model.activePane

        // the user's wish, unless the active pane's view previews the selection itself or the window has no room
        checkRoom()  // a tab that was split needs more of the window for its panes (SP1)
        let shown = currentShown()
        applyVisibility(shown)
        // A pane nobody sees does nothing: it reads no selection, stats and watches no folder, sums nothing and holds no renderer
        // (so nothing is decoded or parsed for it). `currentShown` read everything that can bring it back, so this runs again then.
        guard shown else {
            rest()
            return
        }

        let entries = model.paneEntries(pane.id)
        _ = entries.entries  // a listing change (a file added, a size changed) re-runs this
        let selection = model.selectedEntries(pane.id)

        let target: PreviewTarget
        switch selection.count {
        case 0:
            target = folderEntry.flatMap { $0.url == pane.path ? .folder($0) : nil } ?? .none
            statFolder(pane.path)
        case 1: target = .single(selection[0])
        default: target = .multiple(selection)
        }
        if !target.isSame(as: state.target) { state.target = target }
        sizeSelection(target)

        counter.watch(target.entry.flatMap { $0.isDirectory ? $0.url : nil }, showHidden: pane.showHidden)
        updateContent(for: target)

        windowResized()  // reads the number of panes: a tab that grows to four panes gets the compact default
    }

    /// The pane is away (⇧⌘P, the column view, a window too narrow): let go of everything it was doing.
    private func rest() {
        statGeneration += 1  // a stat on its way is dropped
        counter.watch(nil, showHidden: false)
        sizeSelection(.none)
        if rendererKey != nil || state.content != nil { setContent(nil, key: nil, entry: nil) }
        if case .none = state.target {} else { state.target = .none }
    }

    /// The pane's own folder as an entry (created / modified / kind), read off the main thread; re-read on every listing change.
    private func statFolder(_ url: URL) {
        statGeneration += 1
        let generation = statGeneration
        Task { [weak self] in
            let entry = await Self.stat(url)
            guard let self, generation == statGeneration, let entry else { return }
            folderEntry = entry
            guard currentShown() else { return }
            if context.model.activePane.path == url, context.model.activePane.selection.isEmpty, state.target != .folder(entry) {
                state.target = .folder(entry)
                updateContent(for: state.target)
                counter.watch(entry.url, showHidden: context.model.activePane.showHidden)
            }
        }
    }

    @concurrent private static func stat(_ url: URL) async -> FileEntry? { DirectoryLister.entry(for: url) }

    // MARK: the size line of several items

    private var sizedSelection: [FileEntry] = []
    private var sizeTask: Task<Void, Never>?

    /// "2.4 MB · folder sizes not included": summed at once for a few items, off the main thread for many (⌘A in a folder of 100,000
    /// files must not hold the main thread for a pass over all of them — L1's budget). Once per selection (the same array: a pointer check).
    private func sizeSelection(_ target: PreviewTarget) {
        guard case .multiple(let entries) = target else {
            sizeTask?.cancel()
            sizedSelection = []
            if state.multipleSize != nil { state.multipleSize = nil }
            return
        }
        if PreviewTarget.sameArray(entries, sizedSelection) { return }
        sizeTask?.cancel()
        let sameCount = entries.count == sizedSelection.count
        sizedSelection = entries
        if entries.count <= PreviewSelectionSize.inlineLimit {
            state.multipleSize = PreviewSelectionSize(of: entries)
            return
        }
        // another selection: no size until it is summed (never the old total beside the new count); the same items listed again keep it
        if !sameCount { state.multipleSize = nil }
        sizeTask = Task { [weak self] in
            let size = await Self.sum(entries)
            guard !Task.isCancelled, let self, PreviewTarget.sameArray(sizedSelection, entries) else { return }
            state.multipleSize = size
        }
    }

    @concurrent private static func sum(_ entries: [FileEntry]) async -> PreviewSelectionSize { PreviewSelectionSize(of: entries) }

    /// The entry the controller on screen was last told about (`PreviewRendererLifetime`).
    private var renderedEntry: FileEntry?
    private var contentGeneration = 0

    /// Pick the renderer for a single entry. Its controller is kept — and left alone — while the file stays as it is, asked to
    /// refresh in place when the file changed on disk, and replaced when it cannot or when the selection is another file.
    private func updateContent(for target: PreviewTarget) {
        guard case .single(let entry) = target, let renderer = context.registry.bestPreviewRenderer(for: entry) else {
            if rendererKey != nil { setContent(nil, key: nil, entry: nil) }
            return
        }
        let key = "\(renderer.id):\(entry.url.path)"
        switch PreviewRendererLifetime.step(sameRendererAndFile: key == rendererKey && state.content != nil, shown: renderedEntry, now: entry) {
        case .keep:
            return
        case .refresh:
            let view = state.content.flatMap { $0.isViewLoaded ? $0.view : nil }
            let heldKeyboard = view.map { holdsKeyboard($0) } ?? false
            if let current = state.renderer, current.update(entry: entry) {
                renderedEntry = entry
                // reading the file again may have taken out what had the keyboard (a player being used)
                if heldKeyboard, let view, !holdsKeyboard(view) { handBackKeyboard() }
                return
            }
            setContent(renderer.make(entry), key: key, entry: entry)
        case .replace:
            setContent(renderer.make(entry), key: key, entry: entry)
        }
    }

    private func setContent(_ controller: NSViewController?, key: String?, entry: FileEntry?) {
        if let old = state.content, old !== controller, old.isViewLoaded, holdsKeyboard(old.view) { handBackKeyboard() }
        rendererKey = key
        renderedEntry = entry
        contentGeneration += 1
        state.content = controller
        // a new controller is a new SwiftUI identity, also for the same file (a renderer that could not refresh in place): the
        // host shows the controller it was made with, so the same id would leave the old one on screen
        state.contentKey = key.map { "\($0)#\(contentGeneration)" } ?? ""
    }

    // MARK: the keyboard

    private func holdsKeyboard(_ view: NSView) -> Bool {
        (view.window?.firstResponder as? NSView)?.isDescendant(of: view) ?? false
    }

    /// A renderer is about to hide `view`: if the keyboard is in it, the active pane gets it.
    func giveUpKeyboard(of view: NSView) {
        if holdsKeyboard(view) { handBackKeyboard() }
    }

    /// What had the keyboard here (a PDF being read, its find field) is going away — the pane is hidden, another file is shown:
    /// the active pane's view gets it, or the arrows would move nothing until a click.
    private func handBackKeyboard() {
        guard let window = context.window else { return }
        window.makeFirstResponder(nil)
        // a turn later: the pane's view may be changing too (columns take the preview pane away); unless a press took it meanwhile
        Task { [weak self] in
            guard let self, window.firstResponder === window else { return }
            SplitActions.focusActivePane(in: context)
        }
    }

    // MARK: shown / hidden

    func attached(to item: NSSplitViewItem, in split: NSSplitViewController) {
        self.item = item
        self.split = split
        item.minimumThickness = CGFloat(PreviewWidth.minimum)
        item.maximumThickness = maximumWidth
        item.canCollapse = true
        // a collapsed item's view is not loaded until it is shown: start collapsed when the user hid the pane
        applyVisibility(currentShown(), animated: false)
        // anything that moves a divider (the user's drag, the window growing, the item collapsing) lands here
        observers.append(
            NotificationCenter.default.addObserver(forName: NSSplitView.didResizeSubviewsNotification, object: split.splitView, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.dividersMoved() }
            })
    }

    private func currentShown() -> Bool {
        let pane = context.model.activePane
        let overridden = context.registry.paneOverrides.items.contains { $0.when(pane) }
        let hides = context.registry.view(for: pane.viewMode)?.hidesPreviewPane ?? false
        return PreviewPaneRules.isShown(userWants: wanted, viewHidesPreview: hides, overridden: overridden, windowHasRoom: !noRoom)
    }

    /// What ⇧⌘P says right now (`PreviewPaneRules.wanted`).
    var wanted: Bool {
        let terminal = context.model.activeTab.hasTerminal
        // the last terminal is gone: the next one starts without the pane again
        if !terminal, state.besideTerminal { state.besideTerminal = false }
        return PreviewPaneRules.wanted(userWants: state.userWants, terminalInTab: terminal, besideTerminal: state.besideTerminal)
    }

    // MARK: a window too narrow for the pane

    /// The window is too narrow for sidebar + one list column + the pane: the pane is out until there is room (not the user's act).
    /// Kept in the observable state, so `follow()` runs again when it flips and the pane rests / wakes with it.
    private var noRoom: Bool {
        get { state.noRoom }
        set { if state.noRoom != newValue { state.noRoom = newValue } }
    }

    private var roomNeeded: Double {
        let sidebarCollapsed = split?.splitViewItems.first?.isCollapsed ?? false
        let onePane = PreviewWidth.roomNeeded(sidebar: sidebarCollapsed ? 0 : Double(Metrics.sidebarMinWidth), contentMinimum: Double(Metrics.contentMinWidth))
        // a split tab (SP1): every column of panes keeps its minimum beside the sidebar as it is, or the pane steps aside
        guard let panes = panesMinimum else { return onePane }
        return max(onePane, PreviewWidth.roomNeeded(sidebar: Double(restingSidebarWidth), contentMinimum: panes))
    }

    /// The sidebar's width as the user left it. While the pane opens or closes AppKit swings the sidebar for a moment (out to its
    /// maximum while an inspector opens with pinned limits, in to its minimum while one closes) before it settles back: read then,
    /// a split tab's room would look too small and push the pane straight out again — and the sidebar would stay at its maximum.
    private var restingSidebarWidth: CGFloat {
        if !visibilitySettling { lastRestingSidebarWidth = sidebarWidth }
        return lastRestingSidebarWidth
    }
    private var lastRestingSidebarWidth = Metrics.sidebarWidth
    private var visibilitySettling = false
    private var settleGeneration = 0

    /// The pane was just opened or closed: the sidebar's width is AppKit's, not the user's, for a moment; then the room is read again.
    private func visibilityChanged() {
        settleGeneration += 1
        let generation = settleGeneration
        visibilitySettling = true
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard let self, generation == settleGeneration else { return }
            visibilitySettling = false
            checkRoom()
            windowResized()
        }
    }

    /// The width the panes of a split tab need side by side (SP1: 240 pt a column); `nil` with one pane.
    private var panesMinimum: Double? {
        let shape = context.model.activeTab.shape
        let tab = context.model.activeTab
        guard shape.ids.count > 1 || tab.hasRoomyPanes else { return nil }
        return SplitMetrics.minimumSize(
            of: shape, dividerThickness: Double(split?.splitView.dividerThickness ?? 1), pane: { tab.minimumSize(ofPane: $0) }
        ).width
    }

    /// What the window must leave the panes: one list column, or a split tab's columns.
    private var contentMinimum: CGFloat { max(CGFloat(PreviewWidth.narrowestList), CGFloat(panesMinimum ?? 0)) }

    private var sidebarWidth: CGFloat {
        split?.splitViewItems.first.map { $0.isCollapsed ? 0 : $0.viewController.view.frame.width } ?? 0
    }

    /// Re-read the room: the window's width as it is now.
    private func checkRoom() {
        guard view.window != nil else { return }
        let has = PreviewWidth.windowHasRoom(windowWidth: windowWidth, needed: roomNeeded, paneIsOut: noRoom)
        guard has == noRoom else { return }  // unchanged
        noRoom = !has
        applyVisibility(currentShown(), animated: false)
    }

    func windowWillResize(toWidth width: CGFloat, from current: CGFloat) {
        let needed = roomNeeded
        if !noRoom, PreviewWidth.dragLeavesNoRoom(proposed: Double(width), current: Double(current), needed: needed) {
            noRoom = true
            applyVisibility(currentShown(), animated: false)
        } else if noRoom, PreviewWidth.windowHasRoom(windowWidth: Double(width), needed: needed, paneIsOut: true) {
            noRoom = false
            applyVisibility(currentShown(), animated: false)
        }
    }

    /// Show or hide the inspector to match the rules (the user's wish and the active view). Not the user's act: it never
    /// changes `userWants`.
    private func applyVisibility(_ shown: Bool, animated: Bool? = nil) {
        guard let item else { return }
        if appliedShown == shown, item.isCollapsed == !shown { return }
        let first = appliedShown == nil
        appliedShown = shown
        let animate = animated ?? (!first && !AppServices.shared.environment.isE2E && view.window?.isVisible == true)
        // Opening: the item may only be as wide as the width the pane should have, while it opens (else the system picks its own
        // — the width it last had, or a fraction of the window); the limits go back to the user's range a moment later.
        let pinned = shown && item.isCollapsed && split != nil && split!.splitView.bounds.width > 0
        if pinned {
            limitsPinned = true
            let width = wantedWidth()
            item.minimumThickness = width
            item.maximumThickness = width
        }
        if item.isCollapsed == shown { visibilityChanged() }
        // asked before the collapse: AppKit takes the keyboard from a collapsing item and gives it to nobody
        let heldKeyboard = !shown && isViewLoaded && holdsKeyboard(view)
        suppressCollapseEvents = true
        if animate { item.animator().isCollapsed = !shown } else { item.isCollapsed = !shown }
        suppressCollapseEvents = false
        if shown { widthApplied = false; view.needsLayout = true }
        refreshLimits()
        if pinned { releaseThicknessSoon() }
        if heldKeyboard { handBackKeyboard() }
    }

    private var releaseGeneration = 0
    /// While the pane opens its limits are pinned to one width; `refreshMaximum` leaves them alone until they are released.
    private var limitsPinned = false

    /// The widest the pane may be: `PreviewWidth.maximumShare` of the window (the sidebar and the list's minimum column can still
    /// leave it less: AppKit holds those).
    private var maximumWidth: CGFloat {
        let width = split?.splitView.bounds.width ?? 0
        let share = CGFloat(PreviewWidth.maximum(windowWidth: Double(width > 0 ? width : Metrics.windowSize.width)))
        // until the pane has its width (the window opening, the first layout) AppKit would collapse an inspector whose limit is
        // far beyond the room it has: start with a modest ceiling, widen to the share once it is laid out
        return widthApplied && view.window?.isVisible == true ? share : min(share, Self.openingMaximum)
    }
    private static let openingMaximum: CGFloat = 640

    /// The window changed size: the 75 % follows it. And while the pane is open the list may be squeezed to `narrowestList`
    /// (or a split tab's columns), so the pane can really reach 75 % beside the sidebar; with the pane away the list's normal minimum is back.
    private func refreshLimits() {
        if !limitsPinned, let content = split?.splitViewItems.dropFirst().first {
            let wanted = appliedShown == true && !noRoom && widthApplied ? contentMinimum : Metrics.contentMinWidth
            if abs(content.minimumThickness - wanted) > 0.5 { content.minimumThickness = wanted }
        }
        guard !limitsPinned, let item, abs(item.maximumThickness - maximumWidth) > 0.5 else { return }
        item.maximumThickness = maximumWidth
    }

    private func releaseThicknessSoon() {
        releaseGeneration += 1
        let generation = releaseGeneration
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard let self, generation == releaseGeneration, let item else { return }
            limitsPinned = false
            item.minimumThickness = CGFloat(PreviewWidth.minimum)
            item.maximumThickness = maximumWidth
            refreshLimits()
            windowResized()  // a window resize while the limits were pinned could not move the pane: now it can
        }
    }

    private var suppressCollapseEvents = false

    /// The item flipped on its own (the user dragged its edge shut): that is the user's wish now, the same as ⇧⌘P.
    private func userCollapsedOrExpanded() -> Bool {
        guard !suppressCollapseEvents, let item, let appliedShown, item.isCollapsed == appliedShown else { return false }
        self.appliedShown = !item.isCollapsed
        draggedWidth = nil  // the width it passed on its way shut is not the user's choice
        saveTask?.cancel()
        setUserWants(!item.isCollapsed)
        return true
    }

    private func dividersMoved() {
        if userCollapsedOrExpanded() { return }
        refreshLimits()
        checkRoom()
        subviewsResized()
        windowResized()
    }

    /// Is the pane on screen (shown by the user's wish and not stepped aside for a view that previews itself)?
    var isShowing: Bool { appliedShown == true }

    /// ⇧⌘P / View ▸ Show Preview / the toolbar button.
    func toggle() { setUserWants(!wanted) }

    func setUserWants(_ wants: Bool) {
        guard wants != wanted else { return }
        if context.model.activeTab.hasTerminal {
            state.besideTerminal = wants
        } else {
            state.userWants = wants
            persist()
        }
        applyVisibility(currentShown())
    }

    // MARK: width

    private var widthApplied = false

    private var windowWidth: Double { Double(view.window?.frame.width ?? Metrics.windowSize.width) }
    private var paneCount: Int { context.model.activeTab.panes.count }

    /// The width the pane should have right now (the user's, else the default for this window), within what the window leaves.
    private func wantedWidth() -> CGFloat {
        guard let splitView = split?.splitView else { return CGFloat(PreviewWidth.standard) }
        // the sidebar gives way down to its minimum when the pane is wide
        let sidebar = (split?.splitViewItems.first?.isCollapsed ?? false) ? 0 : Metrics.sidebarMinWidth
        let available = Double(splitView.bounds.width - sidebar - contentMinimum - splitView.dividerThickness)
        return CGFloat(
            PreviewWidth.resolved(saved: draggedWidth ?? savedWidth, windowWidth: Double(splitView.bounds.width), paneCount: paneCount, available: available))
    }

    private func applyWidth() {
        guard let item, let split, !item.isCollapsed, split.splitView.bounds.width > 0,
            let index = split.splitViewItems.firstIndex(of: item), index > 0
        else { return }
        widthApplied = true
        let width = wantedWidth()
        if abs(view.frame.width - width) < 0.5 { lastWidth = width; return }
        applyingWidth = true
        var position = split.splitView.bounds.width - width - split.splitView.dividerThickness
        split.splitView.setPosition(position, ofDividerAt: index - 1)
        // the glass inspector's edge is not always where `dividerThickness` says: measure, and correct once
        split.splitView.layoutSubtreeIfNeeded()
        let off = view.frame.width - width
        if abs(off) > 0.5 {
            position += off
            split.splitView.setPosition(position, ofDividerAt: index - 1)
        }
        applyingWidth = false
        lastWidth = view.frame.width
    }

    /// The window crossed the narrow / roomy line, left less room, or the tab got more panes: the pane follows (its own width
    /// when the user chose one, else the default for this window), within what the window leaves.
    private func windowResized() {
        guard !applyingWidth, appliedShown == true, widthApplied, abs(wantedWidth() - view.frame.width) > 0.5 else { return }
        applyWidth()
    }

    /// Something moved a divider. A drag of the inspector's edge (a mouse event, not the window or our own `setPosition`)
    /// is the user choosing a width: remember it.
    private func subviewsResized() {
        guard !applyingWidth, appliedShown == true, widthApplied, view.window?.inLiveResize == false else { return }
        let width = view.frame.width
        guard abs(width - lastWidth) > 0.5 else { return }
        lastWidth = width
        // the event being handled right now must be the user's pointer on the divider (a stale mouse-up from an earlier click is not:
        // the window being resized by something else must not be taken for a chosen width)
        guard let type = NSApp.currentEvent?.type, [.leftMouseDragged, .leftMouseDown].contains(type) else { return }
        draggedWidth = Double(PreviewWidth.clamp(Double(width), windowWidth: Double(split?.splitView.bounds.width ?? CGFloat(windowWidth))))
        persistSoon()
    }

    // MARK: settings

    private func persist() {
        saveTask?.cancel()
        let value = PreviewSettings(visible: state.userWants, width: savedWidth)
        try? AppServices.shared.settings.set(PreviewSettings.namespace, value)
    }

    private func persistSoon() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, let self else { return }
            if let dragged = draggedWidth { savedWidth = dragged }
            draggedWidth = nil
            persist()
        }
    }

    // MARK: for the driver

    /// `features.preview` of the driver's `state`.
    func testState() -> [String: Any] {
        let target: String
        switch state.target {
        case .none: target = "none"
        case .folder: target = "folder"
        case .single: target = "single"
        case .multiple: target = "multiple"
        }
        var result: [String: Any] = [
            "target": target,
            "userWants": state.userWants,
            "shown": item.map { !$0.isCollapsed } ?? false,
            "width": Double(item.map { $0.isCollapsed ? 0 : view.frame.width } ?? 0),
            "savedWidth": savedWidth as Any? ?? NSNull(),
            "title": state.heading?.title ?? "",
            "subtitle": state.heading?.subtitle ?? "",
            "rows": state.rows(in: context.registry).map { ["label": $0.label, "value": $0.text] },
            "renderer": rendererKey.map { String($0.prefix { $0 != ":" }) } as Any? ?? NSNull(),
            "actions": context.registry.applicablePreviewActions(context.commandContext()).map(\.id),
        ]
        result["revealed"] = context.services.opener.revealed
        result["revealRoutes"] = context.services.opener.revealRoutes
        if case .single(let entry) = state.target {
            result["openWithApps"] = PreviewOpenWith.applicationNames(for: [entry.url])
            result["sections"] = context.registry.previewSections.items.filter { $0.when?(entry) ?? true }.map(\.id)
        }
        if let count = state.itemCount { result["itemCount"] = count }
        // the folder whose items the card counts live — one more FSEvents watch while it is not the pane's own folder
        result["countedFolder"] = counter.url?.path as Any? ?? NSNull()
        result["countedListings"] = counter.listings as Any? ?? NSNull()
        if let renderer = state.renderer { result["rendererState"] = renderer.testState }
        return result
    }
}

/// The preview pane of each window, so commands (⇧⌘P, zoom) and the driver find the one of their window.
@MainActor
enum PreviewPanes {
    private struct Weak { weak var controller: PreviewPaneViewController? }
    private static var panes: [ObjectIdentifier: Weak] = [:]

    static func register(_ controller: PreviewPaneViewController, for context: WindowContext) {
        panes[ObjectIdentifier(context)] = Weak(controller: controller)
        panes = panes.filter { $0.value.controller != nil }
    }

    static func pane(for context: WindowContext) -> PreviewPaneViewController? { panes[ObjectIdentifier(context)]?.controller }
}
