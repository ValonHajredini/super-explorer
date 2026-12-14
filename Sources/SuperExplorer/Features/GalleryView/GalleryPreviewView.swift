import AppKit
import SuperExplorerCore

/// The big preview of the gallery: the selected item's picture (a photo keeping its shape, a document's first page) or, for what has
/// none, its big icon. One stock `NSImageView` placed by hand — the picture's own proportions decide its frame, never the area's.
final class GalleryPreviewView: NSView {
    enum Content: Equatable {
        case none
        /// The file's own big icon: a folder, an app, a file Quick Look has nothing for, and a picture that is still being made.
        case icon
        /// A picture of the file: `scalable` = a rendering Quick Look made for this size (a document page), else the file's own pixels.
        case picture(scalable: Bool)
    }

    /// Room around the picture inside the area.
    static let margin: CGFloat = 28
    /// The biggest an icon is drawn: macOS icons have nothing finer than 512 px.
    static let maxIconSide: CGFloat = 256

    private let imageView = NSImageView()
    private(set) var content: Content = .none
    private var naturalPixels: CGSize = .zero
    /// The right-click menu of the item on show.
    var menuProvider: (() -> NSMenu?)?
    /// A double-click on the picture opens the item.
    var onOpen: (() -> Void)?
    /// The area changed size enough to ask for another picture (after a layout).
    var onBoxChanged: (() -> Void)?
    private var lastReportedBox: CGSize = .zero
    /// Dragging the picture out (D2, `Features/DragDrop`): the item on show goes where a tile of the strip would.
    var dragOut: PreviewDragOut?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.imageAlignment = .alignCenter
        imageView.isEditable = false
        imageView.animates = false
        imageView.setAccessibilityIdentifier("gallery.preview")
        imageView.cell?.setAccessibilityIdentifier("gallery.preview")
        imageView.setAccessibilityRole(.image)
        addSubview(imageView)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// The area the picture may take (points).
    var pictureBox: CGSize {
        CGSize(width: max(0, bounds.width - 2 * Self.margin), height: max(0, bounds.height - 2 * Self.margin))
    }

    /// The frame of the picture on screen (view coordinates), for tests.
    var pictureFrame: NSRect { imageView.frame }
    var pictureImage: NSImage? { imageView.image }

    // MARK: content

    func clear() {
        content = .none
        naturalPixels = .zero
        imageView.image = nil
        setLabel(nil)
        needsLayout = true
    }

    /// The picture shown now (the test driver samples it — X16).
    var shownImage: NSImage? { imageView.image }

    func show(icon: NSImage, label: String) {
        content = .icon
        naturalPixels = .zero
        imageView.image = icon
        setLabel(label)
        needsLayout = true
    }

    func show(picture: GalleryPicture, label: String) {
        content = .picture(scalable: picture.isScalable)
        naturalPixels = picture.naturalPixels
        // the image is drawn into the frame `layout()` computes: its own point size only matters for a layout that has not run yet
        imageView.image = NSImage(cgImage: picture.cgImage, size: NSSize(width: CGFloat(picture.cgImage.width) / picture.scale, height: CGFloat(picture.cgImage.height) / picture.scale))
        setLabel(label)
        needsLayout = true
    }

    /// What VoiceOver says for the picture: the item's name (the view and its cell both carry it — the cell is what accessibility shows).
    private func setLabel(_ label: String?) {
        imageView.setAccessibilityLabel(label)
        imageView.cell?.setAccessibilityLabel(label)
    }

    func setCut(_ cut: Bool) { imageView.alphaValue = cut ? ClipboardState.cutAlpha : 1 }
    var isCutLook: Bool { imageView.alphaValue < 1 }

    // MARK: layout

    override func layout() {
        super.layout()
        let box = pictureBox
        switch content {
        case .none:
            imageView.frame = .zero
        case .icon:
            let side = min(Self.maxIconSide, box.width, box.height).rounded(.down)
            imageView.frame = centered(CGSize(width: side, height: side), in: box)
        case .picture(let scalable):
            let size = GalleryLayout.fit(
                pixels: naturalPixels, into: box, maxPointsPerPixel: scalable ? .infinity : GalleryLayout.maxPointsPerPixel)
            imageView.frame = centered(size, in: box)
        }
        // the size the loader keys on is the area in steps of 256 px: tell the controller only when the area really changed
        if abs(box.width - lastReportedBox.width) >= 1 || abs(box.height - lastReportedBox.height) >= 1 {
            lastReportedBox = box
            DispatchQueue.main.async { [weak self] in self?.onBoxChanged?() }
        }
    }

    private func centered(_ size: CGSize, in box: CGSize) -> NSRect {
        NSRect(
            x: (Self.margin + (box.width - size.width) / 2).rounded(), y: (Self.margin + (box.height - size.height) / 2).rounded(),
            width: size.width, height: size.height)
    }

    // MARK: mouse

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2, content != .none { onOpen?() } else {
            dragOut?.pressed(event)
            super.mouseDown(with: event)
        }
    }

    override func mouseDragged(with event: NSEvent) { dragOut?.dragged(event, in: self) }
    override func mouseUp(with event: NSEvent) { dragOut?.released() }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}

/// The name and, under it in secondary text, the kind and the size of the item on show. The name is a stock single-line text field:
/// Return (File ▸ Rename) turns it into the editable field (F1's `InlineRename`).
final class GalleryCaptionView: NSView {
    static let height: CGFloat = 46
    /// The widest the name field gets (a long name is cut in the middle).
    static let maxNameWidth: CGFloat = 420

    let nameField = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(labelWithString: "")
    var menuProvider: (() -> NSMenu?)?
    /// The URL whose name `nameField` shows (the slow click renames it).
    private(set) var entryURL: URL?

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        nameField.font = .systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
        nameField.alignment = .center
        nameField.lineBreakMode = .byTruncatingMiddle
        nameField.textColor = .labelColor
        nameField.setAccessibilityIdentifier("gallery.name")
        nameField.cell?.setAccessibilityIdentifier("gallery.name")
        detailLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        detailLabel.alignment = .center
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.setAccessibilityIdentifier("gallery.detail")
        detailLabel.cell?.setAccessibilityIdentifier("gallery.detail")
        addSubview(nameField)
        addSubview(detailLabel)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// Show an item. While its name is being edited the field is left alone (a listing that arrives must not end the rename).
    func show(url: URL?, name: String, detail: String) {
        entryURL = url
        if nameField.currentEditor() == nil { nameField.stringValue = name }
        detailLabel.stringValue = detail
        needsLayout = true
    }

    func setCut(_ cut: Bool) {
        let alpha: CGFloat = cut ? ClipboardState.cutAlpha : 1
        nameField.alphaValue = alpha
        detailLabel.alphaValue = alpha
    }

    override func layout() {
        super.layout()
        let nameWidth = min(Self.maxNameWidth, max(0, bounds.width - 40))
        let nameHeight = ceil(nameField.intrinsicContentSize.height) + 2
        let detailHeight = ceil(detailLabel.intrinsicContentSize.height)
        let top = ((bounds.height - nameHeight - detailHeight - 2) / 2).rounded(.down)
        nameField.frame = NSRect(x: ((bounds.width - nameWidth) / 2).rounded(), y: max(0, top), width: nameWidth, height: nameHeight)
        detailLabel.frame = NSRect(x: 20, y: nameField.frame.maxY + 2, width: max(0, bounds.width - 40), height: detailHeight)
    }

    override func menu(for event: NSEvent) -> NSMenu? { menuProvider?() }
}

/// The slow-click rename (F1): a click on the item's NAME — the text itself, not the empty rest of the caption.
extension GalleryCaptionView: EntryNameHitTesting {
    func entryNameURL(atWindowPoint point: NSPoint) -> URL? {
        guard let entryURL, nameField.currentEditor() == nil else { return nil }
        let local = nameField.convert(point, from: nil)
        let width = min(ceil(nameField.attributedStringValue.size().width) + 4, nameField.bounds.width)
        let text = NSRect(x: (nameField.bounds.width - width) / 2, y: 0, width: width, height: nameField.bounds.height)
        return text.contains(local) ? entryURL : nil
    }
}
