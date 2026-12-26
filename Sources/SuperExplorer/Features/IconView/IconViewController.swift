import AppKit
import QuartzCore
import SuperExplorerCore

/// Holds notification observers and removes them when it goes (a main-actor controller's `deinit` cannot touch them).
nonisolated final class ObserverBag {
    private var tokens: [NSObjectProtocol] = []
    func add(_ token: NSObjectProtocol) { tokens.append(token) }
    func removeAll() {
        for token in tokens { NotificationCenter.default.removeObserver(token) }
        tokens = []
    }
    deinit { removeAll() }
}

/// The icon view of one pane: an `NSCollectionView` (a flow layout, so tiles are created for what is on screen only and a
/// folder of 100,000 files costs a screenful) over the pane's `PaneEntries`. Like the list, the model is the source of truth:
/// entries and selection are pushed into the grid when the model changes, and what the user does in the grid (click, ⌘ / ⇧,
/// the rubber band, the arrow keys) is pushed back into the model.
final class IconViewController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate, FocusableContent, ScrollStateful {
    private let context: PaneContext
    private let scrollView = NSScrollView()
    private let collectionView = IconCollectionView()
    private let flow = NSCollectionViewFlowLayout()
    private let message = NSTextField(labelWithString: "")
    private var entries: [FileEntry] = []
    private var indexByURL = EntryIndex([])
    private var counts = GridSummary.Counts([])
    /// How often the tiles were made anew, and how many were shown anew in place (tests).
    private var gridReloads = 0
    private var tileRefreshes = 0
    private var applyingModel = false
    private var loop: ObservationLoop?
    private var metrics = IconViewPreferences.shared.metrics
    private var childWatcher: ChildFolderWatcher?
    private var watchedFolder: URL?
    private var appliedFolder: URL?
    private var lastModelSelection: [URL] = []
    /// The model selected something new that is not listed yet, or not scrolled to.
    private var bringsSelectionIntoSight = false
    /// The selection as the user (not the model) last left it, and the two ends of the range ⇧ extends: where a plain click or
    /// ⌘-click landed (anchor) and where the range currently ends (focus).
    private var lastPushedSelection: [URL] = []
    private var anchorURL: URL?
    private var focusURL: URL?
    private let observers = ObserverBag()
    private let cutObservers = ObserverBag()
    private let axisObservers = ObserverBag()
    private var insetsObservation: NSKeyValueObservation?
    private var axisCheckScheduled = false
    /// How often the grid was found pushed off its axis and put back (the test driver).
    private(set) var axisRecoveries = 0
    private var bench: ScrollBench?
    /// The grid's header as the collection view currently shows it (it makes a new one when it reloads).
    private weak var header: IconSectionHeaderView?
    private var summary: String?
    private var sectionTitle: String?
    private var sort = SortSpec.default
    /// Back / Forward bring a folder back where it was left (N1); every other folder starts at the top.
    private var restoration = ScrollRestoration()
    /// That first scroll, while the grid has no room: a view made anew (another view was chosen, a search ended) is filled before it is laid out.
    private var waitingScroll: ScrollRestoration.Pending?
    /// How the tiles flow. Other columns (a terminal opens beside the pane, the preview, the window) or another icon size put every tile elsewhere.
    private struct Flow: Equatable {
        var columns: Int
        var cellHeight: CGFloat
    }
    private var flowSeen: Flow?
    /// The first selected tile, and could the user see it when they last scrolled or selected (with the tiles flowing like `flowSeen`)?
    private var firstSelected: Int?
    private var selectionIsInSight = false
    /// The tiles have just flowed, and the grid looks once more where it stands when the layout is over.
    private var looksAgain = false
    /// The name that is being edited, once the grid has taken its tile away: a field of its own at the same place in the grid (X28).
    private var tilelessName: (field: TileNameField, url: URL)?

    var focusTarget: NSView { collectionView }

    init(context: PaneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: setup

    override func loadView() {
        flow.scrollDirection = .vertical
        flow.minimumInteritemSpacing = IconGridMetrics.itemSpacing
        flow.minimumLineSpacing = IconGridMetrics.lineSpacing
        flow.sectionInset = NSEdgeInsets(top: 8, left: 12, bottom: 12, right: 12)
        flow.itemSize = metrics.cellSize(textHeight: IconItemView.textBlockHeight)

        collectionView.collectionViewLayout = flow
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.controlBackgroundColor]
        collectionView.register(IconItem.self, forItemWithIdentifier: IconItem.identifier)
        collectionView.register(
            IconSectionHeaderView.self, forSupplementaryViewOfKind: NSCollectionView.elementKindSectionHeader,
            withIdentifier: IconSectionHeaderView.identifier)
        flow.headerReferenceSize = NSSize(width: 0, height: IconSectionHeaderView.height)
        collectionView.headerParts = { [weak self] in self?.header?.accessibilityParts ?? [] }
        collectionView.setAccessibilityIdentifier("icon-grid")
        collectionView.setAccessibilityLabel(String(localized: "Files"))
        collectionView.menuProvider = { [weak self] hit in self?.contextMenu(hit) }
        collectionView.onOpen = { [weak self] in self?.openSelection() }
        collectionView.onSelectionChanged = { [weak self] in self?.pushSelection() }
        collectionView.onRangeClick = { [weak self] hit in self?.selectRange(to: hit.item) }
        collectionView.onPressed = { [weak self] hit, flags in self?.pressed(hit, flags) }
        collectionView.onExtend = { [weak self] direction in self?.extendSelection(direction) }
        collectionView.typeSelectEntries = { [weak self] in self?.entries ?? [] }  // X14
        collectionView.onTypeSelect = { [weak self] index in self?.typeSelect(index) }
        collectionView.touchesFile = { [weak self] path, band in self?.band(band, touches: path.item) ?? true }  // MS1
        collectionView.onNameLosesTile = { [weak self] tile in self?.nameLosesTile(tile) }
        collectionView.dragDrop = GridDragDrop(collectionView: collectionView, context: context) { [weak self] in self?.entries ?? [] }  // D1

        scrollView.documentView = collectionView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.automaticallyAdjustsContentInsets = true

        message.font = Metrics.bodyFont
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.lineBreakMode = .byWordWrapping
        message.maximumNumberOfLines = 3
        message.translatesAutoresizingMaskIntoConstraints = false
        message.isHidden = true
        message.setAccessibilityIdentifier("list-message")

        let root = NSView()
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scrollView)
        root.addSubview(message)
        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            message.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -40),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        loop = ObservationLoop { [weak self] in self?.applyModel() }
        watchAxis()
        FolderIconSurfaces.shared.register(self)  // X16
        cutObservers.add(
            NotificationCenter.default.addObserver(forName: ClipboardState.cutMarksDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    for case let item as IconItem in self.collectionView.visibleItems() { item.refreshCut() }
                }
            })
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        context.giveKeyboard(to: collectionView)
        IconViewProbe.current = self
        if let window = view.window {
            observers.removeAll()
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
                observers.add(
                    NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                        MainActor.assumeIsolated { self?.refreshSelectionLooks() }
                    })
            }
        }
    }

    // MARK: model → grid

    private func applyModel() {
        guard let pane = context.model.pane(context.paneID) else { return }
        let paneEntries = context.model.paneEntries(context.paneID)
        let newEntries = paneEntries.entries
        let loadState = paneEntries.loadState
        let selection = pane.selection
        let newMetrics = IconViewPreferences.shared.metrics
        applyingModel = true
        defer { applyingModel = false }
        restoration.folderChanged(to: pane.path, remembered: pane.rememberedScroll, viewMode: "icon")

        if newMetrics != metrics {
            metrics = newMetrics
            flow.itemSize = metrics.cellSize(textHeight: IconItemView.textBlockHeight)
            flow.invalidateLayout()
            for case let item as IconItem in collectionView.visibleItems() { item.update(metrics: metrics) }
        }
        if pane.path != watchedFolder {
            watch(pane.path)
            anchorURL = nil
            focusURL = nil
        }
        if selection != lastPushedSelection {
            // somebody else moved the selection (Up, ⌘A…): the next ⇧ range starts from where it ends
            lastPushedSelection = selection
            anchorURL = selection.last
            focusURL = selection.last
        }

        var reloaded = false
        let sameFolder = pane.path == appliedFolder
        let couldSee = selectionIsInSight && sameFolder && selection == lastModelSelection
        if !sameFolder { waitingScroll = nil }  // it was the folder's before
        appliedFolder = pane.path
        // The same files in the same order, and one was written to (an agent at work beside the icons): its own tile follows, in place. All of them
        // used to be made anew each time (X28). In a tab nobody sees they are made when it comes forward.
        let written = sameFolder && view.window?.isShown == true ? ListDiff.between(entries, newEntries, maxStretch: 0)?.changed : nil
        if let written, !written.isEmpty {
            entries = newEntries
            counts = GridSummary.Counts(entries)
            for index in written {
                guard let item = collectionView.item(at: IndexPath(item: index, section: 0)) as? IconItem else { continue }  // out of sight
                item.refresh(with: entries[index])
                tileRefreshes += 1
            }
        } else if newEntries != entries {
            entries = newEntries
            indexByURL = paneEntries.index
            counts = GridSummary.Counts(entries)
            gridReloads += 1
            let renaming = InlineRename.suspend(in: collectionView)  // a rename in progress survives the reload (F1)
            collectionView.reloadData()
            if let renaming {
                collectionView.layoutSubtreeIfNeeded()
                goOnRenaming(renaming)
            }
            reloaded = true
        }

        // the header: "4 folders · 5 files", the sort pull-down, the section's title
        sort = pane.sort
        switch loadState {
        case .failed: summary = nil
        case .loading where newEntries.isEmpty: summary = nil
        default: summary = GridSummary.text(counts, groups: IconViewSeams.groupCount?(pane) ?? 0)
        }
        sectionTitle = entries.isEmpty ? nil : String(localized: "Folders and files")
        if let header { fill(header) }

        // the items the model selects → the grid. What was not selected before is brought into sight as soon as it is listed (a new folder, a
        // paste): not what the user picked here, and not when a file of the selection only went away while they had scrolled elsewhere (X28)
        let wanted = Set(selection.compactMap { indexByURL[$0] }.map { IndexPath(item: $0, section: 0) })
        let first = wanted.min()
        if selection != lastModelSelection {
            let isNew = first.map { !lastModelSelection.contains(entries[$0.item].url) } ?? !selection.isEmpty
            bringsSelectionIntoSight = isNew && wanted != collectionView.selectionIndexPaths
        }
        if reloaded || wanted != collectionView.selectionIndexPaths { collectionView.selectionIndexPaths = wanted }
        if bringsSelectionIntoSight, let first {
            bringsSelectionIntoSight = false
            if !restoration.isPending { bringIntoSight(first.item) }
        } else if reloaded, couldSee, let first, first.item != firstSelected, !restoration.isPending {
            bringIntoSight(first.item)  // files came or went before it, and it is on another row
        }
        lastModelSelection = selection
        firstSelected = first?.item
        if let step = restoration.settle(rowsAreIn: loadState != .loading || !newEntries.isEmpty) {
            if currentFlow == nil {
                waitingScroll = step
                flowSeen = nil  // whatever columns the grid gets: that is when it is scrolled
            } else {
                waitingScroll = nil
                applyScroll(step)
            }
        }
        tilesMayHaveFlowed()  // the icon size
        lookWhatIsInSight()

        switch loadState {
        case .failed(let text, _):
            message.stringValue = text
            message.isHidden = false
        case .loaded where entries.isEmpty:
            message.stringValue = String(localized: "This folder is empty")
            message.isHidden = false
        default:
            message.isHidden = true
        }
    }

    // MARK: scroll memory (N1)

    /// The top edge of what the user sees, in the grid's coordinates (the content starts under the toolbar's inset).
    private var visibleTop: CGFloat { scrollView.contentView.bounds.origin.y + scrollView.contentInsets.top }

    /// Where the grid is scrolled: the first tile of the top row in view and how far its top lies below the top edge (the model
    /// keeps it with the history entry as the pane leaves the folder). An anchor, not a bare offset: the folder may have gained
    /// or lost items, or tiles a different size, by the time Back brings it again.
    func saveScrollState() -> ScrollState? {
        guard watchedFolder == context.pane.path else { return nil }
        if case .state(let saved) = waitingScroll { return saved }  // never got to where it was left
        guard !entries.isEmpty, currentFlow != nil else { return nil }
        let clip = scrollView.contentView
        let top = visibleTop
        let seen = NSRect(x: 0, y: top, width: collectionView.bounds.width, height: max(1, clip.bounds.height - scrollView.contentInsets.top))
        let tiles = (flow.layoutAttributesForElements(in: seen)).filter {
            $0.representedElementCategory == .item && $0.frame.maxY > top && ($0.indexPath?.item ?? Int.max) < entries.count
        }
        guard let first = tiles.min(by: { ($0.indexPath?.item ?? 0) < ($1.indexPath?.item ?? 0) }), let index = first.indexPath?.item else {
            return ScrollState(viewMode: "icon", anchor: nil, offset: 0, y: clip.bounds.origin.y)
        }
        return ScrollState(viewMode: "icon", anchor: entries[index].url, offset: first.frame.minY - top, y: clip.bounds.origin.y)
    }

    private func applyScroll(_ step: ScrollRestoration.Pending) {
        collectionView.layoutSubtreeIfNeeded()  // the tiles of a grid that was just reloaded have no frames until it is laid out
        let insetTop = scrollView.contentInsets.top
        switch step {
        case .top:
            scrollTo(originY: -insetTop)
            if let first = collectionView.selectionIndexPaths.min() { bringIntoSight(first.item) }  // Up: the folder we came from
        case .state(let saved):
            var originY = saved.y
            if let anchor = saved.anchor, let index = indexByURL[anchor],
                let tile = flow.layoutAttributesForItem(at: IndexPath(item: index, section: 0))
            {
                originY = tile.frame.minY - saved.offset - insetTop
            }
            scrollTo(originY: originY)
        }
    }

    private func scrollTo(originY: CGFloat) {
        let clip = scrollView.contentView
        let maxY = max(-scrollView.contentInsets.top, collectionView.frame.height + scrollView.contentInsets.bottom - clip.bounds.height)
        clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: min(max(originY, -scrollView.contentInsets.top), maxY)))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Scroll no further than it takes to see the whole tile at `index`. Not `scrollToItems(at:scrollPosition: .nearestVerticalEdge)`: on
    /// macOS 27.2 it does nothing at all (measured; `.bottom` and `.centeredVertically` do scroll), so the name that was typed, a new
    /// folder, a paste and the folder ⌘↑ comes from were selected out of sight, and a new folder's name never opened (X28).
    private func bringIntoSight(_ index: Int) {
        collectionView.layoutSubtreeIfNeeded()  // the tiles of a grid that was just reloaded have no frames until it is laid out
        guard index >= 0, index < entries.count, let tile = flow.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame,
            let first = flow.layoutAttributesForItem(at: IndexPath(item: 0, section: 0))?.frame
        else { return }
        let bottom = scrollView.contentView.bounds.maxY - scrollView.contentInsets.bottom
        guard let top = GridScroll.top(
            toShow: (tile.minY, tile.maxY), seen: (visibleTop, bottom), margin: flow.minimumLineSpacing / 2, isFirstRow: tile.minY < first.maxY)
        else { return }
        scrollTo(originY: top - scrollView.contentInsets.top)
        collectionView.layoutSubtreeIfNeeded()  // the tile is there when this returns: its name may be about to be edited
    }

    // MARK: the selected tile stays in sight

    /// `nil` while the grid has no room for a tile: it is not laid out yet, or its insets are wider than the pane for a moment (X24).
    private var currentFlow: Flow? {
        let clip = scrollView.contentView.bounds, insets = scrollView.contentInsets
        guard clip.width - insets.left - insets.right >= metrics.cellWidth, clip.height - insets.top - insets.bottom > 0 else { return nil }
        let columns = metrics.columnCount(
            forWidth: collectionView.bounds.width, spacing: flow.minimumInteritemSpacing, inset: flow.sectionInset.left)
        return Flow(columns: columns, cellHeight: flow.itemSize.height)
    }

    /// The tiles have moved to other rows, and the one the user had selected and was looking at would be somewhere else: go along with it (X28).
    /// The first time round, the scroll that waited for the grid to have its size.
    private func tilesMayHaveFlowed() {
        guard let now = currentFlow, now != flowSeen else { return }
        flowSeen = now
        guard waitingScroll != nil || selectionIsInSight else { return }
        goAlong()
        // Once more when the layout is over: the insets come in a second round of it, and with them the columns the grid keeps.
        guard !looksAgain else { return }
        looksAgain = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            looksAgain = false
            goAlong()
            waitingScroll = nil
            lookWhatIsInSight()
        }
    }

    private func goAlong() {
        if let waitingScroll { applyScroll(waitingScroll) } else if let firstSelected { bringIntoSight(firstSelected) }
    }

    /// Called for every step of a scroll, so it asks for one tile only — and not while the tiles are on the move: then what was seen before counts.
    private func lookWhatIsInSight() {
        guard !looksAgain, let flowSeen, flowSeen == currentFlow else { return }
        guard let firstSelected, firstSelected < entries.count,
            let tile = flow.layoutAttributesForItem(at: IndexPath(item: firstSelected, section: 0))?.frame
        else {
            selectionIsInSight = false
            return
        }
        // while the pane is put into another place of the split, the layout answers with empty frames
        guard tile.height > 0 else { return }
        selectionIsInSight = tile.midY > visibleTop && tile.midY < scrollView.contentView.bounds.maxY - scrollView.contentInsets.bottom
    }

    // MARK: the grid never sits sideways

    /// The grid scrolls up and down only: its left edge belongs at the left edge of what the scroll view shows (`-contentInsets.left`:
    /// the content runs under the floating sidebar) and the grid itself at 0 in the scroll view.
    ///
    /// AppKit can break that for good. While the window's chrome moves — a terminal opens as the preview pane slides away, a pane is
    /// taken out of one split and put into another — a pane can for a moment have safe-area insets WIDER than itself (measured in the
    /// owner's log: a pane 766 pt wide with insets of 210 and 1,236). The collection view then gives itself a frame thousands of points
    /// to the left, and when the insets are sane again it takes its right width back but stays out there: the right height (so the
    /// scroll bar looks fine), no tile on screen, and none in the accessibility tree — until the view is made anew. So whenever the
    /// grid's frame, the visible part or the insets change, it is looked at once the moment has passed and put back.
    private func watchAxis() {
        let clip = scrollView.contentView
        collectionView.postsFrameChangedNotifications = true
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        let center = NotificationCenter.default
        for (name, object) in [
            (NSView.frameDidChangeNotification, collectionView as NSView), (NSView.boundsDidChangeNotification, clip as NSView),
            (NSView.frameDidChangeNotification, clip as NSView),
        ] {
            axisObservers.add(
                center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.axisMayHaveMoved()
                        self?.lookWhatIsInSight()
                    }
                })
        }
        insetsObservation = scrollView.observe(\.contentInsets) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.axisMayHaveMoved() }
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        axisMayHaveMoved()
        tilesMayHaveFlowed()
        placeTilelessName()
    }

    /// `nil` while the insets leave the grid no room at all (the impossible moment itself: nothing to put right yet).
    private var isOffAxis: Bool? {
        let clip = scrollView.contentView
        let insets = scrollView.contentInsets
        guard clip.bounds.width > 0, insets.left + insets.right < clip.bounds.width else { return nil }
        return abs(collectionView.frame.origin.x) > 0.5 || abs(clip.bounds.origin.x + insets.left) > 0.5
    }

    private func axisMayHaveMoved() {
        guard !axisCheckScheduled, isOffAxis != false else { return }
        axisCheckScheduled = true
        // after the layout pass that is under way: moving the grid from inside it would start another
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            axisCheckScheduled = false
            putBackOnAxis()
        }
    }

    private func putBackOnAxis() {
        guard isOffAxis == true else { return }
        let clip = scrollView.contentView
        collectionView.setFrameOrigin(NSPoint(x: 0, y: 0))
        let top = -scrollView.contentInsets.top
        let bottom = max(top, collectionView.frame.height + scrollView.contentInsets.bottom - clip.bounds.height)
        clip.scroll(to: NSPoint(x: -scrollView.contentInsets.left, y: min(max(clip.bounds.origin.y, top), bottom)))
        scrollView.reflectScrolledClipView(clip)
        flow.invalidateLayout()
        collectionView.needsLayout = true
        axisRecoveries += 1
    }

    private func refreshSelectionLooks() {
        for case let item as IconItem in collectionView.visibleItems() { item.refreshSelection() }
    }

    // MARK: item counts follow the folder

    /// Watch the folder for changes inside its sub-folders, so "N items" under a folder tile follows a file that is created or
    /// removed in it. (A brand-new stream is blind until it is live, so the visible counts are checked once more shortly after.)
    private func watch(_ folder: URL) {
        watchedFolder = folder
        childWatcher = ChildFolderWatcher(folder: folder) { [weak self] names in
            self?.recount(names: names)
        }
        Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(DirectoryVerify.delayMilliseconds + 100))
            self?.recount(names: nil)
            FolderIcons.shared.verifyChildren(of: folder)  // X16: a child that changed before the stream was live
        }
    }

    private func recount(names: Set<String>?) {
        // something happened directly inside these folders: a custom icon may have been set or removed (an `Icon\r` file in it)
        if let names {
            let folder = watchedFolder ?? context.pane.path
            let prefix = folder.path == "/" ? "/" : folder.path + "/"
            for name in names { BakedIcons.shared.invalidate(path: prefix + name) }  // (not through a `URL`: that asks the disk about every name)
            FolderIcons.shared.childrenChanged(in: folder, names: names)  // X16: a paper sheet comes or goes
        }
        for case let item as IconItem in collectionView.visibleItems() {
            guard let entry = item.entry, entry.isDirectoryOnDisk else { continue }
            guard names == nil || names?.contains(entry.name) == true else { continue }
            if names != nil { item.refreshIcon() }
            if entry.isDirectory { item.loadCount() }
        }
    }

    // MARK: the header

    private func fill(_ header: IconSectionHeaderView) {
        header.bar.show(summary: summary)
        header.bar.show(sort: sort)
        header.show(title: sectionTitle)
        header.bar.onCommand = { [weak self] id in
            guard let self else { return }
            CommandDispatcher.shared.run(commandID: id, in: self.context.window.commandContext(paneID: self.context.paneID))
        }
        if !header.accessoriesAdded {
            header.accessoriesAdded = true
            for make in IconViewSeams.headerAccessories { header.bar.addAccessory(make(context)) }
        }
    }

    func collectionView(
        _ collectionView: NSCollectionView, viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind, at indexPath: IndexPath
    ) -> NSView {
        // the header is the only supplementary view; AppKit also asks for its drop-gap indicator (a drag proposing "before" an item —
        // D1 does so in an empty grid). Answering that with a header view made the app die in the layer display (SIGSEGV, D1's review)
        guard kind == NSCollectionView.elementKindSectionHeader else { return NSView() }
        let view = collectionView.makeSupplementaryView(ofKind: kind, withIdentifier: IconSectionHeaderView.identifier, for: indexPath)
        if let made = view as? IconSectionHeaderView {
            header = made
            fill(made)
        }
        return view
    }

    // MARK: grid → model

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        if !applyingModel { pushSelection() }
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        if !applyingModel { pushSelection() }
    }

    // A rubber band's own answer is every cell it touches; only the files whose icon or name it touches are selected (or, with
    // ⌘, toggled off) — the collection view asks here once, when the button comes up (MS1).
    func collectionView(_ collectionView: NSCollectionView, shouldSelectItemsAt indexPaths: Set<IndexPath>) -> Set<IndexPath> {
        guard self.collectionView.bandRect != nil else { return indexPaths }  // ⌘A over 100,000 items costs nothing here
        return indexPaths.filter { self.collectionView.bandTouches($0) }
    }

    func collectionView(_ collectionView: NSCollectionView, shouldDeselectItemsAt indexPaths: Set<IndexPath>) -> Set<IndexPath> {
        guard self.collectionView.bandRect != nil else { return indexPaths }  // ⌘A over 100,000 items costs nothing here
        return indexPaths.filter { self.collectionView.bandTouches($0) }
    }

    private func pushSelection() {
        let urls = collectionView.selectionIndexPaths.sorted().compactMap { $0.item < entries.count ? entries[$0.item].url : nil }
        lastPushedSelection = urls
        if urls.count == 1 {
            anchorURL = urls[0]
            focusURL = urls[0]
        }
        context.model.setSelection(context.paneID, urls)
        context.model.activatePane(context.paneID)
    }

    /// Does a rubber band touch the icon or the name of the tile at `index`? Asked of the layout, not of a tile: a tile the
    /// band has scrolled away from has no view (MS1).
    private func band(_ band: NSRect, touches index: Int) -> Bool {
        guard index < entries.count, let frame = flow.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame else { return true }
        return metrics.band(
            band, touchesCell: frame, textWidth: IconItemView.singleLineWidth(entries[index].name), lineHeight: IconItemView.nameLineHeight)
    }

    /// A press handled by the collection view: a ⌘-click that added an item makes it the anchor of the next ⇧ range.
    private func pressed(_ hit: IndexPath?, _ flags: NSEvent.ModifierFlags) {
        guard let hit, hit.item < entries.count, collectionView.selectionIndexPaths.contains(hit) else { return }
        anchorURL = entries[hit.item].url
        focusURL = anchorURL
    }

    /// Select the tiles between the anchor and `index`, both included (⇧-click, ⇧ + arrow).
    private func selectRange(to index: Int) {
        guard index >= 0, index < entries.count else { return }
        let from = anchorURL.flatMap { indexByURL[$0] } ?? collectionView.selectionIndexPaths.min()?.item ?? index
        collectionView.selectionIndexPaths = Set(GridSelection.range(from: from, to: index).map { IndexPath(item: $0, section: 0) })
        let anchor = anchorURL ?? entries[from].url
        pushSelection()
        anchorURL = anchor
        focusURL = entries[index].url
    }

    /// Typing a name (X14): the item it picks is the only one selected — through the model, like a click — becomes the ⇧ anchor
    /// and is scrolled into view.
    private func typeSelect(_ index: Int) {
        guard index >= 0, index < entries.count else { return }
        let path = IndexPath(item: index, section: 0)
        collectionView.selectionIndexPaths = [path]
        pushSelection()
        bringIntoSight(index)
    }

    private func extendSelection(_ direction: GridSelection.Direction) {
        guard !entries.isEmpty else { return }
        let focus = focusURL.flatMap { indexByURL[$0] } ?? collectionView.selectionIndexPaths.max()?.item ?? 0
        let columns = metrics.columnCount(
            forWidth: collectionView.bounds.width, spacing: flow.minimumInteritemSpacing, inset: flow.sectionInset.left)
        let index = GridSelection.move(focus, direction, count: entries.count, columns: columns)
        selectRange(to: index)
        bringIntoSight(index)  // (a ⇧-click never scrolls: its tile is under the pointer)
    }

    // MARK: rename in place (F1's seam)

    /// The grid takes the tile away whose name is being edited: the user has scrolled on to look something up, or the pane got wider and the
    /// tiles flowed into other columns. The editing goes on, as in the other views: it used to save the half typed name, and the rest of the
    /// letters and Return went to another file (X28).
    private func nameLosesTile(_ tile: IconItemView) {
        guard let renaming = InlineRename.suspend(in: tile) else { return }
        DispatchQueue.main.async { [weak self] in  // the grid is in the middle of its layout
            guard let self, view.window != nil else { return InlineRename.leave(renaming) }
            goOnRenaming(renaming)
        }
    }

    /// In the tile that shows the file now, else (it is out of sight) in a field of its own where that tile would be.
    private func goOnRenaming(_ renaming: InlineRename.Suspended) {
        guard renaming.isWaiting else { return }  // the user went elsewhere in that turn, and the name was kept
        tilelessName?.field.removeFromSuperview()
        tilelessName = nil
        let url = renaming.url.fileNormalized
        if let field = nameField(for: url), field.window != nil { return InlineRename.resume(renaming, on: field) }
        guard indexByURL[url] != nil else { return InlineRename.resume(renaming, on: nil) }  // the file is gone
        let field = TileNameField(wrappingLabelWithString: "")
        field.font = IconItemView.nameFont
        field.alignment = .center
        field.onEditingEnded = { [weak self, weak field] in
            field?.removeFromSuperview()
            if let self, tilelessName?.field === field { tilelessName = nil }
        }
        tilelessName = (field, url)
        collectionView.addSubview(field)
        placeTilelessName()
        InlineRename.resume(renaming, on: field)
    }

    private func placeTilelessName() {
        guard let (field, url) = tilelessName, let index = indexByURL[url],
            let cell = flow.layoutAttributesForItem(at: IndexPath(item: index, section: 0))?.frame, cell.height > 0
        else { return }
        field.frame = IconItemView.nameFrame(of: entries[index].name, inCell: cell, metrics: metrics)
    }

    /// The label that shows `url`'s name, if its tile is on screen.
    private func nameField(for url: URL) -> NSTextField? {
        guard let index = indexByURL[url.fileNormalized] else { return nil }
        return (collectionView.item(at: IndexPath(item: index, section: 0)) as? IconItem)?.tile.nameLabel
    }

    private func beginRename(_ url: URL, attemptsLeft: Int) {
        guard let index = indexByURL[url.fileNormalized] else {
            // the item was only just created and the listing is still catching up
            guard attemptsLeft > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.beginRename(url, attemptsLeft: attemptsLeft - 1) }
            return
        }
        bringIntoSight(index)
        guard let field = nameField(for: url) else {
            // its tile comes with the next layout
            guard attemptsLeft > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.beginRename(url, attemptsLeft: attemptsLeft - 1) }
            return
        }
        InlineRename.begin(field: field, entry: entries[index], restoreFocus: collectionView, context: context)
    }

    private func openSelection() {
        pushSelection()
        CommandDispatcher.shared.run(commandID: "file.open", in: context.window.commandContext(paneID: context.paneID))
    }

    private func contextMenu(_ hit: IndexPath?) -> NSMenu? {
        ContextMenuBuilder.menu(for: context.window.commandContext(paneID: context.paneID))
    }

    // MARK: data source

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { entries.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: IconItem.identifier, for: indexPath)
        if let icon = item as? IconItem, indexPath.item < entries.count {
            icon.configure(with: entries[indexPath.item], metrics: metrics, scale: backingScale)
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
        (item as? IconItem)?.stopWork()
    }

    private var backingScale: CGFloat { view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    // MARK: test and benchmark support

    /// What a test may look at: the size, the layout and the tiles on screen.
    func snapshot() -> [String: Any] {
        let visible = collectionView.visibleItems().compactMap { $0 as? IconItem }.sorted { $0.view.frame.minY != $1.view.frame.minY ? $0.view.frame.minY < $1.view.frame.minY : $0.view.frame.minX < $1.view.frame.minX }
        let tiles: [[String: Any]] = visible.prefix(120).compactMap { item in
            guard let entry = item.entry else { return nil }
            var tile: [String: Any] = [
                "path": entry.url.path, "name": entry.name, "info": item.infoText, "hasThumbnail": item.thumbnail != nil,
                "x": item.view.frame.minX, "y": item.view.frame.minY, "width": item.view.frame.width, "height": item.view.frame.height,
                "iconWidth": item.tile.iconRect.width, "label": item.tile.nameLabel.stringValue,
                "badge": item.tile.showsBadge ? (item.tile.badgeText ?? "") : "", "dimmed": item.tile.isCutLook,
                "labelLines": Int(round(item.tile.nameLabel.frame.height / IconItemView.nameLineHeight)),
            ]
            if let t = item.thumbnail {
                tile["thumbnailExact"] = item.thumbnailIsExact
                tile["thumbnailPixels"] = [t.cgImage.width, t.cgImage.height]
                tile["thumbnailAspect"] = t.contentAspect
            }
            return tile
        }
        let clip = scrollView.contentView
        return [
            "iconSize": metrics.iconSize, "cellWidth": metrics.cellWidth, "cellHeight": flow.itemSize.height,
            "columns": metrics.columnCount(forWidth: collectionView.bounds.width, spacing: flow.minimumInteritemSpacing, inset: flow.sectionInset.left),
            "entries": entries.count, "visibleTiles": visible.count, "tilesWithThumbnail": visible.filter { $0.thumbnail != nil }.count,
            "scrollX": clip.bounds.origin.x, "contentWidth": collectionView.frame.width, "viewportWidth": clip.bounds.width,
            "insetLeft": scrollView.contentInsets.left, "insetRight": scrollView.contentInsets.right,
            "gridX": collectionView.frame.origin.x, "axisRecoveries": axisRecoveries,
            "scrollY": clip.bounds.origin.y, "insetTop": scrollView.contentInsets.top, "insetBottom": scrollView.contentInsets.bottom, "contentHeight": collectionView.frame.height, "viewportHeight": clip.bounds.height,
            "tiles": tiles, "countsPerformed": FolderItemCounts.shared.countsPerformed, "iconBakes": BakedIcons.shared.bakes + FolderIcons.shared.arrivals,  // X16: a real folder's icon is read by Quick Look now
            "summary": summary ?? "", "sortTitle": GridSort.title(for: sort), "sectionTitle": sectionTitle ?? "",
            "headerShown": header?.window != nil, "reloads": gridReloads, "refreshes": tileRefreshes,
            "bench": bench?.json ?? [:] as [String: Any],
        ]
    }

    /// Scroll the grid from top to bottom at `speed` points per second and record how evenly the frames came (e2e only). The
    /// frames are the display's (a display link); a display that is asleep or a window that is covered never ticks one, so after
    /// a second and a half without a tick the scroll is driven by a 60 Hz timer instead and says so (`source`).
    func startScrollBench(speed: CGFloat) {
        guard bench?.isRunning != true else { return }
        let b = ScrollBench(speed: speed)
        bench = b
        scrollView.contentView.scroll(to: NSPoint(x: -scrollView.contentInsets.left, y: -scrollView.contentInsets.top))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        let link = collectionView.displayLink(target: self, selector: #selector(benchTick(_:)))
        b.link = link
        link.add(to: .main, forMode: .common)
        Task { [weak self, weak b] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self, let b, b.isRunning, b.frameCount == 0 else { return }
            b.link?.invalidate()
            b.link = nil
            b.source = "timer"
            b.timer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let b = self.bench else { return }
                    guard b.isRunning else { b.timer?.invalidate(); return }
                    self.benchStep(b, timestamp: ProcessInfo.processInfo.systemUptime, nominal: 1.0 / 60)
                    if !b.isRunning { b.timer?.invalidate() }
                }
            }
        }
    }

    @objc private func benchTick(_ link: CADisplayLink) {
        guard let b = bench, b.isRunning else { link.invalidate(); return }
        benchStep(b, timestamp: link.timestamp, nominal: link.targetTimestamp - link.timestamp)
        if !b.isRunning { link.invalidate() }
    }

    private func benchStep(_ b: ScrollBench, timestamp: CFTimeInterval, nominal: Double) {
        let clip = scrollView.contentView
        let maxY = max(-scrollView.contentInsets.top, collectionView.frame.height + scrollView.contentInsets.bottom - clip.bounds.height)
        let y = b.advance(to: timestamp, nominal: nominal, from: clip.bounds.origin.y, maxY: maxY)
        clip.scroll(to: NSPoint(x: -scrollView.contentInsets.left, y: y))
        scrollView.reflectScrolledClipView(clip)
    }

    /// The tile whose name is being edited is scrolled away and `then` happens in the same turn, before the grid has gone on with the name
    /// (e2e only). Answers whether the name was parked at that moment.
    func scrollAway(then: () -> Void) -> Bool {
        let wasEditing = InlineRename.testState != nil
        scroll(toEnd: true)
        collectionView.layoutSubtreeIfNeeded()
        let isParked = wasEditing && InlineRename.current != nil && InlineRename.testState == nil
        then()
        return isParked
    }

    /// Jump to the end / the start of the folder (e2e only).
    func scroll(toEnd: Bool) {
        let clip = scrollView.contentView
        let y = toEnd ? max(-scrollView.contentInsets.top, collectionView.frame.height + scrollView.contentInsets.bottom - clip.bounds.height) : -scrollView.contentInsets.top
        clip.scroll(to: NSPoint(x: -scrollView.contentInsets.left, y: y))
        scrollView.reflectScrolledClipView(clip)
    }
}

extension IconViewController: RenameableContent {
    /// Edit the name of the entry at `url` on its tile: the name label becomes the editable field (`InlineRename`).
    func beginRename(_ url: URL) { beginRename(url, attemptsLeft: 40) }
}

// MARK: folder icons (X16)

extension IconViewController: FolderIconSurface {
    /// The grid already runs a `ChildFolderWatcher` on its folder (for the item counts) and reports what it hears to `FolderIcons`.
    var folderIconParents: [URL] { [] }

    var folderIconPoints: CGFloat { metrics.iconSize }

    var shownFolderIcons: [(path: String, image: NSImage?)] {
        collectionView.visibleItems().compactMap { $0 as? IconItem }.filter { $0.entry.map { FolderIcons.shared.applies(to: $0) } ?? false }
            .map { ($0.entry!.url.path, $0.tile.shownImage) }
    }

    func folderIconsChanged(_ paths: Set<String>) {
        for case let item as IconItem in collectionView.visibleItems() {
            if let entry = item.entry, paths.contains(entry.url.path) { item.refreshIcon() }
        }
    }
}
