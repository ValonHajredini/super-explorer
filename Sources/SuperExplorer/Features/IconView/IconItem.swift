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

/// A tile's name: a two-line wrapping label. Rename in place (F1's `InlineRename`) borrows it as its editable field and gives it
/// back as a single-line, scrolling one — so it turns itself into the label again when the editing ends.
final class TileNameField: NSTextField {
    var onEditingEnded: (() -> Void)?
    /// The grid takes the tile away under the editing (X28).
    var onTaken: (() -> Void)?

    func beLabel() {
        cell?.isScrollable = false
        cell?.wraps = true
        lineBreakMode = .byWordWrapping
        maximumNumberOfLines = 2
        usesSingleLineMode = false
        isSelectable = false
        isEditable = false
        drawsBackground = false
        cell?.truncatesLastVisibleLine = true
    }

    override func textDidEndEditing(_ notification: Notification) {
        // Nobody pressed Return or clicked elsewhere: the tile was scrolled out of sight, and the grid has hidden it to use it for another file.
        if isHiddenOrHasHiddenAncestor { onTaken?() }
        super.textDidEndEditing(notification)
        // after `InlineRename` has put back what it saved
        DispatchQueue.main.async { [weak self] in
            guard let self, self.currentEditor() == nil else { return }
            self.beLabel()
            self.onEditingEnded?()
        }
    }
}

/// One tile: the icon (or its Quick Look thumbnail), the name under it — wrapped to two lines, cut in the middle when it is
/// longer, as Finder does — and under it, in secondary text, "12 items" for a folder and the size for a file. A file also wears
/// its kind badge ("PDF", "MD"…, GridView artboard) at the bottom right of its picture. Laid out by hand: the grid shows hundreds
/// of these while scrolling and a tile has six subviews that never change.
final class IconItemView: NSView {
    let backdrop = RoundedFillView()
    let imageView = NSImageView()
    let badge = KindBadgeView()
    let pill = RoundedFillView()
    let nameLabel = TileNameField(wrappingLabelWithString: "")
    let infoLabel = NSTextField(labelWithString: "")
    /// The Finder tags' coloured dots (T1), in the info row in front of the info text.
    let tagDots = TagDotsView()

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

    /// Not over a name that is being typed (the icon size changed meanwhile): it is shown when the editing ends (X28).
    private func showName() {
        guard nameLabel.currentEditor() == nil else { return }
        nameLabel.stringValue = Self.displayName(fullName, width: metrics.labelWidth)
    }

    /// Where a tile in `cell` has the name `name`: for a name that is being edited while its tile is out of sight (X28).
    static func nameFrame(of name: String, inCell cell: NSRect, metrics: IconGridMetrics) -> NSRect {
        let width = metrics.labelWidth
        let icon = metrics.iconRect(inCell: NSRect(origin: .zero, size: cell.size))
        let lines = lineCount(of: displayName(name, width: width), width: width)
        return NSRect(
            x: cell.minX + ((cell.width - width) / 2).rounded(), y: cell.minY + icon.maxY + IconGridMetrics.iconToTextGap,
            width: width, height: CGFloat(min(lines, 2)) * nameLineHeight)
    }

    override var isFlipped: Bool { true }

    /// The whole tile is one target: a press on its picture or its name is a press on the tile (never on the image view or the
    /// label), and the first click in an inactive window selects it, as in Finder.
    /// (While the name is being edited, a click inside the field belongs to the field: it places the caret.)
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if nameLabel.currentEditor() != nil, nameLabel.frame.contains(local) { return super.hitTest(point) }
        // the margins and the room around a short name are background (MS1): the collection view then starts its rubber band
        return isOnFile(local) ? self : nil
    }

    /// Is `local` (this view's coordinates) on the icon or the name — the parts of a tile that ARE the file (Finder)?
    func isOnFile(_ local: NSPoint) -> Bool { iconRect.contains(local) || pill.frame.contains(local) }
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
        nameLabel.beLabel()
        nameLabel.onEditingEnded = { [weak self] in self?.showName(); self?.needsLayout = true }
        infoLabel.font = Self.infoFont
        infoLabel.alignment = .center
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.lineBreakMode = .byTruncatingTail
        infoLabel.drawsBackground = false
        badge.isHidden = true
        for v in [backdrop, imageView, badge, pill, nameLabel, infoLabel, tagDots] as [NSView] {
            addSubview(v)
            v.setAccessibilityElement(false)
        }
        tagDots.onChange = { [weak self] in self?.needsLayout = true }
        applySelection(selected: false, emphasized: true)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: content

    func setName(_ name: String, path: String) {
        fullName = name
        if nameLabel.currentEditor() == nil { nameLabel.beLabel() }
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

    /// The picture the tile shows right now (the test driver samples it — X16).
    var shownImage: NSImage? { imageView.image }

    /// Whose Finder tags the dots show (`nil` = none; the tile is being reused).
    func setTagsOf(_ url: URL?) { tagDots.url = url }

    /// The kind badge ("PDF"); `nil` = none (a folder, a package, a photo).
    func setBadge(_ text: String?, tone: KindBadge.Tone = .gray) {
        badgeText = text
        if let text { badge.show(text, tone: tone) }
        needsLayout = true
    }
    private(set) var badgeText: String?
    /// Is the badge on screen? (Not on icons too small to carry one.)
    var showsBadge: Bool { badgeText != nil && metrics.iconSize >= Self.smallestBadgedIcon }
    static let smallestBadgedIcon: CGFloat = 48

    /// A cut item is drawn faded until it is pasted (F1's `ClipboardState`), like a cut row of the list.
    func setCut(_ cut: Bool) {
        let alpha: CGFloat = cut ? ClipboardState.cutAlpha : 1
        guard imageView.alphaValue != alpha else { return }
        for v in [imageView, badge, nameLabel, infoLabel, tagDots] as [NSView] { v.alphaValue = alpha }
    }
    var isCutLook: Bool { imageView.alphaValue < 1 }

    /// Is `point` (window coordinates) on the name's text? (The slow-click rename asks.)
    func isOnName(windowPoint point: NSPoint) -> Bool { pill.frame.contains(convert(point, from: nil)) }

    /// The selection look. `emphasized` = the window is the active one (an inactive window draws its selection grey).
    func applySelection(selected: Bool, emphasized: Bool) {
        isSelectedLook = selected
        backdrop.fill = selected ? .unemphasizedSelectedContentBackgroundColor : nil
        pill.fill = selected ? (emphasized ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor) : nil
        nameLabel.textColor = selected && emphasized ? .alternateSelectedControlTextColor : .labelColor
    }

    // MARK: layout

    /// Where the icon is drawn (the thumbnail's box), in this view's coordinates.
    var iconRect: NSRect { metrics.iconRect(inCell: bounds) }

    override func layout() {
        super.layout()
        let rect = iconRect
        imageView.frame = rect
        backdrop.frame = rect
        badge.isHidden = !showsBadge
        if let badgeText, showsBadge {
            // at the bottom right of the picture, reaching past the page's edge as on the artboard
            let size = KindBadgeView.size(for: badgeText)
            badge.frame = NSRect(
                x: rect.maxX - (metrics.iconSize * 0.04).rounded() - size.width, y: rect.maxY - (metrics.iconSize * 0.12).rounded() - size.height,
                width: size.width, height: size.height)
        }
        let labelWidth = metrics.labelWidth
        nameLabel.preferredMaxLayoutWidth = labelWidth
        let fit = nameLabel.intrinsicContentSize
        let nameWidth = min(ceil(fit.width), labelWidth)
        let nameHeight = min(ceil(fit.height), 2 * Self.nameLineHeight)
        let textTop = rect.maxY + IconGridMetrics.iconToTextGap
        nameLabel.frame = NSRect(x: ((bounds.width - labelWidth) / 2).rounded(), y: textTop, width: labelWidth, height: nameHeight)
        pill.frame = NSRect(x: ((bounds.width - nameWidth) / 2).rounded() - 4, y: textTop - 1, width: nameWidth + 8, height: nameHeight + 2)
        let infoTop = textTop + nameHeight + 1
        let dotsWidth = tagDots.isHidden ? 0 : tagDots.intrinsicContentSize.width
        if dotsWidth == 0 {
            infoLabel.frame = NSRect(x: 0, y: infoTop, width: bounds.width, height: Self.infoLineHeight)
        } else {
            // the dots and the info text sit side by side, centred as one unit (dots first, as in Finder's list)
            let gap: CGFloat = infoLabel.isHidden ? 0 : 3
            let room = bounds.width - dotsWidth - gap
            let wanted = infoLabel.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: Self.infoLineHeight)).width ?? 0
            let textWidth = infoLabel.isHidden ? 0 : min(ceil(wanted), max(0, room))
            let start = max(0, ((bounds.width - dotsWidth - gap - textWidth) / 2).rounded())
            let dotsHeight = tagDots.intrinsicContentSize.height
            tagDots.frame = NSRect(x: start, y: infoTop + ((Self.infoLineHeight - dotsHeight) / 2).rounded(), width: dotsWidth, height: dotsHeight)
            infoLabel.frame = NSRect(x: start + dotsWidth + gap, y: infoTop, width: textWidth, height: Self.infoLineHeight)
        }
    }

    // MARK: accessibility — one element per tile: its name, selected or not

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .cell }
    override func isAccessibilitySelected() -> Bool { isSelectedLook }
    override func accessibilityChildren() -> [Any]? { [] }
    /// "18 items" for a folder, "PDF, 184 KB" for a file.
    override func accessibilityValue() -> Any? {
        var parts = [showsBadge ? badgeText : nil, infoLabel.isHidden ? nil : infoLabel.stringValue].compactMap { $0 }.filter { !$0.isEmpty }
        if !tagDots.tags.isEmpty { parts.append(String(localized: "Tags: \(TagStore.shared.accessibilityText(for: tagDots.tags))")) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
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
    /// A new picture is on its way because the file changed.
    private var asksAgain = false
    private var countTask: Task<Void, Never>?

    var tile: IconItemView { view as! IconItemView }

    override func loadView() {
        let tile = IconItemView(frame: NSRect(x: 0, y: 0, width: 96, height: 100))
        tile.nameLabel.onTaken = { [weak self] in self?.letGoOfName() }
        view = tile
    }

    /// The tile has left the screen, or is about to show another file. The name that is being edited in it stays with its file (X28).
    private func letGoOfName() {
        guard InlineRename.isEditing(in: view) else { return }
        (collectionView as? IconCollectionView)?.onNameLosesTile?(tile)
    }

    override var isSelected: Bool { didSet { refreshSelection() } }
    override var highlightState: NSCollectionViewItem.HighlightState { didSet { refreshSelection() } }

    override func prepareForReuse() {
        letGoOfName()
        super.prepareForReuse()
        stopWork()
        entry = nil
        thumbnail = nil
        tile.setImage(nil)
        tile.setInfo(nil)
        tile.setBadge(nil)
        tile.setCut(false)
        tile.setTagsOf(nil)
    }

    /// The tile left the screen (or is being reused): drop the background work for its file.
    func stopWork() {
        thumbnailTask?.cancel()
        thumbnailTask = nil
        asksAgain = false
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
        tile.setTagsOf(entry.url)
        if entry.isDirectory { tile.setInfo(nil) }
        showFacts(of: entry)
        refreshCut()
        showImage()
        if entry.isDirectory { loadCount() }
        refreshSelection()
    }

    /// The file was written to: what its tile says and shows follows, in place (X28). The name is the same; it may be the one that is being
    /// typed. The picture stays until there is a new one.
    func refresh(with new: FileEntry) {
        guard let old = entry, old.url == new.url else { return }
        guard old.isDirectory == new.isDirectory, old.isPackage == new.isPackage else { return configure(with: new, metrics: metrics, scale: scale) }
        entry = new
        showFacts(of: new)
        showImage(again: true)
        if new.isDirectory { loadCount() }
    }

    /// Under the name: a file's size, a package's kind (its size needs a walk); a folder's item count is counted in the background (`loadCount`).
    private func showFacts(of entry: FileEntry) {
        if entry.isPackage {
            tile.setInfo(entry.kind)
        } else if !entry.isDirectory {
            tile.setInfo(entry.size.map(Formatting.formatSize))
        }
        tile.setBadge(KindBadge.label(for: entry), tone: KindBadge.tone(forExtension: entry.ext))
    }

    /// The icon size changed (the slider): redraw at the new size, asking Quick Look only when no cached size will do.
    func update(metrics: IconGridMetrics) {
        guard entry != nil, metrics != self.metrics else { return }
        self.metrics = metrics
        tile.metrics = metrics
        showImage()
    }

    /// `again`: the file changed under the picture. A log that grows all the time gets a new one now and then: half a second passes before each,
    /// and the one that is on its way is not given up for the next.
    private func showImage(again: Bool = false) {
        guard let entry else { return }
        if again, asksAgain { return }  // it takes the file as it is then
        thumbnailTask?.cancel()
        thumbnailTask = nil
        asksAgain = false
        let size = metrics.iconSize
        let service = ThumbnailService.shared
        guard ThumbnailPolicy.wantsThumbnail(entry), !service.isKnownWithout(entry, size: size) else {
            showPlainIcon(for: entry)
            return
        }
        if let hit = service.cached(for: entry, size: size) {
            show(hit.thumbnail, exact: hit.isExact)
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
            if let made { show(made, exact: true) } else if again { showPlainIcon(for: now) }
            if now != entry { showImage(again: true) }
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

    func refreshCut() {
        guard let entry else { return }
        tile.setCut(ClipboardState.shared.isCut(entry.url))
    }

    /// The folder's own icon may have changed (a custom icon was set or removed): draw it again.
    func refreshIcon() {
        guard let entry, thumbnail == nil else { return }
        showPlainIcon(for: entry)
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
        if highlightState == .asDropTarget, (collectionView as? IconCollectionView)?.dragDrop?.isDropTarget(entry) == true {  // a drag is over this folder (D1)
            tile.applyDropTarget()
            return
        }
        var selected = (isSelected && highlightState != .forDeselection) || highlightState == .forSelection
        // a rubber band highlights every cell it touches; only the files whose icon or name it touches are taken (MS1)
        if highlightState != .none, let grid = collectionView as? IconCollectionView, grid.bandRect != nil, let path = grid.indexPath(for: self),
            !grid.bandTouches(path)
        {
            selected = isSelected
        }
        tile.applySelection(selected: selected, emphasized: isEmphasized)
    }

    // MARK: what a test may look at

    var infoText: String { tile.infoLabel.isHidden ? "" : tile.infoLabel.stringValue }
}
