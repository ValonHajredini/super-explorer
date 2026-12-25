import AppKit
import SuperExplorerCore

/// The strip's scroll view. A strip scrolls sideways, so a mouse wheel (or a vertical swipe) over it moves it sideways too — as in
/// Finder's gallery; a sideways swipe on a trackpad is the scroll view's own.
///
/// It has **no scroll bar**, as in Finder's gallery: the strip follows the selection, and a wheel or a swipe moves it. A collection
/// view with a horizontal layout switches its scroll view's horizontal scroller back on, and where scroll bars are always shown (a
/// mouse is plugged in, or the user's setting) that bar takes 17 pt of the strip's 90: the tiles no longer fit their row and sit
/// against the strip's top edge. So the switch is ignored here.
final class GalleryScrollView: NSScrollView {
    override var hasHorizontalScroller: Bool {
        get { super.hasHorizontalScroller }
        set { super.hasHorizontalScroller = false }
    }

    override func scrollWheel(with event: NSEvent) {
        let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        guard abs(dy) > abs(dx), let document = documentView else {
            super.scrollWheel(with: event)
            return
        }
        // a wheel reports lines, a trackpad points; a swipe down (positive) moves the picture on, as in a vertical list
        let points = event.hasPreciseScrollingDeltas ? dy : dy * 10
        let maxX = max(0, document.frame.width - contentView.bounds.width)
        let x = min(max(0, contentView.bounds.origin.x - points), maxX)
        contentView.scroll(to: NSPoint(x: x, y: contentView.bounds.origin.y))
        reflectScrolledClipView(contentView)
    }
}

/// The strip's collection view: one row of tiles. Selection, ⌘ / ⇧ clicks, double-click and the menu are the icon grid's
/// (`IconCollectionView`); ← / → are the collection view's own (a horizontal flow layout steps to the tile beside it).
final class GalleryStripView: IconCollectionView {
    /// A mouse press / release is running: whatever it selects must not move the strip under the pointer until the click is over
    /// (the second click of a double-click lands where the first one did).
    private(set) var isMouseSelecting = false

    override func mouseDown(with event: NSEvent) {
        // A press beside the tiles (the strip's ends are empty so that the first and the last tile can sit in the middle) takes the
        // keyboard and nothing else: the icon grid's rubber band has no meaning in one row, and dropping the selection would blank
        // the preview — the gallery always shows an item.
        guard indexPathForItem(at: convert(event.locationInWindow, from: nil)) != nil else {
            window?.makeFirstResponder(self)
            return
        }
        isMouseSelecting = true
        defer { isMouseSelecting = false }
        super.mouseDown(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        isMouseSelecting = true
        defer { isMouseSelecting = false }
        super.mouseUp(with: event)
    }

    // One row: ↑ and ↓ have nowhere to go, with or without ⇧. The icon grid's ⇧ + arrow grows a two-dimensional range (here it turned
    // a ⌘-click selection into one); the collection view's own ↑ / ↓ find no tile above or below today, and stay that way whatever the
    // layout does. ← / → are the collection view's.
    override func moveUp(_ sender: Any?) {}
    override func moveDown(_ sender: Any?) {}
    override func moveUpAndModifySelection(_ sender: Any?) {}
    override func moveDownAndModifySelection(_ sender: Any?) {}

    /// Right-click on a tile selects it first (Finder); on empty space of the strip the selection stays — the preview must not go
    /// blank because the menu was opened beside a tile.
    override func menu(for event: NSEvent) -> NSMenu? {
        if let hit = indexPathForItem(at: convert(event.locationInWindow, from: nil)), !selectionIndexPaths.contains(hit) {
            selectionIndexPaths = [hit]
            onSelectionChanged?()
        }
        return menuProvider?(nil)
    }
}

/// A selection ring: a rounded outline in a semantic colour (a collection item has no stock selection look).
final class RingView: NSView {
    var color: NSColor? { didSet { needsDisplay = true } }
    var lineWidth: CGFloat = 3 { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = 12 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let color else { return }
        color.setStroke()
        let path = NSBezierPath(
            roundedRect: bounds.insetBy(dx: lineWidth / 2, dy: lineWidth / 2), xRadius: cornerRadius, yRadius: cornerRadius)
        path.lineWidth = lineWidth
        path.stroke()
    }
}

/// One tile of the strip: the file's Quick Look thumbnail (or its icon) with the selection's ring around it. No name — the preview
/// above carries it; the tooltip and VoiceOver say it for the tile.
final class GalleryTileView: NSView {
    let backdrop = RoundedFillView()
    let imageView = NSImageView()
    let ring = RingView()
    private(set) var isSelectedLook = false
    private(set) var isEmphasizedLook = true
    private(set) var valueText: String?

    override var isFlipped: Bool { true }

    /// The whole tile is one target: a press on its picture is a press on the tile.
    override func hitTest(_ point: NSPoint) -> NSView? {
        bounds.contains(convert(point, from: superview)) ? self : nil
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        backdrop.cornerRadius = 11
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.isEditable = false
        imageView.animates = false
        for v in [backdrop, imageView, ring] as [NSView] {
            addSubview(v)
            v.setAccessibilityElement(false)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func configure(name: String, path: String, value: String?) {
        setAccessibilityIdentifier("entry:\(path)")
        setAccessibilityLabel(name)
        toolTip = name
        valueText = value
    }

    func setImage(_ image: NSImage?) { imageView.image = image }

    /// The picture the tile shows right now (the test driver samples it — X16).
    var shownImage: NSImage? { imageView.image }

    /// The look of a folder tile a drag is over (D2): the selection's backdrop and ring in the accent colour — the icon grid's drop look.
    func applyDropTarget() {
        isSelectedLook = false
        backdrop.fill = NSColor.selectedContentBackgroundColor.withAlphaComponent(0.35)
        ring.color = .selectedContentBackgroundColor
    }

    func setCut(_ cut: Bool) {
        let alpha: CGFloat = cut ? ClipboardState.cutAlpha : 1
        guard imageView.alphaValue != alpha else { return }
        imageView.alphaValue = alpha
    }
    var isCutLook: Bool { imageView.alphaValue < 1 }

    /// A selected tile has the accent-coloured ring (grey while the window is inactive) on a grey backdrop, like the icon grid's.
    func applySelection(selected: Bool, emphasized: Bool) {
        isSelectedLook = selected
        isEmphasizedLook = emphasized
        backdrop.fill = selected ? .unemphasizedSelectedContentBackgroundColor : nil
        ring.color = selected ? (emphasized ? .selectedContentBackgroundColor : .tertiaryLabelColor) : nil
    }

    override func layout() {
        super.layout()
        let pad = GalleryLayout.tilePadding
        imageView.frame = bounds.insetBy(dx: pad, dy: pad)
        backdrop.frame = bounds.insetBy(dx: 1, dy: 1)
        ring.frame = bounds
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .cell }
    override func isAccessibilitySelected() -> Bool { isSelectedLook }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityValue() -> Any? { valueText }
}

/// A tile of the strip: owns the view and the background work for its file (the thumbnail), which it cancels the moment the tile is
/// reused — a tile that scrolled away asks Quick Look for nothing more.
final class GalleryItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("gallery-item")

    private(set) var entry: FileEntry?
    private(set) var thumbnail: Thumbnail?
    private var scale: CGFloat = 2
    private var thumbnailTask: Task<Void, Never>?
    /// A new picture is on its way because the file changed.
    private var asksAgain = false

    var tile: GalleryTileView { view as! GalleryTileView }

    override func loadView() {
        view = GalleryTileView(frame: NSRect(x: 0, y: 0, width: GalleryLayout.itemSide, height: GalleryLayout.itemSide))
    }

    override var isSelected: Bool { didSet { refreshSelection() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { refreshSelection() } }

    override func prepareForReuse() {
        super.prepareForReuse()
        stopWork()
        entry = nil
        thumbnail = nil
        tile.setImage(nil)
        tile.setCut(false)
    }

    func stopWork() {
        thumbnailTask?.cancel()
        thumbnailTask = nil
        asksAgain = false
    }

    /// The file was written to: its tile follows in place, as the icon grid's does (`IconItem.refresh`, X28).
    func refresh(with new: FileEntry) {
        guard let old = entry, old.url == new.url else { return }
        guard old.isDirectory == new.isDirectory, old.isPackage == new.isPackage else { return configure(with: new, scale: scale) }
        entry = new
        tile.configure(name: new.name, path: new.url.path, value: Self.accessibilityValue(for: new))
        showImage(again: true)
    }

    func configure(with entry: FileEntry, scale: CGFloat) {
        stopWork()
        self.entry = entry
        self.scale = scale
        tile.configure(name: entry.name, path: entry.url.path, value: Self.accessibilityValue(for: entry))
        refreshCut()
        showImage()
        refreshSelection()
    }

    /// "PNG image, 184 KB" (a folder: just "Folder"; counting every folder's items is the icon grid's cost, not the strip's).
    private static func accessibilityValue(for entry: FileEntry) -> String {
        GalleryCaption.detail(kind: entry.kind, isFolder: entry.isDirectory, isPackage: entry.isPackage, size: entry.size, itemCount: nil)
            .replacingOccurrences(of: " · ", with: ", ")
    }

    /// The tile's thumbnail — the 64 pt Quick Look bucket the icon grid also uses — or the file's icon; the thumbnail arrives in the
    /// background and is dropped if the tile was reused meanwhile.
    private func showImage(again: Bool = false) {
        guard let entry else { return }
        if again, asksAgain { return }  // it takes the file as it is then
        thumbnailTask?.cancel()
        thumbnailTask = nil
        asksAgain = false
        let size = GalleryLayout.thumbnailSide
        let service = ThumbnailService.shared
        guard ThumbnailPolicy.wantsThumbnail(entry), !service.isKnownWithout(entry, size: size) else {
            showPlainIcon(for: entry)
            return
        }
        if let hit = service.cached(for: entry, size: size) {
            show(hit.thumbnail)
            if hit.isExact { return }
        } else if !again || thumbnail == nil {
            showPlainIcon(for: entry)
        }
        let scale = scale
        asksAgain = again
        thumbnailTask = Task { [weak self] in
            if again { try? await Task.sleep(for: .milliseconds(500)) }
            guard !Task.isCancelled, let entry = self?.entry else { return }
            let made = await service.thumbnail(for: entry, size: size, scale: scale)
            guard !Task.isCancelled, let self, let now = self.entry, now.url == entry.url else { return }
            asksAgain = false
            if let made { show(made) } else if again { showPlainIcon(for: now) }
            if now != entry { showImage(again: true) }
        }
    }

    private func showPlainIcon(for entry: FileEntry) {
        thumbnail = nil
        tile.setImage(BakedIcons.shared.icon(for: entry, points: GalleryLayout.thumbnailSide, scale: scale))
    }

    private func show(_ made: Thumbnail) {
        thumbnail = made
        tile.setImage(made.image)
    }

    func refreshCut() {
        guard let entry else { return }
        tile.setCut(ClipboardState.shared.isCut(entry.url))
    }

    /// The folder's own icon may have changed: draw it again.
    func refreshIcon() {
        guard let entry, thumbnail == nil else { return }
        showPlainIcon(for: entry)
    }

    private var isEmphasized: Bool { (view.window?.isKeyWindow ?? false) || AppServices.shared.environment.isE2E }

    func refreshSelection() {
        if highlightState == .asDropTarget, (collectionView as? IconCollectionView)?.dragDrop?.isDropTarget(entry) == true {  // a drag is over this folder (D2)
            tile.applyDropTarget()
            return
        }
        let selected = (isSelected && highlightState != .forDeselection) || highlightState == .forSelection
        tile.applySelection(selected: selected, emphasized: isEmphasized)
    }

    /// What a tile drags (D2): its thumbnail, as the icon grid drags the icon — not the whole tile with its ring and backdrop.
    override var draggingImageComponents: [NSDraggingImageComponent] {
        guard let image = tile.imageView.image, image.size.width > 0, image.size.height > 0 else { return super.draggingImageComponents }
        let box = tile.imageView.frame
        let scale = min(box.width / image.size.width, box.height / image.size.height)
        let size = NSSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let part = NSDraggingImageComponent(key: .icon)
        part.contents = image
        // the tile is flipped (y grows downwards); dragging components are not
        part.frame = NSRect(x: box.midX - size.width / 2, y: tile.bounds.height - box.midY - size.height / 2, width: size.width, height: size.height)
        return [part]
    }
}
