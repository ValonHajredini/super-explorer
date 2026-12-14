import AppKit
import SuperExplorerCore

/// The filmstrip along the bottom of the viewer: one tile per picture of the sequence (the gallery strip's tile and thumbnail size, so
/// the cache the icon and gallery views fill is reused), the one on show with the selection's ring, kept in the middle. A click shows
/// that picture. The strip is a bottom accessory of the content (`NSSplitViewItem.addBottomAlignedAccessoryViewController`), so the
/// system draws its edge — View ▸ Hide Filmstrip just hides the accessory.
final class FilmstripAccessory: NSSplitViewItemAccessoryViewController, NSCollectionViewDataSource {
    private let scroll = GalleryScrollView()
    private let strip = FilmstripView()
    private let layout = NSCollectionViewFlowLayout()
    private(set) var urls: [URL] = []
    private(set) var currentIndex = 0
    private var lastWidth: CGFloat = 0

    /// A tile was clicked: show picture number `index`.
    var onPick: ((Int) -> Void)? {
        get { strip.onPick }
        set { strip.onPick = newValue }
    }

    override func loadView() {
        layout.scrollDirection = .horizontal
        layout.itemSize = NSSize(width: GalleryLayout.itemSide, height: GalleryLayout.itemSide)
        layout.minimumInteritemSpacing = GalleryLayout.itemSpacing
        layout.minimumLineSpacing = GalleryLayout.itemSpacing
        strip.collectionViewLayout = layout
        strip.dataSource = self
        strip.isSelectable = false  // the viewer keeps the one on show itself (`currentIndex`); a click is `onPick`
        strip.backgroundColors = [.clear]
        strip.register(FilmstripItem.self, forItemWithIdentifier: FilmstripItem.identifier)
        strip.setAccessibilityIdentifier("imageviewer.filmstrip")
        strip.setAccessibilityLabel(String(localized: "Pictures"))

        scroll.documentView = strip
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.scrollerStyle = .overlay
        scroll.frame = NSRect(x: 0, y: 0, width: 600, height: GalleryLayout.stripHeight)
        // an accessory takes the height its view asks for
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.heightAnchor.constraint(equalToConstant: GalleryLayout.stripHeight).isActive = true
        view = scroll
        automaticallyAppliesContentInsets = true
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        guard view.bounds.width != lastWidth else { return }
        lastWidth = view.bounds.width
        // the first and the last tile can sit in the middle of the strip
        let inset = GalleryLayout.centeringInset(viewport: view.bounds.width)
        layout.sectionInset = NSEdgeInsets(top: GalleryLayout.stripPadding, left: inset, bottom: GalleryLayout.stripPadding, right: inset)
        layout.invalidateLayout()
        centerCurrent()
    }

    /// The sequence changed (or opened): these tiles, this one on show.
    func update(urls new: [URL], current: Int) {
        if new != urls {
            urls = new
            currentIndex = current
            strip.reloadData()
        } else {
            setCurrent(current)
            return
        }
        centerCurrent()
    }

    /// Another picture is on show: its tile gets the ring and comes to the middle.
    func setCurrent(_ index: Int) {
        guard index != currentIndex else { return }
        let old = currentIndex
        currentIndex = index
        for position in [old, index] {
            (strip.item(at: IndexPath(item: position, section: 0)) as? FilmstripItem)?.setCurrent(position == index)
        }
        centerCurrent()
    }

    /// The tile on show in the middle of the strip: worked out from the layout (not `scrollToItems`, which reads the layout before it has
    /// caught up with a new width), then clamped by the clip view.
    private func centerCurrent() {
        guard urls.indices.contains(currentIndex), view.bounds.width > 0 else { return }
        layout.invalidateLayout()
        strip.layoutSubtreeIfNeeded()
        guard let frame = layout.layoutAttributesForItem(at: IndexPath(item: currentIndex, section: 0))?.frame else { return }
        let clip = scroll.contentView
        let x = frame.midX - clip.bounds.width / 2
        clip.scroll(to: clip.constrainBoundsRect(NSRect(x: x, y: clip.bounds.origin.y, width: clip.bounds.width, height: clip.bounds.height)).origin)
        scroll.reflectScrolledClipView(clip)
    }

    /// The tile of a picture, when it is on screen (the test driver clicks through the accessibility tree; this is for state).
    var visiblePaths: [String] { strip.visibleItems().compactMap { ($0 as? FilmstripItem)?.url?.path } }

    /// The video tiles on screen and their badge texts ("" while the duration is still being read): path → text.
    var badges: [String: String] {
        var result: [String: String] = [:]
        for case let item as FilmstripItem in strip.visibleItems() {
            if let url = item.url, ImageViewerCoordinator.kind(of: url) == .video { result[url.path] = item.badgeText ?? "" }
        }
        return result
    }

    // MARK: data source

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int { urls.count }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: FilmstripItem.identifier, for: indexPath)
        (item as? FilmstripItem)?.configure(url: urls[indexPath.item], isCurrent: indexPath.item == currentIndex)
        return item
    }
}

/// The strip's collection view: it never takes the keyboard (the picture does) and a press on a tile is a pick.
final class FilmstripView: NSCollectionView {
    var onPick: ((Int) -> Void)?
    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        guard let hit = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else { return }
        onPick?(hit.item)
    }
}

/// One tile: the picture's thumbnail (its icon until Quick Look has made it), cancelled the moment the tile is reused.
final class FilmstripItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("imageviewer-filmstrip-item")

    private(set) var url: URL?
    private var thumbnailTask: Task<Void, Never>?
    private var durationTask: Task<Void, Never>?
    private let badge = VideoBadgeView()
    private var tile: GalleryTileView { view as! GalleryTileView }

    /// The text of the video badge on this tile ("0:02"), when it is one (the test state and the tile's accessibility value).
    var badgeText: String? { badge.isHidden ? nil : badge.text }

    /// Durations read already (the probe reads a header; a tile that scrolls back does not read it again).
    @MainActor private static var durations: [URL: Double] = [:]

    override func loadView() {
        let tile = GalleryTileView(frame: NSRect(x: 0, y: 0, width: GalleryLayout.itemSide, height: GalleryLayout.itemSide))
        badge.isHidden = true
        badge.autoresizingMask = [.minXMargin, .minYMargin]
        tile.addSubview(badge)
        view = tile
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        thumbnailTask?.cancel()
        thumbnailTask = nil
        durationTask?.cancel()
        durationTask = nil
        badge.isHidden = true
        url = nil
        tile.setImage(nil)
    }

    func configure(url: URL, isCurrent: Bool) {
        thumbnailTask?.cancel()
        self.url = url
        tile.configure(name: url.lastPathComponent, path: url.path, value: nil)
        tile.setImage(NSWorkspace.shared.icon(forFile: url.path))
        setCurrent(isCurrent)
        configureBadge(for: url)
        thumbnailTask = Task { [weak self] in
            let made = await ThumbnailService.shared.thumbnail(for: url, size: GalleryLayout.thumbnailSide, scale: 2)
            guard !Task.isCancelled, let self, self.url == url, let made else { return }
            tile.setImage(made.image)
        }
    }

    func setCurrent(_ current: Bool) { tile.applySelection(selected: current, emphasized: true) }

    /// A video's tile carries a play badge and, once its header is read, its duration.
    private func configureBadge(for url: URL) {
        durationTask?.cancel()
        guard ImageViewerCoordinator.kind(of: url) == .video else {
            badge.isHidden = true
            return
        }
        badge.set(duration: Self.durations[url].flatMap(ViewerKinds.durationBadge))
        place(badge)
        badge.isHidden = false
        guard Self.durations[url] == nil else { return }
        durationTask = Task { [weak self] in
            let seconds = await MediaProbe.probe(url)?.facts.duration
            guard !Task.isCancelled, let self, self.url == url, let seconds else { return }
            Self.durations[url] = seconds
            badge.set(duration: ViewerKinds.durationBadge(seconds))
            place(badge)
            tile.configure(name: url.lastPathComponent, path: url.path, value: badge.text)
        }
    }

    private func place(_ badge: VideoBadgeView) {
        let size = badge.fittingSize
        let inset: CGFloat = 8
        badge.frame = NSRect(x: tile.bounds.maxX - size.width - inset, y: tile.bounds.maxY - size.height - inset, width: size.width, height: size.height)
    }
}

/// The play glyph and the duration on a video's tile, on a dark capsule (a thumbnail can be any colour; white on black always reads).
final class VideoBadgeView: NSView {
    private let glyph = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let stack = NSStackView()

    var text: String? { label.isHidden ? nil : label.stringValue }

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        glyph.image = NSImage(systemSymbolName: "play.fill", accessibilityDescription: String(localized: "Video"))?
            .withSymbolConfiguration(.init(pointSize: 8, weight: .bold))
        glyph.contentTintColor = .white
        label.font = .monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
        label.textColor = .white
        stack.orientation = .horizontal
        stack.spacing = 3
        stack.edgeInsets = NSEdgeInsets(top: 2, left: 5, bottom: 2, right: 5)
        stack.setViews([glyph, label], in: .leading)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        setAccessibilityElement(false)
        label.isHidden = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    func set(duration: String?) {
        label.stringValue = duration ?? ""
        label.isHidden = duration == nil
        layoutSubtreeIfNeeded()
    }

    override var fittingSize: NSSize { stack.fittingSize }
}
