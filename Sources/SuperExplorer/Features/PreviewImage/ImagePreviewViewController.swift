import AppKit
import SuperExplorerCore

/// The image renderer of the preview pane: the picture fitted to the pane, pinch or ⌘+ / ⌘− to zoom, double-click to go back to
/// Fit (and between Fit and actual size), scroll to move around a zoomed picture, and a toolbar under it with the picture's size
/// and Fit / − / + / Rotate (Rotate turns the VIEW a quarter clockwise; it never touches the file). An `NSScrollView` with magnification does
/// the pinching, scrolling and centring natively; this class decides *what* the magnification is (Fit / a step / actual size).
final class ImagePreviewViewController: NSViewController, PreviewRendering, PreviewZoomable {
    private(set) var entry: FileEntry
    private let scrollView = ImageScrollView()
    private let canvas = CanvasImageView()
    private let statusLabel = NSTextField(labelWithString: "")
    private let fitButton = NSButton()
    private let zoomOutButton = NSButton()
    private let zoomInButton = NSButton()
    private let rotateButton = NSButton()
    private let toolbar = NSStackView()
    private let message = PreviewMessage.label()
    /// What is drawn (already turned by `rotation`), in points = pixels; and the picture as it was loaded.
    private var natural: CGSize?
    private var original: NSImage?
    private var rotation = 0
    /// "800 × 600" from the file's header (the decoded bitmap may be smaller than a huge picture).
    private var dimensions: String?
    private var isFit = true
    private var decodeTask: Task<Void, Never>?
    private var loadState = "loading"

    /// How many of these exist right now (the driver checks that the pane lets go of the ones the selection stepped past).
    private(set) static var live = 0

    init(entry: FileEntry) {
        self.entry = entry
        super.init(nibName: nil, bundle: nil)
        Self.live += 1
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// The pane lets go of a renderer the moment the selection moves on: its decode is cancelled with it (`decodeForPreview` leaves
    /// the queue, or its result is dropped).
    isolated deinit {
        decodeTask?.cancel()
        Self.live -= 1
    }

    override func loadView() {
        let root = NSView()
        root.setAccessibilityIdentifier("preview.image")
        root.setAccessibilityElement(false)
        view = root

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.allowsMagnification = true
        scrollView.maxMagnification = 8
        scrollView.minMagnification = 0.01
        scrollView.contentView = CenteringClipView()
        scrollView.contentView.drawsBackground = false
        scrollView.documentView = canvas
        scrollView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(scrollView)

        canvas.imageScaling = .scaleProportionallyUpOrDown
        canvas.animates = true
        canvas.isEditable = false
        canvas.setAccessibilityLabel(entry.name)
        canvas.setAccessibilityIdentifier("preview.image.canvas")
        canvas.onDoubleClick = { [weak self] in self?.doubleClicked() }
        scrollView.onDoubleClick = { [weak self] in self?.doubleClicked() }
        scrollView.setAccessibilityIdentifier("preview.image.scroll")
        scrollView.setAccessibilityLabel(entry.name)

        // the toolbar: "800 × 600 · Fit"  [Fit] [−] [+] [Rotate]
        statusLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setAccessibilityIdentifier("preview.image.status")
        // icon buttons (SF Symbols, like Preview's own toolbar); the symbol's description is the VoiceOver label
        for (button, symbol, label, action) in [
            (fitButton, "arrow.up.left.and.down.right.magnifyingglass", String(localized: "Zoom to Fit"), #selector(fitPressed)),
            (zoomOutButton, "minus.magnifyingglass", String(localized: "Zoom Out"), #selector(zoomOutPressed)),
            (zoomInButton, "plus.magnifyingglass", String(localized: "Zoom In"), #selector(zoomInPressed)),
            (rotateButton, "rotate.right", String(localized: "Rotate"), #selector(rotatePressed)),
        ] {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
            button.imagePosition = .imageOnly
            button.isBordered = false
            button.bezelStyle = .toolbar
            button.contentTintColor = .secondaryLabelColor
            button.target = self
            button.action = action
            button.controlSize = .small
            button.toolTip = label
            button.setContentHuggingPriority(.required, for: .horizontal)
            button.setContentCompressionResistancePriority(.required, for: .horizontal)
            button.widthAnchor.constraint(equalToConstant: 26).isActive = true
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        toolbar.orientation = .horizontal
        toolbar.spacing = 4
        toolbar.alignment = .centerY
        toolbar.setViews([statusLabel, spacer, fitButton, zoomOutButton, zoomInButton, rotateButton], in: .leading)
        toolbar.translatesAutoresizingMaskIntoConstraints = false
        toolbar.setAccessibilityIdentifier("preview.image.toolbar")
        toolbar.setAccessibilityLabel(String(localized: "Image controls"))
        root.addSubview(toolbar)

        message.isHidden = true
        PreviewMessage.center(message, in: root)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: toolbar.topAnchor, constant: -6),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbar.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            toolbar.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            toolbar.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            toolbar.heightAnchor.constraint(equalToConstant: 22),
        ])

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(userMagnified), name: NSScrollView.didEndLiveMagnifyNotification, object: scrollView)
        load()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if isFit { applyFit() } else { refreshChrome() }
    }

    // MARK: loading

    private func load() {
        decodeTask?.cancel()
        loadState = "loading"
        let url = entry.url
        decodeTask = Task { [weak self] in
            // the header first (no decoding): it says how big the picture is, and so in which passes to draw it
            let headerSize = await ImageDecoding.displaySize(of: url)
            let planned = headerSize.map { ImageDecodePlan.sides(width: Int($0.width), height: Int($0.height)) } ?? []
            // no plan = Quick Look's picture, or a file whose header says nothing: one request, `decode` knows what to do
            let sides = planned.isEmpty ? [ImageDecoding.maxPixelSize] : planned
            for (pass, side) in sides.enumerated() {
                // the detail waits until the picture has rested on screen a moment (a selection that moves on cancels the wait)
                if pass > 0, (try? await Task.sleep(for: .milliseconds(ImageDecodePlan.detailDelayMilliseconds))) == nil { return }
                // `self` is held only while a result is shown, never across a decode: the pane lets go of this controller the
                // moment the selection moves on, and its `deinit` cancels this task
                guard let decoded = await ImageDecoding.decodeForPreview(url, maxSide: side), !Task.isCancelled, let self else { return }
                if pass == 0 {
                    dimensions = headerSize.map { ImageZoom.dimensions(width: Int($0.width), height: Int($0.height)) }
                    show(decoded, fileSize: headerSize)
                } else {
                    sharpen(decoded)
                }
            }
        }
    }

    /// The detailed pass of a big picture arrived: the same picture with more pixels. Zoom, scroll and rotation stay as they are
    /// (the picture's size in points is the file's, whatever the bitmap holds); a pass that failed leaves the first one on screen.
    private func sharpen(_ decoded: ImageDecoding.Decoded) {
        guard case .bitmap(let cg) = decoded, let current = original, loadState == "loaded" else { return }
        original = NSImage(cgImage: cg, size: current.size)
        bitmapSide = max(cg.width, cg.height)
        draw()
    }

    /// The long side, in pixels, of the bitmap on screen (0 = not a bitmap: an SVG, an animated GIF).
    private var bitmapSide = 0

    /// - Parameter fileSize: the picture's real size in pixels (from its header). A bitmap decoded smaller than that (a very big
    ///   picture) is still the real size to the user: its zoom steps and "100 %" are the file's pixels, not the decoded ones.
    private func show(_ decoded: ImageDecoding.Decoded, fileSize: CGSize?) {
        let image: NSImage?
        switch decoded {
        case .bitmap(let cg):
            // 1 pixel = 1 point = 100 %
            let size = fileSize.flatMap { $0.width >= 1 && $0.height >= 1 ? $0 : nil } ?? NSSize(width: cg.width, height: cg.height)
            image = NSImage(cgImage: cg, size: size)
            bitmapSide = max(cg.width, cg.height)
        case .data(let data):
            image = NSImage(data: data)
            bitmapSide = 0
        case .failed: image = nil
        }
        guard let image, image.size.width > 0, image.size.height > 0 else {
            loadState = "failed"
            scrollView.isHidden = true
            toolbar.isHidden = true
            message.stringValue = String(localized: "This image can’t be shown. It may be damaged or unsupported.")
            message.isHidden = false
            return
        }
        loadState = "loaded"
        message.isHidden = true
        scrollView.isHidden = false
        toolbar.isHidden = false
        if dimensions == nil { dimensions = ImageZoom.dimensions(width: Int(image.size.width), height: Int(image.size.height)) }
        original = image
        draw()
        if isFit { applyFit() } else { refreshChrome() }
    }

    /// Put the picture, turned by `rotation`, into the canvas.
    private func draw() {
        guard let original else { return }
        let shown = Self.rotated(original, by: rotation)
        natural = shown.size
        canvas.image = shown
        canvas.frame = NSRect(origin: .zero, size: shown.size)
    }

    /// A quarter-turn copy of `image` (drawn lazily, so vectors stay sharp and big bitmaps are not copied).
    static func rotated(_ image: NSImage, by degrees: Int) -> NSImage {
        guard degrees % 360 != 0 else { return image }
        let size = ImageZoom.rotatedSize(image.size, rotation: degrees)
        return NSImage(size: size, flipped: false) { _ in
            let transform = NSAffineTransform()
            transform.translateX(by: size.width / 2, yBy: size.height / 2)
            transform.rotate(byDegrees: -CGFloat(degrees))  // clockwise
            transform.translateX(by: -image.size.width / 2, yBy: -image.size.height / 2)
            transform.concat()
            image.draw(in: NSRect(origin: .zero, size: image.size))
            return true
        }
    }

    // MARK: zoom

    private var box: CGSize { scrollView.contentSize }

    private var fitScale: Double {
        guard let natural else { return 1 }
        return ImageZoom.fitScale(box: box, natural: natural)
    }

    private var percent: Double { Double(scrollView.magnification) * 100 }

    private func applyFit() {
        guard natural != nil, box.width > 0, box.height > 0 else { return }
        let fit = fitScale
        scrollView.minMagnification = CGFloat(min(0.25, fit))
        setMagnification(fit)
        isFit = true
        refreshChrome()
    }

    private func setMagnification(_ value: Double) {
        let clamped = min(Double(scrollView.maxMagnification), max(Double(scrollView.minMagnification), value))
        scrollView.magnification = CGFloat(clamped)
        // pixels stay crisp from 200 % on (a screenshot or an icon zoomed in is not smoothed into mud)
        canvas.wantsLayer = true
        canvas.layer?.magnificationFilter = clamped >= ImageZoom.crispFrom ? .nearest : .linear
    }

    private func zoom(toPercent target: Double) {
        isFit = false
        setMagnification(target / 100)
        // landing on Fit's own scale (stepping up to it from below) is Fit again
        if abs(Double(scrollView.magnification) - fitScale) < 0.005 { isFit = true }
        refreshChrome()
    }

    var canZoomIn: Bool { natural != nil && percent < ImageZoom.maxPercent - 0.5 }
    var canZoomOut: Bool { natural != nil && percent > ImageZoom.minPercent + 0.5 }
    var canZoomToFit: Bool { natural != nil && !isFit }
    var canActualSize: Bool { natural != nil && abs(percent - 100) > 0.5 }

    func zoomIn() { if canZoomIn { zoom(toPercent: ImageZoom.stepZoom(percent: percent, direction: 1)) } }
    func zoomOut() { if canZoomOut { zoom(toPercent: ImageZoom.stepZoom(percent: percent, direction: -1)) } }
    func zoomToFit() { applyFit() }
    func actualSize() { zoom(toPercent: 100) }

    /// Double-click: back to Fit; from Fit, to actual size when the picture is bigger than the pane.
    private func doubleClicked() {
        if !isFit || fitScale >= 1 { applyFit() } else { actualSize() }
    }

    @objc private func userMagnified(_ note: Notification) {
        isFit = abs(Double(scrollView.magnification) - fitScale) < 0.02
        if isFit { applyFit() } else { refreshChrome() }
    }

    /// The toolbar follows the zoom: the line "800 × 600 · 125%", Fit only while there is something to fit back to, − / + at their limits.
    private func refreshChrome() {
        statusLabel.stringValue = ImageZoom.status(dimensions: dimensions, percent: isFit ? nil : percent)
        fitButton.isHidden = isFit
        zoomOutButton.isEnabled = canZoomOut
        zoomInButton.isEnabled = canZoomIn
        rotateButton.isEnabled = natural != nil
    }

    @objc private func fitPressed() { zoomToFit() }
    @objc private func zoomOutPressed() { zoomOut() }
    @objc private func zoomInPressed() { zoomIn() }
    @objc private func rotatePressed() { rotate() }

    /// Turn the picture a quarter clockwise (the file is not touched); Fit refits to the new shape, a zoomed picture keeps its zoom.
    func rotate() {
        guard natural != nil else { return }
        rotation = ImageZoom.rotateStep(rotation)
        draw()
        if isFit { applyFit() } else { refreshChrome() }
    }

    // MARK: PreviewRendering

    func update(entry new: FileEntry) -> Bool {
        guard new.url == entry.url else { return false }
        let changed = new.modified != entry.modified || new.size != entry.size
        entry = new
        if changed, isViewLoaded { load() }  // an edited picture is drawn again, at the zoom the user left it
        return true
    }

    var testState: [String: Any] {
        guard isViewLoaded else { return ["state": "loading"] }
        var result: [String: Any] = [
            "state": loadState,
            "fit": isFit,
            "zoomPercent": (percent * 10).rounded() / 10,
            "zoomLabel": ImageZoom.label(percent: isFit ? nil : percent),
            "status": statusLabel.stringValue,
            "rotation": rotation,
            "bitmapSide": bitmapSide,
            "fitButtonVisible": !fitButton.isHidden,
            "pane": ["width": Double(box.width), "height": Double(box.height)],
        ]
        if let natural {
            result["natural"] = ["width": Double(natural.width), "height": Double(natural.height)]
            result["shown"] = ["width": Double(natural.width) * Double(scrollView.magnification), "height": Double(natural.height) * Double(scrollView.magnification)]
        }
        return result
    }
}

// MARK: pieces

/// Keeps a picture smaller than the pane in the middle of it.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        guard let document = documentView else { return rect }
        let frame = document.frame
        if rect.width > frame.width { rect.origin.x = frame.minX - (rect.width - frame.width) / 2 }
        if rect.height > frame.height { rect.origin.y = frame.minY - (rect.height - frame.height) / 2 }
        return rect
    }
}

/// The picture. A double-click anywhere on it reports itself; everything else is the scroll view's.
final class CanvasImageView: NSImageView {
    var onDoubleClick: (() -> Void)?
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() } else { super.mouseDown(with: event) }
    }
}

/// The scroll view; a double-click on the margin around a small picture counts too.
final class ImageScrollView: NSScrollView {
    var onDoubleClick: (() -> Void)?
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { onDoubleClick?() } else { super.mouseDown(with: event) }
    }
}
