import AppKit
import QuartzCore
import SuperExplorerCore

/// The gallery view of one pane — Finder's: a big preview of the selected item over a strip of thumbnails.
///
/// - **The strip** is an `NSCollectionView` with a horizontal flow layout (one size for every tile ⇒ O(1) layout, only the tiles on
///   screen exist, so 5,000 pictures cost a screenful). The selected tile is kept in the middle: the strip's first and last tiles
///   are inset so that any of them can sit there (`GalleryLayout`).
/// - **The preview** shows the item last clicked or stepped to (several selected: the strip shows them all, the preview that one).
///   Its picture is made off the main thread (`GalleryPreviewLoader`) and the request is cancelled when the user steps on.
/// - Like the list and the icon grid the model is the source of truth: entries and selection are pushed into the view when the
///   model changes, and what the user does in the strip (click, ⌘ / ⇧, ← →) is pushed back into the model.
final class GalleryViewController: NSViewController, NSCollectionViewDataSource, NSCollectionViewDelegate, FocusableContent {
    /// What identifies the picture on show: the file as it is now. A change of it (an edit) makes a new picture.
    private struct PreviewKey: Equatable {
        let url: URL
        let modified: Date?
        let size: Int64?
        init(_ entry: FileEntry) {
            url = entry.url
            modified = entry.modified
            size = entry.size
        }
    }

    /// How long the previous picture stays on screen while the next one is made: a step through a folder of photos shows one
    /// picture after the other, not a file icon between every two.
    private static let graceMilliseconds = 140

    private let context: PaneContext
    private let root = GalleryBackgroundView()
    private let preview = GalleryPreviewView()
    private let caption = GalleryCaptionView()
    private let separator = NSBox()
    private let scrollView = GalleryScrollView()
    private let collectionView = GalleryStripView()
    private let flow = NSCollectionViewFlowLayout()
    private let message = NSTextField(labelWithString: "")

    private var entries: [FileEntry] = []
    private var indexByURL = EntryIndex([])
    /// How often the strip's tiles were made anew, and how many were shown anew in place (tests).
    private var stripReloads = 0
    private var tileRefreshes = 0
    private var applyingModel = false
    private var loop: ObservationLoop?
    /// The selection as the user (not the model) last left it, the start of the range ⇧ extends, and the item last clicked or
    /// stepped to — the one the preview shows.
    private var lastPushedSelection: [URL] = []
    private var anchorURL: URL?
    private var focusURL: URL?
    private var watchedFolder: URL?
    /// The folder's first listing has been seen and what to select in it decided (once per folder: a user who deselects stays so).
    private var settled = false

    private var previewURL: URL?
    private var previewKey: PreviewKey?
    /// Where the item on show was in the list, to select the one that takes its place when it goes.
    private var previewIndex: Int?
    /// The item the strip was last centred on, where it was in the list and the offset that gave: a listing that moves the item
    /// (a file arrives before it) centres it again only when the user had not scrolled the strip away meanwhile.
    private var lastCenteredURL: URL?
    private var lastCenteredIndex: Int?
    private var lastCenteredOffset: CGFloat?
    private var appliedInset: CGFloat = -1
    private var loadTask: Task<Void, Never>?
    private var prefetchTask: Task<Void, Never>?
    private var countTask: Task<Void, Never>?
    private var graceWork: DispatchWorkItem?
    private var resizeWork: DispatchWorkItem?
    private var centerWork: DispatchWorkItem?
    /// The box (points) the picture on show was asked for, to ask again only when the area really changed.
    private var loadedBox: CGSize = .zero
    private var folderCount: (url: URL, count: Int)?
    private let observers = ObserverBag()
    private let cutObservers = ObserverBag()
    private var bench: ScrollBench?

    var focusTarget: NSView { collectionView }

    init(context: PaneContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: setup

    override func loadView() {
        flow.scrollDirection = .horizontal
        flow.itemSize = NSSize(width: GalleryLayout.itemSide, height: GalleryLayout.itemSide)
        flow.minimumLineSpacing = GalleryLayout.itemSpacing
        flow.minimumInteritemSpacing = 1000  // one row, whatever the strip's height
        flow.sectionInset = NSEdgeInsets(top: GalleryLayout.stripPadding, left: 0, bottom: GalleryLayout.stripPadding, right: 0)

        collectionView.collectionViewLayout = flow
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.isSelectable = true
        collectionView.allowsMultipleSelection = true
        collectionView.allowsEmptySelection = true
        collectionView.backgroundColors = [.clear]
        collectionView.register(GalleryItem.self, forItemWithIdentifier: GalleryItem.identifier)
        collectionView.setAccessibilityIdentifier("gallery.strip")
        collectionView.setAccessibilityLabel(String(localized: "Files"))
        collectionView.menuProvider = { [weak self] _ in self?.contextMenu() }
        collectionView.onOpen = { [weak self] in self?.openSelection() }
        collectionView.onSelectionChanged = { [weak self] in self?.pushSelection() }
        collectionView.onRangeClick = { [weak self] hit in self?.selectRange(to: hit.item) }
        collectionView.onPressed = { [weak self] hit, _ in self?.pressed(hit) }
        collectionView.onExtend = { [weak self] direction in self?.extendSelection(direction) }
        collectionView.typeSelectEntries = { [weak self] in self?.entries ?? [] }  // X14
        collectionView.onTypeSelect = { [weak self] index in self?.typeSelect(index) }
        collectionView.dragDrop = GalleryDragDrop(collectionView: collectionView, context: context) { [weak self] in self?.entries ?? [] }  // D2

        scrollView.documentView = collectionView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false  // and it stays off: see `GalleryScrollView`
        scrollView.horizontalScrollElasticity = .allowed
        scrollView.verticalScrollElasticity = .none
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsetsZero
        scrollView.setAccessibilityLabel(String(localized: "Thumbnails"))

        preview.menuProvider = { [weak self] in self?.contextMenu() }
        preview.onOpen = { [weak self] in self?.openSelection() }
        preview.onBoxChanged = { [weak self] in self?.previewAreaChanged() }
        preview.dragOut = PreviewDragOut(view: preview) { [weak self] in self?.previewDragEntries() ?? [] }  // D2
        root.dropZone = GalleryDropZone(host: root, context: context)  // D2
        caption.menuProvider = { [weak self] in self?.contextMenu() }
        separator.boxType = .separator

        message.font = Metrics.bodyFont
        message.textColor = .secondaryLabelColor
        message.alignment = .center
        message.lineBreakMode = .byWordWrapping
        message.maximumNumberOfLines = 3
        message.isHidden = true
        message.setAccessibilityIdentifier("list-message")
        message.cell?.setAccessibilityIdentifier("list-message")  // a label's accessibility element is its cell

        root.setAccessibilityIdentifier("gallery")
        for v in [preview, caption, separator, scrollView, message] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            root.addSubview(v)
        }
        let guide = root.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: guide.topAnchor),
            preview.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            preview.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            caption.topAnchor.constraint(equalTo: preview.bottomAnchor),
            caption.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            caption.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            caption.heightAnchor.constraint(equalToConstant: GalleryCaptionView.height),
            separator.topAnchor.constraint(equalTo: caption.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: separator.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scrollView.heightAnchor.constraint(equalToConstant: GalleryLayout.stripHeight),
            scrollView.bottomAnchor.constraint(equalTo: guide.bottomAnchor),
            message.centerXAnchor.constraint(equalTo: preview.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: preview.centerYAnchor),
            message.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -40),
        ])
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        loop = ObservationLoop { [weak self] in self?.applyModel() }
        FolderIconSurfaces.shared.register(self)  // X16
        cutObservers.add(
            NotificationCenter.default.addObserver(forName: ClipboardState.cutMarksDidChange, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshCutLooks() }
            })
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        context.giveKeyboard(to: collectionView)
        GalleryProbe.current = self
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

    override func viewDidLayout() {
        super.viewDidLayout()
        refreshInset()
    }

    deinit {
        MainActor.assumeIsolated {
            loadTask?.cancel()
            prefetchTask?.cancel()
            countTask?.cancel()
            graceWork?.cancel()
            resizeWork?.cancel()
            centerWork?.cancel()
        }
    }

    // MARK: model → view

    private func applyModel() {
        guard let pane = context.model.pane(context.paneID) else { return }
        let paneEntries = context.model.paneEntries(context.paneID)
        let newEntries = paneEntries.entries
        let loadState = paneEntries.loadState
        var selection = pane.selection
        applyingModel = true
        defer { applyingModel = false }

        let sameFolder = pane.path == watchedFolder
        if !sameFolder {
            watchedFolder = pane.path
            settled = false
            anchorURL = nil
            focusURL = nil
        }
        if selection != lastPushedSelection {
            // somebody else moved the selection (Up, ⌘A, a new folder…): the preview shows its last item again
            lastPushedSelection = selection
            anchorURL = selection.last
            focusURL = nil
        }

        var reloaded = false
        // the same files in the same order, and one was written to: its own tile follows, in place (as in the icon grid, X28)
        let written = sameFolder && view.window?.isShown == true ? ListDiff.between(entries, newEntries, maxStretch: 0)?.changed : nil
        if let written, !written.isEmpty {
            entries = newEntries
            for index in written {
                guard let item = collectionView.item(at: IndexPath(item: index, section: 0)) as? GalleryItem else { continue }  // out of sight
                item.refresh(with: entries[index])
                tileRefreshes += 1
            }
        } else if newEntries != entries {
            entries = newEntries
            indexByURL = paneEntries.index
            stripReloads += 1
            collectionView.reloadData()
            reloaded = true
            refreshInset()
        }

        // Finder's gallery always has an item selected: the first one, when a folder is entered with nothing selected
        if !settled, !entries.isEmpty {
            settled = true
            if let first = GalleryFocus.initialSelection(selection: selection, entries: entries.map(\.url)) {
                selection = [first]
                lastPushedSelection = selection
                anchorURL = first
                focusURL = first
                context.model.setSelection(context.paneID, selection, byUser: false)
            }
        }
        // the item on show is gone (deleted, moved away) and nothing else is selected: the one that took its place
        if let url = previewURL, indexByURL[url] == nil, selection.isEmpty, let index = previewIndex,
            let next = GalleryFocus.replacement(afterRemovingIndex: index, entries: entries.map(\.url))
        {
            selection = [next]
            lastPushedSelection = selection
            anchorURL = next
            focusURL = next
            context.model.setSelection(context.paneID, selection, byUser: false)
        }

        // the items the model selects → the strip
        let wanted = Set(selection.compactMap { indexByURL[$0] }.map { IndexPath(item: $0, section: 0) })
        if reloaded || wanted != collectionView.selectionIndexPaths {
            collectionView.selectionIndexPaths = wanted
        }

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
        syncPreview(selection: selection)
    }

    /// Show the item the selection and the last click name, and keep it in the middle of the strip.
    private func syncPreview(selection: [URL]? = nil) {
        let selected = (selection ?? context.model.pane(context.paneID)?.selection ?? []).filter { indexByURL[$0] != nil }
        let target = GalleryFocus.previewItem(selection: selected, anchor: focusURL)
        let entry = target.flatMap { indexByURL[$0] }.map { entries[$0] }
        let key = entry.map(PreviewKey.init)
        if key != previewKey { showPreview(entry) }
        let index = target.flatMap { indexByURL[$0] }
        previewIndex = index
        if target != lastCenteredURL {
            lastCenteredURL = target
            lastCenteredIndex = index
            if let target { centerSoon(on: target) }
        } else if let target, index != lastCenteredIndex {
            lastCenteredIndex = index
            if let offset = lastCenteredOffset, abs(scrollView.contentView.bounds.origin.x - offset) < 1 { centerSoon(on: target) }
        }
    }

    /// Bring `url`'s tile to the middle — at once for the keyboard and for the model, but only after the double-click interval when a
    /// mouse click selected it: the strip moving under the pointer would send the second click of a double-click to another tile.
    private func centerSoon(on url: URL) {
        centerWork?.cancel()
        centerWork = nil
        guard collectionView.isMouseSelecting else { return center(on: url) }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.previewURL == url else { return }
                self.center(on: url)
            }
        }
        centerWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval + 0.05, execute: work)
    }

    private func refreshSelectionLooks() {
        for case let item as GalleryItem in collectionView.visibleItems() { item.refreshSelection() }
    }

    private func refreshCutLooks() {
        for case let item as GalleryItem in collectionView.visibleItems() { item.refreshCut() }
        let cut = previewURL.map { ClipboardState.shared.isCut($0) } ?? false
        preview.setCut(cut)
        caption.setCut(cut)
    }

    // MARK: the strip's geometry

    /// The first and the last tile are pushed in so that any tile can be centred; follows the strip's width.
    private func refreshInset() {
        let inset = GalleryLayout.centeringInset(viewport: scrollView.contentView.bounds.width)
        guard inset != appliedInset, scrollView.contentView.bounds.width > 0 else { return }
        appliedInset = inset
        flow.sectionInset = NSEdgeInsets(top: GalleryLayout.stripPadding, left: inset, bottom: GalleryLayout.stripPadding, right: inset)
        flow.invalidateLayout()
        if let url = previewURL ?? lastCenteredURL { center(on: url) }
    }

    /// Scroll the strip so that `url`'s tile is in the middle (a no-op for an item that is not listed).
    private func center(on url: URL) {
        guard let index = indexByURL[url] else { return }
        collectionView.layoutSubtreeIfNeeded()
        let clip = scrollView.contentView
        let x = GalleryLayout.centeredOffset(index: index, count: entries.count, viewport: clip.bounds.width)
        lastCenteredOffset = x
        guard abs(clip.bounds.origin.x - x) >= 0.5 else { return }
        clip.scroll(to: NSPoint(x: x, y: clip.bounds.origin.y))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: the big preview

    private var backingScale: CGFloat { view.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private func showPreview(_ entry: FileEntry?) {
        loadTask?.cancel()
        prefetchTask?.cancel()
        countTask?.cancel()
        graceWork?.cancel()
        guard let entry else {
            previewURL = nil
            previewKey = nil
            preview.clear()
            caption.show(url: nil, name: "", detail: "")
            return
        }
        previewURL = entry.url
        previewKey = PreviewKey(entry)
        let wasEmpty = preview.content == .none
        refreshCaption(for: entry)
        refreshCutLooks()

        let loader = GalleryPreviewLoader.shared
        let box = preview.pictureBox
        let scale = backingScale
        guard ThumbnailPolicy.wantsThumbnail(entry), !loader.isKnownWithout(entry, box: box, scale: scale) else {
            // a folder, an app, an empty file, a file nothing can draw: its own big icon
            showBigIcon(for: entry)
            if entry.isDirectory { loadFolderCount(for: entry) }
            return
        }
        loadedBox = box
        if let hit = loader.cached(for: entry, box: box, scale: scale) {
            preview.show(picture: hit, label: entry.name)
            prefetchNeighbours()
            return
        }
        // the previous picture stays up for a moment; if this one takes longer, the file's icon shows meanwhile
        if wasEmpty {
            showBigIcon(for: entry)
        } else {
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.previewURL == entry.url else { return }
                    self.showBigIcon(for: entry)
                }
            }
            graceWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(Self.graceMilliseconds), execute: work)
        }
        loadTask = Task { [weak self] in
            let made = await loader.picture(for: entry, box: box, scale: scale)
            guard !Task.isCancelled, let self, self.previewURL == entry.url else { return }
            self.graceWork?.cancel()
            if let made { self.preview.show(picture: made, label: entry.name) } else { self.showBigIcon(for: entry) }
            self.prefetchNeighbours()
        }
    }

    private func showBigIcon(for entry: FileEntry) {
        let side = min(GalleryPreviewView.maxIconSide, max(64, min(preview.pictureBox.width, preview.pictureBox.height))).rounded(.down)
        preview.show(icon: BakedIcons.shared.icon(for: entry, points: side, scale: backingScale), label: entry.name)
    }

    /// The name, the kind and the size under the preview; a folder says how many items it holds once counted.
    private func refreshCaption(for entry: FileEntry) {
        let count = folderCount?.url == entry.url ? folderCount?.count : (entry.isDirectory ? FolderItemCounts.shared.remembered(entry.url)?.count : nil)
        caption.show(
            url: entry.url, name: entry.name,
            detail: GalleryCaption.detail(kind: entry.kind, isFolder: entry.isDirectory, isPackage: entry.isPackage, size: entry.size, itemCount: count))
    }

    private func loadFolderCount(for entry: FileEntry) {
        let url = entry.url
        countTask = Task { [weak self] in
            let n = await FolderItemCounts.shared.count(for: url)
            guard !Task.isCancelled, let self, self.previewURL == url, let n else { return }
            self.folderCount = (url, n)
            self.refreshCaption(for: entry)
        }
    }

    /// Once the picture on show is up, the ones the next step lands on are made in the background (utility priority, cancelled with
    /// the next step), so → and ← show their picture at once.
    private func prefetchNeighbours() {
        prefetchTask?.cancel()
        guard let url = previewURL, let index = indexByURL[url] else { return }
        let wanted = GalleryLayout.neighbours(of: index, count: entries.count).map { entries[$0] }
        let loader = GalleryPreviewLoader.shared
        let box = preview.pictureBox
        let scale = backingScale
        prefetchTask = Task(priority: .utility) {
            for entry in wanted {
                if Task.isCancelled { return }
                _ = await loader.picture(for: entry, box: box, scale: scale)
            }
        }
    }

    /// The preview area changed size: ask for a picture that fits it, unless the one on show already does (the loader's steps).
    private func previewAreaChanged() {
        guard let url = previewURL, let index = indexByURL[url], preview.content != .none else { return }
        let entry = entries[index]
        guard ThumbnailPolicy.wantsThumbnail(entry) else {
            if preview.content == .icon { showBigIcon(for: entry) }
            return
        }
        let box = preview.pictureBox
        let scale = backingScale
        guard GalleryPreviewLoader.key(for: entry, box: box, scale: scale) != GalleryPreviewLoader.key(for: entry, box: loadedBox, scale: scale) else { return }
        resizeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.previewURL == url else { return }
                let box = self.preview.pictureBox
                self.loadedBox = box
                self.loadTask?.cancel()
                self.loadTask = Task { [weak self] in
                    let made = await GalleryPreviewLoader.shared.picture(for: entry, box: box, scale: scale)
                    guard !Task.isCancelled, let self, self.previewURL == url, let made else { return }
                    self.preview.show(picture: made, label: entry.name)
                }
            }
        }
        resizeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    // MARK: view → model

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        if !applyingModel { pushSelection() }
    }

    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        if !applyingModel { pushSelection() }
    }

    /// What the strip selects → the model. One tile selected (a click, ← / →) is where the preview goes; with several selected the
    /// preview stays on the one last clicked while it is part of them.
    private func pushSelection() {
        let urls = collectionView.selectionIndexPaths.sorted().compactMap { $0.item < entries.count ? entries[$0.item].url : nil }
        lastPushedSelection = urls
        if urls.count == 1 {
            anchorURL = urls[0]
            focusURL = urls[0]
        } else if let focus = focusURL, !urls.contains(focus) {
            focusURL = nil
        }
        context.model.setSelection(context.paneID, urls)
        context.model.activatePane(context.paneID)
        syncPreview(selection: urls)
    }

    /// A press the collection view handled: a click (or ⌘-click) that left a tile selected makes it the one on show.
    private func pressed(_ hit: IndexPath?) {
        guard let hit, hit.item < entries.count, collectionView.selectionIndexPaths.contains(hit) else { return }
        anchorURL = entries[hit.item].url
        focusURL = anchorURL
        syncPreview()
    }

    /// Select the tiles between the anchor and `index`, both included (⇧-click, ⇧ + arrow); the preview follows the end.
    private func selectRange(to index: Int) {
        guard index >= 0, index < entries.count else { return }
        let from = anchorURL.flatMap { indexByURL[$0] } ?? collectionView.selectionIndexPaths.min()?.item ?? index
        collectionView.selectionIndexPaths = Set(GridSelection.range(from: from, to: index).map { IndexPath(item: $0, section: 0) })
        let anchor = anchorURL ?? entries[from].url
        pushSelection()
        anchorURL = anchor
        focusURL = entries[index].url
        syncPreview()
    }

    /// Typing a name (X14): the item it picks is the only one selected — through the model, like a click — and the preview goes to it
    /// (it also becomes the ⇧ anchor); the strip centres on it as it does for ← / →.
    private func typeSelect(_ index: Int) {
        guard index >= 0, index < entries.count else { return }
        collectionView.selectionIndexPaths = [IndexPath(item: index, section: 0)]
        pushSelection()
    }

    private func extendSelection(_ direction: GridSelection.Direction) {
        guard !entries.isEmpty else { return }
        let focus = focusURL.flatMap { indexByURL[$0] } ?? collectionView.selectionIndexPaths.max()?.item ?? 0
        // one row: ↑ and ↓ have nowhere to go
        selectRange(to: GridSelection.move(focus, direction, count: entries.count, columns: entries.count))
    }

    private func openSelection() {
        pushSelection()
        // the click is over: the opened item may move to the middle now
        if let url = previewURL { centerWork?.cancel(); center(on: url) }
        CommandDispatcher.shared.run(commandID: "file.open", in: context.window.commandContext(paneID: context.paneID))
    }

    private func contextMenu() -> NSMenu? {
        ContextMenuBuilder.menu(for: context.window.commandContext(paneID: context.paneID))
    }

    /// What a drag out of the big preview carries (D2): the selection when the item on show is part of it, else just that item.
    private func previewDragEntries() -> [FileEntry] {
        guard let url = previewURL, let index = indexByURL[url] else { return [] }
        let selected = (context.model.pane(context.paneID)?.selection ?? []).compactMap { indexByURL[$0] }.sorted().map { entries[$0] }
        return selected.count > 1 && selected.contains { $0.url == url } ? selected : [entries[index]]
    }

    // MARK: data source

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { entries.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: GalleryItem.identifier, for: indexPath)
        if let tile = item as? GalleryItem, indexPath.item < entries.count {
            tile.configure(with: entries[indexPath.item], scale: backingScale)
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem, forRepresentedObjectAt indexPath: IndexPath) {
        (item as? GalleryItem)?.stopWork()
    }

    // MARK: test and benchmark support

    /// What a test may look at: the preview, the caption, the strip and what the loader did.
    func snapshot() -> [String: Any] {
        let clip = scrollView.contentView
        let visible = collectionView.visibleItems().compactMap { $0 as? GalleryItem }.sorted { $0.view.frame.minX < $1.view.frame.minX }
        let tiles: [[String: Any]] = visible.prefix(80).compactMap { item in
            guard let entry = item.entry else { return nil }
            var tile: [String: Any] = [
                "path": entry.url.path, "name": entry.name, "selected": item.tile.isSelectedLook, "hasThumbnail": item.thumbnail != nil,
                "dimmed": item.tile.isCutLook, "x": item.view.frame.minX - clip.bounds.origin.x, "y": item.view.frame.minY - clip.bounds.origin.y, "width": item.view.frame.width,
                "height": item.view.frame.height,
            ]
            if let t = item.thumbnail { tile["thumbnailPixels"] = [t.cgImage.width, t.cgImage.height] }
            return tile
        }
        let content: String
        switch preview.content {
        case .none: content = "none"
        case .icon: content = "icon"
        case .picture(let scalable): content = scalable ? "quicklook" : "picture"
        }
        let frame = preview.pictureFrame
        var previewState: [String: Any] = [
            "content": content, "path": previewURL?.path ?? "", "frameX": frame.minX, "frameY": frame.minY, "frameWidth": frame.width,
            "frameHeight": frame.height, "areaWidth": preview.bounds.width, "areaHeight": preview.bounds.height,
            "dimmed": preview.isCutLook, "box": [preview.pictureBox.width, preview.pictureBox.height],
        ]
        if let image = preview.pictureImage, content == "picture" || content == "quicklook" {
            if let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) { previewState["pixels"] = [cg.width, cg.height] }
        }
        let stats = GalleryPreviewLoader.shared.stats
        let loaded = ProcessMemory.footprintMB
        // the tile of the item on show: how far its middle is from the strip's middle
        var centerError: Any = NSNull()
        if let url = previewURL, let item = visible.first(where: { $0.entry?.url == url }) {
            centerError = (item.view.frame.midX - clip.bounds.origin.x) - clip.bounds.width / 2
        }
        return [
            "entries": entries.count, "visibleTiles": visible.count, "tilesWithThumbnail": visible.filter { $0.thumbnail != nil }.count,
            "tiles": tiles, "stripOffset": clip.bounds.origin.x, "stripWidth": clip.bounds.width, "stripHeight": scrollView.frame.height,
            "contentWidth": collectionView.frame.width, "contentHeight": collectionView.frame.height, "clipHeight": clip.bounds.height, "inset": appliedInset, "centerError": centerError,
            "selection": lastPushedSelection.map(\.path), "preview": previewState,
            "caption": ["name": caption.nameField.stringValue, "detail": caption.detailLabel.stringValue],
            "loader": [
                "requests": stats.requests, "cacheHits": stats.cacheHits, "decoded": stats.decoded, "quickLook": stats.quickLook,
                "noPicture": stats.noPicture, "cancelled": stats.cancelled, "inFlight": stats.inFlight, "peakInFlight": stats.peakInFlight,
                "maxConcurrent": GalleryPreviewLoader.maxConcurrent,
            ],
            "residentMB": loaded, "bench": bench?.json ?? [:] as [String: Any], "reloads": stripReloads, "refreshes": tileRefreshes,
        ]
    }

    /// Scroll the strip from the start to the end at `speed` points per second and record how evenly the frames came (e2e only; same
    /// scripted scroll as the icon grid's, sideways).
    func startScrollBench(speed: CGFloat) {
        guard bench?.isRunning != true else { return }
        let b = ScrollBench(speed: speed)
        bench = b
        let clip = scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: clip.bounds.origin.y))
        scrollView.reflectScrolledClipView(clip)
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
        let maxX = max(0, collectionView.frame.width - clip.bounds.width)
        let x = b.advance(to: timestamp, nominal: nominal, from: clip.bounds.origin.x, maxY: maxX)
        clip.scroll(to: NSPoint(x: x, y: clip.bounds.origin.y))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Jump to the end / the start of the strip (e2e only).
    func scroll(toEnd: Bool) {
        let clip = scrollView.contentView
        let x = toEnd ? max(0, collectionView.frame.width - clip.bounds.width) : 0
        clip.scroll(to: NSPoint(x: x, y: clip.bounds.origin.y))
        scrollView.reflectScrolledClipView(clip)
    }
}

// MARK: Quick Look (Q1)

/// Space / ⌘Y open the system's Quick Look panel for the selection (Q1 — nothing here but where its zoom starts). As in Finder's gallery
/// the panel grows out of the **big preview** when the item is the one on show; any other selected item zooms from its tile in the strip
/// (the default: its `entry:<path>` element), and one scrolled out of the strip fades in.
extension GalleryViewController: QuickLookSource {
    func quickLookFrame(for url: URL) -> NSRect {
        if isOnShow(url), preview.content != .none, let window = preview.window, !preview.isHiddenOrHasHiddenAncestor {
            let frame = preview.pictureFrame
            if frame.width > 0, frame.height > 0 { return window.convertToScreen(preview.convert(frame, to: nil)) }
        }
        return QuickLookLocator.screenFrame(of: url, in: view)
    }

    func quickLookTransitionImage(for url: URL) -> NSImage? {
        if isOnShow(url), preview.content != .none, let image = preview.pictureImage { return image }
        return QuickLookLocator.image(of: url, in: view)
    }

    private func isOnShow(_ url: URL) -> Bool { previewURL.map { $0 == url || $0 == url.fileNormalized } ?? false }
}

// MARK: rename in place (F1)

extension GalleryViewController: RenameableContent {
    /// Edit the name of the entry at `url` on the caption under the preview (the strip's tiles carry no names). An item that is not
    /// the one on show is selected first, so the preview — and with it the name — is that item's.
    func beginRename(_ url: URL) { beginRename(url, attemptsLeft: 40) }

    private func beginRename(_ url: URL, attemptsLeft: Int) {
        let target = url.fileNormalized
        func again() {
            guard attemptsLeft > 0 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.beginRename(url, attemptsLeft: attemptsLeft - 1) }
        }
        // the item was only just created and the listing is still catching up
        guard let index = indexByURL[target] else { return again() }
        guard previewURL == target else {
            if context.model.pane(context.paneID)?.selection != [target] { context.model.setSelection(context.paneID, [target], byUser: false) }
            focusURL = target
            return again()
        }
        caption.layoutSubtreeIfNeeded()
        InlineRename.begin(field: caption.nameField, entry: entries[index], restoreFocus: collectionView, context: context)
    }
}

/// The gallery's background: the same grey-white as the icon grid's.
final class GalleryBackgroundView: NSView {
    /// Drops on the preview and the caption (D2, `Features/DragDrop`): they go into the pane's folder, like the strip's empty space.
    var dropZone: GalleryDropZone?
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { dropZone?.entered(sender) ?? [] }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { dropZone?.updated(sender) ?? [] }
    override func draggingExited(_ sender: NSDraggingInfo?) { dropZone?.exited() }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool { dropZone?.perform(sender) ?? false }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlBackgroundColor.setFill()
        dirtyRect.fill()
    }
}

// MARK: folder icons (X16)

extension GalleryViewController: FolderIconSurface {
    var folderIconParents: [URL] { [context.pane.path] }

    var folderIconPoints: CGFloat { GalleryLayout.thumbnailSide }

    var shownFolderIcons: [(path: String, image: NSImage?)] {
        collectionView.visibleItems().compactMap { $0 as? GalleryItem }.filter { $0.entry.map { FolderIcons.shared.applies(to: $0) } ?? false }
            .map { ($0.entry!.url.path, $0.tile.shownImage) }
    }

    /// The strip's tiles and the big icon of a folder on show get Quick Look's icon in place.
    func folderIconsChanged(_ paths: Set<String>) {
        for case let item as GalleryItem in collectionView.visibleItems() {
            if let entry = item.entry, paths.contains(entry.url.path) { item.refreshIcon() }
        }
        if let url = previewURL, paths.contains(url.path), preview.content == .icon, let index = indexByURL[url], index < entries.count {
            showBigIcon(for: entries[index])
        }
    }
}
