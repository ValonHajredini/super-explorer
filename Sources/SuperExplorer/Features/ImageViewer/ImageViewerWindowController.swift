import AppKit
import SuperExplorerCore

/// Where the viewer's pictures come from, and so how it follows the disk.
enum ImageViewerSource {
    /// One folder: the pictures the pane showed (its sort, hidden files and filters, kept as they were when the viewer opened), whatever
    /// the pane does afterwards. A picture that is added, renamed or deleted joins, changes name or leaves the sequence.
    case folder(PaneState)
    /// A fixed set — the pictures that were selected, a search's results: they only leave when their file is gone.
    case fixed
}

/// The picture viewer: **one standard window, not a browser window** — no tab, not part of the saved session, its own remembered frame.
/// It owns the sequence (`ImageSequence`, Core), the picture on show, the filmstrip and the toolbar; it follows the folder, and the pane
/// it was opened from follows it (the picture on show is the pane's selection).
final class ImageViewerWindowController: NSWindowController, NSWindowDelegate, NSToolbarDelegate, CloseableAuxiliaryWindow, CommandHandlingWindow {
    private static let nav = NSToolbarItem.Identifier("imageviewer.nav")
    private static let zoom = NSToolbarItem.Identifier("imageviewer.zoom")
    private static let filmstripToggle = NSToolbarItem.Identifier("imageviewer.filmstrip-toggle")
    private static let rotate = NSToolbarItem.Identifier("imageviewer.rotate")
    private static let trim = NSToolbarItem.Identifier("imageviewer.trim")
    private static let share = NSToolbarItem.Identifier("imageviewer.share")
    private static let openWith = NSToolbarItem.Identifier("imageviewer.open-with")
    private static let openEditor = NSToolbarItem.Identifier("imageviewer.open-editor")
    private static let inspector = NSToolbarItem.Identifier("imageviewer.inspector")
    private static let trash = NSToolbarItem.Identifier("imageviewer.trash")
    private static let slideshow = NSToolbarItem.Identifier("imageviewer.slideshow")

    let loader = ImageViewerLoader()
    let canvas: ImageViewerCanvasViewController
    let content: ImageViewerContentViewController
    let filmstrip = FilmstripAccessory()
    let split = NSSplitViewController()
    /// X18: the inspector (⌘I), the window's trailing split item.
    let inspectorViewController = ViewerInspectorViewController()
    let inspectorItem: NSSplitViewItem
    let services: AppServices

    private(set) var sequence: ImageSequence?
    private(set) var source: ImageViewerSource = .fixed
    private(set) weak var model: BrowserModel?
    private(set) var paneID: PaneID?
    var memory: ImageViewerMemory
    var lastDelta = 1
    private var subscriptions: [DirectoryListing.Subscription] = []
    private var selectTask: Task<Void, Never>?
    var shownStamp: ViewerStamp?
    private(set) var currentKind = ViewerItemKind.picture
    private(set) var isClosed = false
    private(set) var isChangingFullScreen = false
    /// How often a picture was shown, and how many times the viewer opened (the test state).
    private(set) var shownCount = 0
    private(set) var followedChanges = 0
    private(set) var paneSelections = 0

    // X18 (what the tools in `ImageViewerActions` keep)
    /// Turns written (or being written) per picture: the on-screen turn stands in until the file holds it.
    var pendingStoredTurns: [URL: Int] = [:]
    var turnChain: Task<Void, Never>?
    /// Turns of pictures whose format cannot store one: they stay while the picture is in the viewer.
    var screenOnlyTurns: [URL: Int] = [:]
    var turnsWritten = 0
    /// Print operations built (under e2e only: nothing is printed).
    var printed: [[String: Any]] = []
    var enclosingShown: [String] = []
    var noticeTask: Task<Void, Never>?
    let liveText = ViewerLiveText()
    var slideshow = SlideshowState()
    var trimState = TrimState()
    /// e2e: Reduce Motion forced on or off (nil = the system's).
    var forcedReduceMotion: Bool?
    lazy var openWithMenu = ViewerOpenWithMenu(current: { [weak self] in self?.currentURL }, window: { [weak self] in self?.window })

    // toolbar items whose state follows the viewer
    private var previousItem: NSToolbarItem?
    private var nextItem: NSToolbarItem?
    private var zoomOutItem: NSToolbarItem?
    private var zoomInItem: NSToolbarItem?
    private var zoomFitItem: NSToolbarItem?
    private var filmstripItem: NSToolbarItem?
    private var rotateLeftItem: NSToolbarItem?
    private var rotateRightItem: NSToolbarItem?
    private var trimItem: NSToolbarItem?
    private var shareItem: NSToolbarItem?
    private var openWithItem: NSMenuToolbarItem?
    private var openEditorItem: NSToolbarItem?
    private var inspectorButton: NSToolbarItem?
    private var trashItem: NSToolbarItem?
    private var slideshowItem: NSToolbarItem?

    struct ViewerStamp: Equatable {
        var modified: Date?
        var size: Int64?
    }

    /// How many viewer controllers are alive (the test state): one while the viewer is open, none a moment after it closed — a viewer
    /// that stays alive after its window closed is a leak (its player, its decoded pictures, its filmstrip).
    private(set) static var liveCount = 0

    isolated deinit { Self.liveCount -= 1 }

    init(services: AppServices = .shared) {
        Self.liveCount += 1
        self.services = services
        memory = services.settings.get(ImageViewerMemory.namespace, fallback: ImageViewerMemory())
        canvas = ImageViewerCanvasViewController(loader: loader)
        content = ImageViewerContentViewController(canvas: canvas)

        let window = ImageViewerWindow(
            contentRect: NSRect(origin: .zero, size: NSSize(width: 900, height: 640)),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed  // never a tab of a browser window
        window.isRestorable = false  // not part of the saved session (`Features/Windows`); it keeps its own frame (`memory`)
        window.setFrameAutosaveName("")
        window.collectionBehavior.insert(.fullScreenPrimary)
        window.titleVisibility = .visible
        window.toolbarStyle = .unified
        window.minSize = NSSize(width: 560, height: 400)
        window.setAccessibilityIdentifier("imageviewer.window")
        window.identifier = NSUserInterfaceItemIdentifier("image-viewer-window")

        let contentItem = NSSplitViewItem(viewController: content)
        contentItem.automaticallyAdjustsSafeAreaInsets = true  // the picture runs under the toolbar; its safe area says where the chrome is
        split.addSplitViewItem(contentItem)
        contentItem.addBottomAlignedAccessoryViewController(filmstrip)
        let inspectorItem = NSSplitViewItem(inspectorWithViewController: inspectorViewController)
        inspectorItem.minimumThickness = 260
        inspectorItem.maximumThickness = 420
        inspectorItem.canCollapse = true
        inspectorItem.isCollapsed = !memory.showsInspector
        inspectorItem.automaticallyAdjustsSafeAreaInsets = true
        split.addSplitViewItem(inspectorItem)
        self.inspectorItem = inspectorItem
        filmstrip.isHidden = !memory.showsFilmstrip
        window.contentViewController = split
        window.setContentSize(NSSize(width: 900, height: 640))
        super.init(window: window)
        window.delegate = self
        window.viewerController = self

        let toolbar = NSToolbar(identifier: "app.superexplorer.imageviewer")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = true  // right-click ▸ Customize Toolbar…; not remembered (no autosave), the default layout is the layout
        window.toolbar = toolbar

        canvas.onChange = { [weak self] in self?.refreshChrome() }
        canvas.onFailed = { [weak self] url in self?.pictureFailed(url) }
        content.video.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        content.video.onUnavailable = { [weak self] url, text in
            guard let self, sequence?.current == url else { return }
            content.present(.message, url: url, message: text)
        }
        canvas.onKey = { [weak self] event in self?.handleKey(event) ?? false }
        canvas.onPresented = { [weak self] in
            self?.prefetchNeighbours()
            self?.analyzeShownPicture()
        }
        content.video.onChange = { [weak self] in self?.refreshChrome() }  // Trim waits for the player to be ready
        canvas.onDetailed = { [weak self] in self?.analyzeShownPicture() }
        canvas.onTurned = { [weak self] in self?.analyzeShownPicture() }
        liveText.attach(to: canvas.imageView)
        content.onStep = { [weak self] delta in self?.step(delta) }
        filmstrip.onPick = { [weak self] index in self?.pick(index) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: opening

    /// Show `sequence` — the same window for the next picture opened. `model` / `paneID` = the pane it was opened from (it follows).
    func open(_ sequence: ImageSequence, source: ImageViewerSource, model: BrowserModel?, paneID: PaneID?) {
        self.sequence = sequence
        self.source = source
        self.model = model
        self.paneID = paneID
        lastDelta = 1
        isClosed = false
        screenOnlyTurns = [:]
        pendingStoredTurns = [:]
        subscribe()
        filmstrip.update(urls: sequence.items, current: sequence.index)
        showCurrent()
    }

    /// Put the window on screen: a remembered frame comes back (placed on today's displays), else the window is as big as the picture
    /// allows. Under e2e the app is never active: the window is ordered front without taking the focus.
    func present(near host: NSWindow?) async {
        guard let window else { return }
        if !window.isVisible {
            if let saved = memory.frame {
                let placed = WindowPlacement.place(
                    saved, screens: WindowManager.screens, minSize: (Double(window.minSize.width), Double(window.minSize.height)))
                window.setFrame(NSRect(placed), display: false)
            } else {
                var header: CGSize?
                if let url = sequence?.current {
                    if ImageViewerCoordinator.kind(of: url) == .video {
                        // the video's own shape (its header is read through the same probe the player uses)
                        if let facts = await MediaProbe.probe(url)?.facts, let w = facts.width, let h = facts.height { header = CGSize(width: w, height: h) }
                    } else {
                        header = await ImageDecoding.displaySize(of: url)
                    }
                }
                let screen = (host?.screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
                let chrome = window.contentRect(forFrameRect: window.frame).height - window.contentLayoutRect.height
                let strip = memory.showsFilmstrip ? Double(GalleryLayout.stripHeight) : 0
                let size = ImageViewerLayout.contentSize(picture: header, screen: screen.size, reservedHeight: strip + Double(chrome))
                window.setContentSize(NSSize(width: size.width, height: size.height))
                var frame = window.frame
                frame.origin = NSPoint(x: screen.midX - frame.width / 2, y: screen.midY - frame.height / 2)
                window.setFrame(frame, display: false)
            }
        }
        guard !isClosed else { return }  // closed while the picture's header was being read
        if window.isMiniaturized { window.deminiaturize(nil) }  // the next picture opened brings the viewer back from the Dock
        if services.environment.isE2E {
            window.orderFront(nil)
        } else {
            showWindow(nil)
            window.makeKeyAndOrderFront(nil)
        }
        canvas.takeKeyboard()
    }

    // MARK: the picture on show

    func showCurrent(reload: Bool = false) {
        guard let sequence else { return }
        let url = sequence.current
        shownCount += 1
        shownStamp = stamp(of: url)
        let kind = ImageViewerCoordinator.kind(of: url) ?? .picture
        currentKind = kind
        // only pictures are decoded ahead (a video's neighbours cost nothing until they are shown)
        loader.keep(([url] + sequence.prefetch(lastDelta: lastDelta)).filter { ImageViewerCoordinator.kind(of: $0) != .video })
        if reload { loader.forget(url) }
        liveText.reset()  // the item changed: what was being read of the last one is dropped
        switch kind {
        case .video:
            content.present(.video, url: url)
            prefetchNeighbours()
        case .picture:
            content.present(.image)
            canvas.show(url, turns: screenOnlyTurns[url] ?? 0)
        }
        clearNotice()
        window?.title = url.lastPathComponent
        window?.subtitle = sequence.positionLabel
        window?.representedURL = url
        filmstrip.setCurrent(sequence.index)
        refreshInspector()
        refreshChrome()
        scheduleSlideshowClock()
        scheduleSelectInPane()
    }

    /// The first pass of the picture on show is on screen: decode its neighbours (the one in the direction of travel first).
    private func prefetchNeighbours() {
        guard let sequence else { return }
        loader.prefetch(sequence.prefetch(lastDelta: lastDelta).filter { ImageViewerCoordinator.kind(of: $0) != .video })
    }

    /// ImageIO could not decode the picture on show: Quick Look draws it when it can; when nothing can, the file's icon and the words.
    private func pictureFailed(_ url: URL) {
        Task { [weak self] in
            let drawable = await QuickLookDrawable.canDraw(url)
            guard let self, sequence?.current == url else { return }
            if drawable {
                content.present(.quicklook, url: url)
            } else {
                content.present(.message, url: url, message: String(localized: "This picture can’t be shown. It may be damaged or in a format macOS does not support."))
            }
        }
    }

    // MARK: stepping

    func step(_ delta: Int) {
        guard var next = sequence else { return }
        guard next.step(delta) else { return }
        sequence = next
        lastDelta = delta
        showCurrent()
    }

    func home() { jump(toIndex: 0) }
    func end() { jump(toIndex: (sequence?.count ?? 1) - 1) }
    func pick(_ index: Int) { jump(toIndex: index) }

    private func jump(toIndex index: Int) {
        guard var next = sequence else { return }
        let from = next.index
        guard next.jump(toIndex: index) else { return }
        sequence = next
        lastDelta = next.index > from ? 1 : -1
        showCurrent()
    }

    /// ← → Home End Esc (whatever has the keyboard in the window). Returns whether the key was used.
    func handleKey(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.numericPad, .function, .capsLock])
        guard flags.isEmpty else { return false }
        switch event.keyCode {
        case 123: step(-1)
        case 124: step(1)
        case 115: home()
        case 119: end()
        case 53: escape()
        case 49:  // Space pauses the slideshow; else it plays / pauses a video; on a picture it is nobody's
            if slideshow.running {
                toggleSlideshowPause()
            } else {
                guard content.presentation == .video else { return false }
                content.video.togglePlayback()
            }
        default: return false
        }
        return true
    }

    /// Esc: leave full screen when in it, else close the viewer.
    func escape() {
        guard let window else { return }
        if slideshow.running {  // the slideshow first
            endSlideshow()
            return
        }
        if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) } else { window.performClose(nil) }
    }

    // MARK: the pane follows the viewer

    /// The picture on show is the selection of the pane the viewer was opened from (when that pane still shows it): closing the viewer
    /// leaves the user on it. A moment after the last step, so holding → does not make the pane (and its preview) chase every picture.
    private func scheduleSelectInPane() {
        selectTask?.cancel()
        selectTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            self?.selectInPane()
        }
    }

    private func selectInPane() {
        guard let sequence, let model, let paneID, let pane = model.pane(paneID) else { return }
        let url = sequence.current
        guard pane.selection != [url], !model.paneEntries(paneID).index.rows(of: [url]).isEmpty else { return }
        model.setSelection(paneID, [url], anchor: url)
        paneSelections += 1
    }

    // MARK: the viewer follows the folder

    private func subscribe() {
        subscriptions.forEach { $0.cancel() }
        subscriptions = []
        guard let sequence else { return }
        switch source {
        case .folder(let pane):
            subscriptions = [services.directories.listing(for: pane.path).subscribe { [weak self] in self?.folderChanged() }]
        case .fixed:
            // the folders of the pictures (a search's hits live in several): a handful at most
            let parents = Array(Set(sequence.items.map { $0.parentFolder.fileNormalized })).prefix(16)
            subscriptions = parents.map { folder in
                services.directories.listing(for: folder).subscribe { [weak self] in self?.folderChanged() }
            }
        }
    }

    private func folderChanged() {
        guard var next = sequence, !isClosed else { return }
        let change: ImageSequence.Change
        switch source {
        case .folder(let pane):
            let listing = services.directories.listing(for: pane.path)
            guard listing.hasLoaded, listing.failure == nil else { return }
            let pictures = ViewerKinds.items(in: PaneEntries.display(listing.entries, for: pane))
            change = next.apply(pictures)
            // the picture on show was written to: draw it again
            if case .unchanged = change, let entry = listing.entries.first(where: { $0.url == next.current }),
                let shown = shownStamp, shown != ViewerStamp(modified: entry.modified, size: entry.size),
                (pendingStoredTurns[next.current] ?? 0) == 0  // a turn being written changes the file itself: its own reload follows
            {
                sequence = next
                shownStamp = ViewerStamp(modified: entry.modified, size: entry.size)
                loader.forget(next.current)
                canvas.reload()
                refreshInspector()
                return
            }
        case .fixed:
            var gone = Set<URL>()
            for folder in Set(next.items.map { $0.parentFolder.fileNormalized }) {
                let listing = services.directories.listing(for: folder)
                guard listing.hasLoaded, listing.failure == nil else { continue }
                let present = Set(listing.entries.map(\.url))
                for url in next.items where url.parentFolder.fileNormalized == folder && !present.contains(url) { gone.insert(url) }
            }
            guard !gone.isEmpty else { return }
            change = next.removing(where: gone.contains)
        }
        applyChange(change, to: next)
    }

    /// The app renamed or moved files (the journal's `FollowMoves`): the sequence follows them under their new names, and the picture on
    /// show stays on show even if the listing has not caught up yet.
    func followMoves(_ moves: [PathMove]) {
        guard var next = sequence, !isClosed else { return }
        let renames = moves.filter { move in next.items.contains(move.from) }
        guard !renames.isEmpty else { return }
        let renamed = Dictionary(renames.map { ($0.from, $0.to) }, uniquingKeysWith: { _, last in last })
        let change = next.apply(next.items.map { renamed[$0] ?? $0 }, renames: renames)
        applyChange(change, to: next)
    }

    func applyChange(_ change: ImageSequence.Change, to next: ImageSequence) {
        followedChanges += 1
        sequence = next
        switch change {
        case .unchanged:
            break
        case .kept:
            filmstrip.update(urls: next.items, current: next.index)
            window?.subtitle = next.positionLabel
            if canvas.url != next.current {  // the picture on show was renamed
                shownStamp = stamp(of: next.current)
                window?.title = next.current.lastPathComponent
                window?.representedURL = next.current
                canvas.relabel(next.current)
            }
            loader.keep([next.current] + next.prefetch(lastDelta: lastDelta))
            prefetchNeighbours()
            refreshChrome()
        case .moved:
            filmstrip.update(urls: next.items, current: next.index)
            showCurrent()
        case .closed:
            close()
        }
    }

    func stamp(of url: URL) -> ViewerStamp {
        var fresh = url
        fresh.removeAllCachedResourceValues()  // a URL object remembers what it was asked once: the file's date and size are read again
        let values = try? fresh.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        return ViewerStamp(modified: values?.contentModificationDate, size: values?.fileSize.map(Int64.init))
    }

    // MARK: toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [
            Self.nav, .flexibleSpace, Self.zoom, Self.rotate, Self.trim, Self.share, Self.openWith, Self.openEditor, Self.inspector, Self.trash,
            Self.filmstripToggle,
        ]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar) + [Self.slideshow, .space]
    }

    func toolbar(
        _ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier, willBeInsertedIntoToolbar flag: Bool
    ) -> NSToolbarItem? {
        switch identifier {
        case Self.nav:
            let previous = button("imageviewer.previous", "chevron.left", String(localized: "Previous Item"), #selector(previousPressed))
            let next = button("imageviewer.next", "chevron.right", String(localized: "Next Item"), #selector(nextPressed))
            previousItem = previous
            nextItem = next
            let group = NSToolbarItemGroup(itemIdentifier: identifier)
            group.subitems = [previous, next]
            group.controlRepresentation = .expanded
            group.selectionMode = .momentary
            group.isNavigational = true
            group.label = String(localized: "Pictures and Videos")
            group.paletteLabel = group.label
            group.visibilityPriority = .high  // when the window is narrow the toolbar folds the rest into its » menu, never ‹ ›
            refreshChrome()
            return group
        case Self.zoom:
            let out = button("imageviewer.zoom-out", "minus.magnifyingglass", String(localized: "Zoom Out"), #selector(zoomOutPressed))
            let zoomIn = button("imageviewer.zoom-in", "plus.magnifyingglass", String(localized: "Zoom In"), #selector(zoomInPressed))
            let fit = button(
                "imageviewer.zoom-fit", "arrow.up.left.and.down.right.magnifyingglass", String(localized: "Zoom to Fit"), #selector(zoomFitPressed))
            zoomOutItem = out
            zoomInItem = zoomIn
            zoomFitItem = fit
            let group = NSToolbarItemGroup(itemIdentifier: identifier)
            group.subitems = [out, zoomIn, fit]
            group.controlRepresentation = .expanded
            group.selectionMode = .momentary
            group.label = String(localized: "Zoom")
            group.paletteLabel = group.label
            refreshChrome()
            return group
        case Self.rotate:
            let left = button("imageviewer.rotate-left", "rotate.left", String(localized: "Rotate Left"), #selector(rotateLeftPressed))
            let right = button("imageviewer.rotate-right", "rotate.right", String(localized: "Rotate Right"), #selector(rotateRightPressed))
            rotateLeftItem = left
            rotateRightItem = right
            let group = NSToolbarItemGroup(itemIdentifier: identifier)
            group.subitems = [left, right]
            group.controlRepresentation = .expanded
            group.selectionMode = .momentary
            group.label = String(localized: "Rotate")
            group.paletteLabel = group.label
            refreshChrome()
            return group
        case Self.trim:
            let item = button(identifier.rawValue, "scissors", String(localized: "Trim"), #selector(trimPressed))
            item.toolTip = String(localized: "Trim the video — saved as a copy next to it")
            trimItem = item
            refreshChrome()
            return item
        case Self.share:
            let item = button(identifier.rawValue, "square.and.arrow.up", String(localized: "Share"), #selector(sharePressed))
            shareItem = item
            return item
        case Self.openWith:
            let item = NSMenuToolbarItem(itemIdentifier: identifier)
            item.image = NSImage(systemSymbolName: "arrow.up.forward.app", accessibilityDescription: String(localized: "Open With"))
            item.label = String(localized: "Open With")
            item.paletteLabel = item.label
            item.toolTip = String(localized: "Open With")
            item.showsIndicator = true
            item.menu = openWithMenu.menu
            openWithItem = item
            return item
        case Self.openEditor:
            let item = button(identifier.rawValue, "pencil.tip.crop.circle", String(localized: "Open in Preview"), #selector(openEditorPressed))
            item.toolTip = String(localized: "Edit, mark up, crop or export in Preview")
            openEditorItem = item
            refreshChrome()
            return item
        case Self.inspector:
            let item = button(identifier.rawValue, "info.circle", String(localized: "Show Inspector"), #selector(inspectorPressed))
            inspectorButton = item
            return item
        case Self.trash:
            let item = button(identifier.rawValue, "trash", String(localized: "Move to Trash"), #selector(trashPressed))
            trashItem = item
            return item
        case Self.slideshow:
            let item = button(identifier.rawValue, "play.rectangle", String(localized: "Slideshow"), #selector(slideshowPressed))
            slideshowItem = item
            return item
        case Self.filmstripToggle:
            let item = button(
                identifier.rawValue, "rectangle.bottomthird.inset.filled", String(localized: "Show or Hide Filmstrip"), #selector(toggleFilmstrip(_:)))
            filmstripItem = item
            return item
        default:
            return nil
        }
    }

    private func button(_ id: String, _ symbol: String, _ label: String, _ action: Selector) -> NSToolbarItem {
        let item = NSToolbarItem(itemIdentifier: NSToolbarItem.Identifier(id))
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        item.label = label
        item.paletteLabel = label
        item.toolTip = label
        item.isBordered = true
        item.autovalidates = false  // `refreshChrome` owns the enabled state
        item.target = self
        item.action = action
        return item
    }

    @objc private func previousPressed() { step(-1) }
    @objc private func nextPressed() { step(1) }
    @objc private func zoomOutPressed() { canvas.zoomOut() }
    @objc private func zoomInPressed() { canvas.zoomIn() }
    @objc private func zoomFitPressed() { canvas.zoomToFit() }
    @objc private func rotateLeftPressed() { rotate(quarterTurns: -1) }
    @objc private func rotateRightPressed() { rotate(quarterTurns: 1) }
    @objc private func trimPressed() { beginTrim() }
    @objc private func sharePressed() { shareCurrent() }
    @objc private func openEditorPressed() { openInEditor() }
    @objc private func inspectorPressed() { toggleInspector() }
    @objc private func trashPressed() { trashCurrent() }
    @objc private func slideshowPressed() { startSlideshow() }
    @objc private func toggleFilmstrip(_ sender: Any?) { setFilmstrip(shown: filmstrip.isHidden) }

    /// Toolbar buttons, the edge buttons and the menu lines follow the sequence, the zoom and what is on show. A button that does not apply
    /// to the item on show is dimmed, never hidden.
    func refreshChrome() {
        let back = sequence?.canStepBack ?? false
        let forward = sequence?.canStepForward ?? false
        let hasItem = sequence != nil && !isClosed
        previousItem?.isEnabled = back
        nextItem?.isEnabled = forward
        zoomOutItem?.isEnabled = canvas.canZoomOut
        zoomInItem?.isEnabled = canvas.canZoomIn
        zoomFitItem?.isEnabled = canvas.canZoomToFit
        rotateLeftItem?.isEnabled = canRotate
        rotateRightItem?.isEnabled = canRotate
        trimItem?.isEnabled = canTrim
        shareItem?.isEnabled = hasItem
        openWithItem?.isEnabled = hasItem
        openEditorItem?.isEnabled = hasItem
        trashItem?.isEnabled = hasItem
        inspectorButton?.isEnabled = hasItem
        slideshowItem?.isEnabled = hasItem
        // Preview for a picture, QuickTime Player for a video
        if let openEditorItem {
            let label = isVideo ? String(localized: "Open in QuickTime Player") : String(localized: "Open in Preview")
            openEditorItem.label = label
            openEditorItem.paletteLabel = label
            openEditorItem.toolTip = isVideo ? String(localized: "Trim, record or export in QuickTime Player") : String(localized: "Edit, mark up, crop or export in Preview")
            openEditorItem.image = NSImage(systemSymbolName: isVideo ? "play.rectangle" : "pencil.tip.crop.circle", accessibilityDescription: label)
        }
        if let inspectorButton {
            let label = isInspectorShown ? String(localized: "Hide Inspector") : String(localized: "Show Inspector")
            inspectorButton.label = label
            inspectorButton.toolTip = label
            inspectorButton.image = NSImage(systemSymbolName: isInspectorShown ? "info.circle.fill" : "info.circle", accessibilityDescription: label)
        }
        content.setStepping(canStepBack: back, canStepForward: forward)
    }

    /// The pointer is over the picture (the test driver cannot move a pointer).
    func setHovering(_ on: Bool) { content.setHovering(on) }

    // MARK: the filmstrip

    var isFilmstripShown: Bool { !filmstrip.isHidden }

    func setFilmstrip(shown: Bool) {
        memory.showsFilmstrip = shown
        filmstrip.isHidden = !shown
        saveMemory()
    }

    // MARK: full screen, the window's frame

    func windowWillEnterFullScreen(_ notification: Notification) {
        isChangingFullScreen = true
        // the picture on black, the bars out of the way (the toolbar slides in at the top edge, the filmstrip is off)
        window?.backgroundColor = .black
        window?.appearance = NSAppearance(named: .darkAqua)
        filmstrip.isHidden = true
    }

    func windowDidEnterFullScreen(_ notification: Notification) { isChangingFullScreen = false }

    func windowWillExitFullScreen(_ notification: Notification) {
        isChangingFullScreen = true
        // left by the green button or ⌃⌘F while the show ran (the show's own end clears `running` first): the show is over too, and the
        // toolbar and inspector come back — the window is already on its way out of full screen, so the show does not ask for it again
        if slideshow.running {
            slideshow.enteredFullScreen = false
            endSlideshow()
        }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        isChangingFullScreen = false
        window?.backgroundColor = .windowBackgroundColor
        window?.appearance = nil
        filmstrip.isHidden = !memory.showsFilmstrip
        canvas.takeKeyboard()
    }

    func windowDidMove(_ notification: Notification) { scheduleRememberFrame() }
    func windowDidResize(_ notification: Notification) { scheduleRememberFrame() }

    /// A drag or a resize moves the window many times a second: the frame is written once it has rested.
    private func scheduleRememberFrame() {
        frameTask?.cancel()
        frameTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.rememberFrame()
        }
    }
    private var frameTask: Task<Void, Never>?

    private func rememberFrame() {
        guard let window, window.isVisible, !window.styleMask.contains(.fullScreen), !isChangingFullScreen else { return }
        let frame = SessionFrame(window.frame)
        guard frame != memory.frame else { return }
        memory.frame = frame
        saveMemory()
    }

    func saveMemory() { try? services.settings.set(ImageViewerMemory.namespace, memory) }

    /// The remembered frame (the test state).
    var rememberedFrame: SessionFrame? { memory.frame }

    // MARK: closing

    func windowWillClose(_ notification: Notification) {
        guard !isClosed else { return }
        isClosed = true
        frameTask?.cancel()
        rememberFrame()
        selectTask?.cancel()
        subscriptions.forEach { $0.cancel() }
        subscriptions = []
        loader.removeAll()
        content.tearDown()
        canvas.clear()
        liveText.reset()  // nothing is kept of the last picture's analysis (it holds the decoded bitmap) once the viewer is closed
        sequence = nil
        if KeyWindowCommands.simulated === self { KeyWindowCommands.simulated = nil }
        ViewerMenuKeys.release()
        endSlideshowForClose()
        clearNotice()
        turnChain?.cancel()
        ImageViewerCoordinator.shared.closed(self)
    }

    // MARK: menu lines (CommandHandlingWindow)

    private static let answered: Set<String> = [
        "preview.zoom-in", "preview.zoom-out", "preview.zoom-fit", "preview.zoom-actual", "tab.close",
        "imageviewer.previous", "imageviewer.next", "imageviewer.first", "imageviewer.last", "imageviewer.filmstrip",
        // X18: the browser's own lines that mean the same thing here (their ids, so one line in the menu bar, one chord) …
        "file.trash", "file.get-info", "file.share", "search.reveal",
        // … and the viewer's own
        "imageviewer.rotate-left", "imageviewer.rotate-right", "imageviewer.print", "imageviewer.desktop-picture", "imageviewer.open-editor",
        "imageviewer.slideshow", "imageviewer.trim",
    ]

    func answers(_ id: String) -> Bool { Self.answered.contains(id) }

    func isEnabled(_ id: String) -> Bool {
        let hasItem = sequence != nil && !isClosed
        switch id {
        case "preview.zoom-in": return canvas.canZoomIn
        case "preview.zoom-out": return canvas.canZoomOut
        case "preview.zoom-fit": return canvas.canZoomToFit
        case "preview.zoom-actual": return canvas.canActualSize
        case "imageviewer.previous", "imageviewer.first": return sequence?.canStepBack ?? false
        case "imageviewer.next", "imageviewer.last": return sequence?.canStepForward ?? false
        case "tab.close", "imageviewer.filmstrip": return true
        case "file.trash", "file.get-info", "file.share", "search.reveal", "imageviewer.open-editor", "imageviewer.slideshow": return hasItem
        case "imageviewer.rotate-left", "imageviewer.rotate-right", "imageviewer.print", "imageviewer.desktop-picture": return canRotate
        case "imageviewer.trim": return canTrim
        default: return false
        }
    }

    func menuTitle(for id: String) -> String? {
        switch id {
        case "tab.close": String(localized: "Close Window")
        case "imageviewer.filmstrip": isFilmstripShown ? String(localized: "Hide Filmstrip") : String(localized: "Show Filmstrip")
        case "file.get-info": isInspectorShown ? String(localized: "Hide Inspector") : String(localized: "Show Inspector")
        case "imageviewer.open-editor": isVideo ? String(localized: "Open in QuickTime Player") : String(localized: "Open in Preview")
        case "imageviewer.slideshow": isSlideshowRunning ? String(localized: "End Slideshow") : String(localized: "Start Slideshow")
        default: nil
        }
    }

    func isChecked(_ id: String) -> Bool? { nil }

    func run(_ id: String) {
        switch id {
        case "preview.zoom-in": canvas.zoomIn()
        case "preview.zoom-out": canvas.zoomOut()
        case "preview.zoom-fit": canvas.zoomToFit()
        case "preview.zoom-actual": canvas.actualSize()
        case "imageviewer.previous": step(-1)
        case "imageviewer.next": step(1)
        case "imageviewer.first": home()
        case "imageviewer.last": end()
        case "imageviewer.filmstrip": setFilmstrip(shown: !isFilmstripShown)
        case "tab.close": window?.performClose(nil)
        case "file.trash": trashCurrent()
        case "file.get-info": toggleInspector()
        case "file.share": shareCurrent()
        case "search.reveal": showInEnclosingFolder()
        case "imageviewer.rotate-left": rotate(quarterTurns: -1)
        case "imageviewer.rotate-right": rotate(quarterTurns: 1)
        case "imageviewer.print": printCurrent()
        case "imageviewer.desktop-picture": setDesktopPicture()
        case "imageviewer.open-editor": openInEditor()
        case "imageviewer.slideshow": isSlideshowRunning ? endSlideshow() : startSlideshow()
        case "imageviewer.trim": beginTrim()
        default: break
        }
    }

    // MARK: who owns the menu bar

    /// The viewer is the key window (or, under e2e, a test says so): its lines take their chords (⌘L, ⌘R, ⌘T — see `ViewerMenuKeys`).
    func windowDidBecomeKey(_ notification: Notification) { ViewerMenuKeys.claim() }

    func windowDidResignKey(_ notification: Notification) { if KeyWindowCommands.simulated !== self { ViewerMenuKeys.release() } }

    /// e2e: the viewer counts as the key window for the menus (`imageviewer.test.make-key`) — and then owns the chords, as a key window does.
    func simulateKey(_ on: Bool) {
        KeyWindowCommands.simulated = on ? self : nil
        if on { ViewerMenuKeys.claim() } else { ViewerMenuKeys.release() }
    }

    /// The items left the sequence (trashed): the viewer moves on at once, without waiting for the folder to say so.
    func removeFromSequence(_ gone: Set<URL>) {
        guard var next = sequence, !isClosed else { return }
        let change = next.removing(where: { gone.contains($0.fileNormalized) || gone.contains($0) })
        applyChange(change, to: next)
    }

    // MARK: test state

    var testState: [String: Any] {
        var state: [String: Any] = [
            "open": !isClosed && sequence != nil, "windowNumber": window?.windowNumber ?? 0, "title": window?.title ?? "",
            "subtitle": window?.subtitle ?? "", "filmstrip": isFilmstripShown, "fullScreen": window?.styleMask.contains(.fullScreen) ?? false,
            "isChangingFullScreen": isChangingFullScreen, "shownCount": shownCount, "followedChanges": followedChanges,
            "paneSelections": paneSelections, "isVisible": window?.isVisible ?? false,
            "tabbingDisallowed": window?.tabbingMode == .disallowed,
            "isKeyForCommands": KeyWindowCommands.current === self,
            "ready": loader.readyPaths, "running": loader.runningCount, "aheadRequests": loader.aheadRequests,
            "background": window?.backgroundColor.usingColorSpace(.deviceRGB).map { $0.redComponent + $0.greenComponent + $0.blueComponent < 0.05 ? "black" : "default" } ?? "",
        ]
        if let sequence {
            state["path"] = sequence.current.path
            state["index"] = sequence.index
            state["count"] = sequence.count
            state["items"] = sequence.items.map(\.path)
            state["canStepBack"] = sequence.canStepBack
            state["canStepForward"] = sequence.canStepForward
            state["kind"] = currentKind.rawValue
        }
        for (key, value) in content.presentationState { state[key] = value }
        state["playing"] = content.video.isPlaying
        switch source {
        case .folder(let pane): state["source"] = "folder"; state["folder"] = pane.path.path
        case .fixed: state["source"] = "fixed"
        }
        if let window {
            let f = window.frame
            state["frame"] = ["x": f.origin.x, "y": f.origin.y, "width": f.width, "height": f.height]
        }
        if let remembered = memory.frame {
            state["rememberedFrame"] = ["x": remembered.x, "y": remembered.y, "width": remembered.width, "height": remembered.height]
        }
        state["filmstripPaths"] = filmstrip.urls.count
        state["filmstripCurrent"] = filmstrip.currentIndex
        state["filmstripVisible"] = filmstrip.visiblePaths
        state["filmstripBadges"] = filmstrip.badges
        state["zoom"] = canvas.testState
        state["hover"] = content.testState
        // X18
        state["inspectorShown"] = isInspectorShown
        state["inspector"] = inspectorViewController.testState
        state["turnsWritten"] = turnsWritten
        state["screenOnlyTurns"] = screenOnlyTurns.map { ["path": $0.key.path, "turns": $0.value] }
        state["printed"] = printed
        state["enclosingShown"] = enclosingShown
        state["desktopPictures"] = services.opener.desktopPictures
        state["copy"] = ["types": ViewerClipboard.lastTypes, "image": ViewerClipboard.pastedImageSize() as Any]
        state["slideshow"] = slideshowTestState
        state["trim"] = trimTestState
        state["menuKeysClaimed"] = ViewerMenuKeys.isClaimed
        state["liveText"] = liveTextTestState
        state["toolbarItems"] = (window?.toolbar?.items ?? []).flatMap { item -> [NSToolbarItem] in
            (item as? NSToolbarItemGroup).map { [item] + $0.subitems } ?? [item]
        }.map { ["id": $0.itemIdentifier.rawValue, "enabled": $0.isEnabled, "label": $0.label] }
        return state
    }
}

/// The window itself: ←, →, Home, End and Esc are the viewer's wherever the keyboard is in it.
final class ImageViewerWindow: NSWindow {
    weak var viewerController: ImageViewerWindowController?

    override func keyDown(with event: NSEvent) {
        if viewerController?.handleKey(event) == true { return }
        super.keyDown(with: event)
    }

    /// Esc and Space act once per press: holding Space must not flicker a video between playing and paused, nor Esc close a second window.
    private static let oneShotKeys: Set<UInt16> = [53, 49]

    /// The keys the viewer owns are taken before whatever has the keyboard sees them: a video player would read ← → as seeking, Quick Look
    /// as its own.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, !event.isARepeat || !Self.oneShotKeys.contains(event.keyCode), viewerController?.handleKey(event) == true { return }
        super.sendEvent(event)
    }

    /// ⌘W closes THIS window — whatever the Close Window line of the browser behind it says.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if GetInfoCloseKey.matches(event) {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    // MARK: Edit ▸ Copy / Undo / Redo (X18)

    /// Edit ▸ Copy: the picture on show (the file and its image data); a paused video's frame on show.
    @objc func copy(_ sender: Any?) { viewerController?.copyCurrent() }

    /// Undo and Redo are the app's one file history (the viewer's turns and trims are steps in it, as are the browser's moves).
    @objc func undo(_ sender: Any?) { FileUndo.shared.undo() }

    @objc func redo(_ sender: Any?) { FileUndo.shared.redo() }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let undo = #selector(ImageViewerWindow.undo(_:)), redo = #selector(ImageViewerWindow.redo(_:))
        if item.action == undo || item.action == redo {
            let isUndo = item.action == undo
            item.title = isUndo ? FileUndo.shared.undoTitle : FileUndo.shared.redoTitle
            return isUndo ? FileUndo.shared.canUndo : FileUndo.shared.canRedo
        }
        if item.action == #selector(ImageViewerWindow.copy(_:)) { return viewerController?.canCopy ?? false }
        return super.validateMenuItem(item)
    }
}
