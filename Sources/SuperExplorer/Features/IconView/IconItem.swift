import AppKit
import CoreText
import SuperExplorerCore

/// A rounded rectangle in a semantic colour: the selection's backdrop behind an icon and the pill behind a name. Pure
/// content styling — the grid has no stock control for it (a table row has, a collection item has not).
final class RoundedFillView: NSView {
    var fill: NSColor? { didSet { needsDisplay = true } }
    var cornerRadius: CGFloat = 6 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let fill else { return }
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: cornerRadius, yRadius: cornerRadius).fill()
    }
}

/// One tile: the icon (or its Quick Look thumbnail), the name under it — wrapped to two lines, cut in the middle when it is
/// longer, as Finder does — and, under a folder, "12 items" in secondary text. Laid out by hand: the grid shows hundreds of
/// these while scrolling and a tile has five subviews that never change.
final class IconItemView: NSView {
    let backdrop = RoundedFillView()
    let imageView = NSImageView()
    let pill = RoundedFillView()
    let nameLabel = NSTextField(wrappingLabelWithString: "")
    let infoLabel = NSTextField(labelWithString: "")

    static let nameFont = NSFont.systemFont(ofSize: 12)
    static let infoFont = NSFont.systemFont(ofSize: 11)
    static var nameLineHeight: CGFloat { ceil(nameFont.ascender - nameFont.descender + nameFont.leading) }
    static var infoLineHeight: CGFloat { ceil(infoFont.ascender - infoFont.descender + infoFont.leading) }
    /// Two name lines and the info line: what a cell reserves under the icon.
    static var textBlockHeight: CGFloat { 2 * nameLineHeight + infoLineHeight + 2 }

    var metrics = IconGridMetrics(iconSize: IconGridMetrics.defaultIconSize) {
        didSet { if metrics != oldValue { showName(); needsLayout = true } }
    }
    private(set) var isSelectedLook = false
    private var fullName = ""

    /// Names already fitted to a label width (`"<width>|<name>"`): a scroll shows the same names again and again.
    private static var fitted: [String: String] = [:]
    /// A label set up exactly like the tiles' (but with no line limit), used to ask "how many lines does this take?" — the same
    /// layout code that will draw the name, so the answer cannot disagree with what is shown.
    private static let ruler: NSTextField = {
        let field = NSTextField(wrappingLabelWithString: "")
        field.font = nameFont
        field.alignment = .center
        field.lineBreakMode = .byWordWrapping
        field.maximumNumberOfLines = 0
        return field
    }()

    /// How wide `text` is on a single line.
    static func singleLineWidth(_ text: String) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: nameFont]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// How many lines `text` takes in a label `width` points wide.
    static func lineCount(of text: String, width: CGFloat) -> Int {
        ruler.stringValue = text
        let height = ruler.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10_000)).height ?? nameLineHeight
        return max(1, Int((height / nameLineHeight).rounded()))
    }

    /// The name as it is shown: whole when two lines hold it, else its start and its end with an ellipsis in the middle.
    static func displayName(_ name: String, width: CGFloat) -> String {
        // nearly every name fits on one line: a Core Text measure of one line (microseconds) says so without asking the label
        if singleLineWidth(name) <= width - 8 { return name }
        let key = "\(Int(width))|\(name)"
        if let known = fitted[key] { return known }
        let shown = NameFitting.fit(name, maxLines: 2) { lineCount(of: $0, width: width) }
        if fitted.count > 20_000 { fitted.removeAll(keepingCapacity: true) }
        fitted[key] = shown
        return shown
    }

    private func showName() { nameLabel.stringValue = Self.displayName(fullName, width: metrics.labelWidth) }

    override var isFlipped: Bool { true }

    /// The whole tile is one target: a press on its picture or its name is a press on the tile (never on the image view or the
    /// label), and the first click in an inactive window selects it, as in Finder.
    override func hitTest(_ point: NSPoint) -> NSView? { bounds.contains(convert(point, from: superview)) ? self : nil }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        backdrop.cornerRadius = 8
        pill.cornerRadius = 4
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.isEditable = false
        imageView.animates = false
        nameLabel.font = Self.nameFont
        nameLabel.alignment = .center
        nameLabel.lineBreakMode = .byWordWrapping
        nameLabel.maximumNumberOfLines = 2
        nameLabel.usesSingleLineMode = false
        nameLabel.isSelectable = false
        nameLabel.drawsBackground = false
        nameLabel.cell?.truncatesLastVisibleLine = true
        infoLabel.font = Self.infoFont
        infoLabel.alignment = .center
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.drawsBackground = false
        for v in [backdrop, imageView, pill, nameLabel, infoLabel] as [NSView] {
            addSubview(v)
            v.setAccessibilityElement(false)
        }
        applySelection(selected: false, emphasized: true)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: content

    func setName(_ name: String, path: String) {
        fullName = name
        showName()
        setAccessibilityIdentifier("entry:\(path)")
        setAccessibilityLabel(name)
        needsLayout = true
    }

    func setInfo(_ text: String?) {
        infoLabel.stringValue = text ?? ""
        infoLabel.isHidden = text == nil
        needsLayout = true
    }

    func setImage(_ image: NSImage?) { imageView.image = image }

    /// The selection look. `emphasized` = the window is the active one (an inactive window draws its selection grey).
    func applySelection(selected: Bool, emphasized: Bool) {
        isSelectedLook = selected
        backdrop.fill = selected ? .unemphasizedSelectedContentBackgroundColor : nil
        pill.fill = selected ? (emphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor) : nil
        nameLabel.textColor = selected && emphasized ? .alternateSelectedControlTextColor : .labelColor
    }

    // MARK: layout

    /// Where the icon is drawn (the thumbnail's box), in this view's coordinates.
    var iconRect: NSRect {
        NSRect(
            x: ((bounds.width - metrics.iconSize) / 2).rounded(), y: IconGridMetrics.verticalPadding, width: metrics.iconSize,
            height: metrics.iconSize)
    }

    override func layout() {
        super.layout()
        let rect = iconRect
        imageView.frame = rect
        backdrop.frame = rect
        let labelWidth = metrics.labelWidth
        nameLabel.preferredMaxLayoutWidth = labelWidth
        let fit = nameLabel.intrinsicContentSize
        let nameWidth = min(ceil(fit.width), labelWidth)
        let nameHeight = min(ceil(fit.height), 2 * Self.nameLineHeight)
        let textTop = rect.maxY + IconGridMetrics.iconToTextGap
        nameLabel.frame = NSRect(x: ((bounds.width - labelWidth) / 2).rounded(), y: textTop, width: labelWidth, height: nameHeight)
        pill.frame = NSRect(x: ((bounds.width - nameWidth) / 2).rounded() - 4, y: textTop - 1, width: nameWidth + 8, height: nameHeight + 2)
        infoLabel.frame = NSRect(x: 0, y: textTop + nameHeight + 1, width: bounds.width, height: Self.infoLineHeight)
    }

    // MARK: accessibility — one element per tile: its name, selected or not

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .cell }
    override func isAccessibilitySelected() -> Bool { isSelectedLook }
    override func accessibilityChildren() -> [Any]? { [] }
    override func accessibilityValue() -> Any? { infoLabel.isHidden ? nil : infoLabel.stringValue }
}

/// A tile of the icon grid: owns the view and the background work for its file (the thumbnail, a folder's item count), which
/// it cancels the moment the tile is reused — a tile that scrolled away asks Quick Look for nothing more.
final class IconItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("icon-item")

    private(set) var entry: FileEntry?
    private(set) var thumbnail: Thumbnail?
    private(set) var thumbnailIsExact = false
    private var metrics = IconGridMetrics(iconSize: IconGridMetrics.defaultIconSize)
    private var scale: CGFloat = 2
    private var thumbnailTask: Task<Void, Never>?
    private var countTask: Task<Void, Never>?

    var tile: IconItemView { view as! IconItemView }

    override func loadView() {
        view = IconItemView(frame: NSRect(x: 0, y: 0, width: 96, height: 100))
    }

    override var isSelected: Bool { didSet { refreshSelection() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { refreshSelection() } }

    override func prepareForReuse() {
        super.prepareForReuse()
        stopWork()
        entry = nil
        thumbnail = nil
        tile.setImage(nil)
        tile.setInfo(nil)
    }

    /// The tile left the screen (or is being reused): drop the background work for its file.
    func stopWork() {
        thumbnailTask?.cancel()
        thumbnailTask = nil
        countTask?.cancel()
        countTask = nil
    }

    // MARK: configuring

    func configure(with entry: FileEntry, metrics: IconGridMetrics, scale: CGFloat) {
        stopWork()
        self.entry = entry
        self.metrics = metrics
        self.scale = scale
        tile.metrics = metrics
        tile.setName(entry.name, path: entry.url.path)
        tile.setInfo(nil)
        showImage()
        if entry.isDirectory { loadCount() }
        refreshSelection()
    }

    /// The icon size changed (the slider): redraw at the new size, asking Quick Look only when no cached size will do.
    func update(metrics: IconGridMetrics) {
        guard entry != nil, metrics != self.metrics else { return }
        self.metrics = metrics
        tile.metrics = metrics
        showImage()
    }

    private func showImage() {
        guard let entry else { return }
        thumbnailTask?.cancel()
        thumbnailTask = nil
        let size = metrics.iconSize
        let service = ThumbnailService.shared
        guard ThumbnailPolicy.wantsThumbnail(entry), !service.isKnownWithout(entry, size: size) else {
            showPlainIcon(for: entry)
            return
        }
        if let hit = service.cached(for: entry, size: size) {
            show(hit.thumbnail, exact: hit.isExact)
            if hit.isExact { return }
        } else {
            showPlainIcon(for: entry)
        }
        let scale = scale
        thumbnailTask = Task { [weak self] in
            let made = await service.thumbnail(for: entry, size: size, scale: scale)
            guard !Task.isCancelled, let self, self.entry?.url == entry.url, let made else { return }
            self.show(made, exact: true)
        }
    }

    private func showPlainIcon(for entry: FileEntry) {
        thumbnail = nil
        thumbnailIsExact = false
        tile.setImage(BakedIcons.shared.icon(for: entry, points: metrics.iconSize, scale: scale))
    }

    private func show(_ made: Thumbnail, exact: Bool) {
        thumbnail = made
        thumbnailIsExact = exact
        tile.setImage(made.image)
    }

    /// Count (or recount) what a folder holds. Shows the remembered count at once, then the fresh one.
    func loadCount() {
        guard let entry, entry.isDirectory else { return }
        countTask?.cancel()
        let url = entry.url
        let counts = FolderItemCounts.shared
        if let known = counts.remembered(url), let n = known.count { tile.setInfo(Formatting.itemCount(n)) }
        countTask = Task { [weak self] in
            let n = await counts.count(for: url)
            guard !Task.isCancelled, let self, self.entry?.url == url else { return }
            self.tile.setInfo(n.map(Formatting.itemCount))
        }
    }

    // MARK: selection

    /// Is the window the active one? (An e2e app is never active, and a table in an inactive window would draw grey too.)
    private var isEmphasized: Bool { (view.window?.isKeyWindow ?? false) || AppServices.shared.environment.isE2E }

    func refreshSelection() {
        let selected = (isSelected && highlightState != .forDeselection) || highlightState == .forSelection
        tile.applySelection(selected: selected, emphasized: isEmphasized)
    }

    // MARK: what a test may look at

    var infoText: String { tile.infoLabel.isHidden ? "" : tile.infoLabel.stringValue }
}
