import AppKit
import SuperExplorerCore

/// The picture of the viewer window: fitted to the window, pinch / ⌘+ / ⌘− / smart zoom to zoom, a double-click goes between Fit and the
/// real size, a zoomed picture is panned by scrolling or dragging. An `NSScrollView` with magnification does the pinching, scrolling and
/// centring natively; this class decides *what* the magnification is (Fit / a step / actual size) — the preview pane's image renderer
/// does the same for its pane, with the same maths (`ImageZoom`) and the same decoder (`ImageDecoding`), and keeps to its own file.
final class ImageViewerCanvasViewController: NSViewController {
    private let loader: ImageViewerLoader
    private let scrollView = ViewerScrollView()
    private let canvas = ViewerCanvasView()
    private let message = PreviewMessage.label()

    /// The picture on show (or being loaded).
    private(set) var url: URL?
    private var natural: CGSize?
    private var original: NSImage?
    private var isFit = true
    private var bitmapSide = 0
    private var loadState = "empty"
    private var showTask: Task<Void, Never>?

    /// The zoom or what is on show changed: the window's toolbar and menu lines follow.
    var onChange: (() -> Void)?
    /// The picture's first pass is on screen (or it cannot be shown): now is the time to decode its neighbours — never before, or the
    /// newest-first queue would serve them ahead of the picture the user is waiting for.
    var onPresented: (() -> Void)?
    /// ImageIO cannot decode this picture: the window tries Quick Look, then says so.
    var onFailed: ((URL) -> Void)?
    /// A key the picture's scroll view did not use as a scroll: the window decides (← → Home End Esc).
    var onKey: ((NSEvent) -> Bool)? {
        get { scrollView.onKey }
        set { scrollView.onKey = newValue }
    }

    init(loader: ImageViewerLoader) {
        self.loader = loader
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    isolated deinit { showTask?.cancel() }

    override func loadView() {
        let root = NSView()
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
        scrollView.setAccessibilityIdentifier("imageviewer.scroll")
        scrollView.onDoubleClick = { [weak self] in self?.doubleClicked() }
        scrollView.onSmartMagnify = { [weak self] point in self?.smartZoom(at: point) }
        root.addSubview(scrollView)

        canvas.imageScaling = .scaleProportionallyUpOrDown
        canvas.animates = true  // animated GIFs play
        canvas.preferredImageDynamicRange = .high  // an HDR photo is shown in HDR, as in Preview
        canvas.isEditable = false
        canvas.setAccessibilityIdentifier("imageviewer.canvas")
        canvas.setAccessibilityElement(true)

        message.isHidden = true
        message.setAccessibilityIdentifier("imageviewer.message")
        message.cell?.setAccessibilityIdentifier("imageviewer.message")
        PreviewMessage.center(message, in: root)

        NSLayoutConstraint.activate([
            scrollView.topAnchor.constraint(equalTo: root.topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
        ])
        NotificationCenter.default.addObserver(
            self, selector: #selector(userMagnified), name: NSScrollView.didEndLiveMagnifyNotification, object: scrollView)
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        if isFit {
            applyFit()
            centerPicture()
        } else {
            notify()
        }
    }

    /// The keyboard goes to the picture (arrows, Home / End, Esc reach the window through it).
    func takeKeyboard() { view.window?.makeFirstResponder(scrollView) }

    // MARK: showing a picture

    /// Show `url`: at once when its first pass was decoded ahead, else when it arrives (the picture before stays until then). The next
    /// picture always opens fitted.
    func show(_ url: URL) {
        showTask?.cancel()
        self.url = url
        canvas.setAccessibilityLabel(url.lastPathComponent)
        scrollView.setAccessibilityLabel(url.lastPathComponent)
        loadState = "loading"
        if let ready = loader.prepared(url) {
            present(ready)
            startDetail(of: url, ready)
            return
        }
        notify()
        showTask = Task { [weak self] in
            guard let self else { return }
            let prepared = await loader.prepare(url).value
            guard !Task.isCancelled, self.url == url else { return }
            guard let prepared else { return }
            present(prepared)
            await detail(of: url, prepared)
        }
    }

    /// The picture on show was renamed: it is the same picture under another name.
    func relabel(_ renamed: URL) {
        url = renamed
        canvas.setAccessibilityLabel(renamed.lastPathComponent)
        scrollView.setAccessibilityLabel(renamed.lastPathComponent)
    }

    /// A picture on screen that changed on disk is drawn again.
    func reload() {
        guard let url else { return }
        loader.forget(url)
        show(url)
    }

    /// Nothing to show (the viewer was emptied).
    func clear() {
        showTask?.cancel()
        url = nil
        original = nil
        natural = nil
        canvas.image = nil
        loadState = "empty"
        notify()
    }

    private func startDetail(of url: URL, _ prepared: ImageViewerLoader.Prepared) {
        guard prepared.sides.count > 1 else { return }
        showTask = Task { [weak self] in await self?.detail(of: url, prepared) }
    }

    /// The second pass of a big picture: once the picture has rested on screen a moment, at full detail — the same picture with more
    /// pixels, zoom and scroll untouched. A picture stepped past meanwhile never pays for it (the task is cancelled).
    private func detail(of url: URL, _ prepared: ImageViewerLoader.Prepared) async {
        guard prepared.sides.count > 1 else { return }
        if (try? await Task.sleep(for: .milliseconds(ImageDecodePlan.detailDelayMilliseconds))) == nil { return }
        guard let decoded = await ImageDecoding.decodeForPreview(url, maxSide: prepared.sides[1], hdr: true), !Task.isCancelled, self.url == url,
            case .bitmap(let cg) = decoded, let current = original
        else { return }
        original = NSImage(cgImage: cg, size: current.size)
        bitmapSide = max(cg.width, cg.height)
        draw()
    }

    private func present(_ prepared: ImageViewerLoader.Prepared) {
        let image: NSImage?
        switch prepared.first {
        case .bitmap(let cg):
            // 1 pixel = 1 point = 100 %, whatever size the pass was decoded at
            let size = prepared.header.flatMap { $0.width >= 1 && $0.height >= 1 ? $0 : nil } ?? NSSize(width: cg.width, height: cg.height)
            image = NSImage(cgImage: cg, size: size)
            bitmapSide = max(cg.width, cg.height)
        case .data(let data):
            image = NSImage(data: data)
            bitmapSide = 0
        case .failed: image = nil
        }
        guard let image, image.size.width > 0, image.size.height > 0 else {
            loadState = "failed"
            original = nil
            natural = nil
            canvas.image = nil
            message.isHidden = true  // the window decides: Quick Look, or the words and Open With… (`ImageViewerContentViewController`)
            notify()
            onPresented?()
            if let url { onFailed?(url) }
            return
        }
        loadState = "loaded"
        message.isHidden = true
        original = image
        isFit = true  // the next picture opens fitted again
        draw()
        applyFit()
        centerPicture()
        onPresented?()
    }

    /// A picture smaller than the pane sits in the middle (the clip view centres what `constrainBoundsRect` is asked about).
    private func centerPicture() {
        let clip = scrollView.contentView
        clip.scroll(to: clip.constrainBoundsRect(NSRect(origin: .zero, size: clip.bounds.size)).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    private func draw() {
        guard let original else { return }
        natural = original.size
        canvas.image = original
        canvas.frame = NSRect(origin: .zero, size: original.size)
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
        notify()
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
        notify()
    }

    var canZoomIn: Bool { natural != nil && percent < ImageZoom.maxPercent - 0.5 }
    var canZoomOut: Bool { natural != nil && percent > ImageZoom.minPercent + 0.5 }
    var canZoomToFit: Bool { natural != nil && !isFit }
    var canActualSize: Bool { natural != nil && abs(percent - 100) > 0.5 }

    func zoomIn() { if canZoomIn { zoom(toPercent: ImageZoom.stepZoom(percent: percent, direction: 1)) } }
    func zoomOut() { if canZoomOut { zoom(toPercent: ImageZoom.stepZoom(percent: percent, direction: -1)) } }
    func zoomToFit() { applyFit() }
    func actualSize() { zoom(toPercent: 100) }

    /// Double-click: back to Fit; from Fit, to the real size when the picture is bigger than the window.
    private func doubleClicked() {
        if !isFit || fitScale >= 1 { applyFit() } else { actualSize() }
    }

    /// Smart zoom (two-finger double tap): from Fit to the real size around the point that was tapped, from anywhere else back to Fit.
    private func smartZoom(at point: NSPoint) {
        guard natural != nil else { return }
        if isFit, fitScale < 1 {
            isFit = false
            scrollView.setMagnification(1, centeredAt: canvas.convert(point, from: nil))
            canvas.wantsLayer = true
            canvas.layer?.magnificationFilter = .linear
            notify()
        } else {
            applyFit()
        }
    }

    @objc private func userMagnified(_ note: Notification) {
        isFit = abs(Double(scrollView.magnification) - fitScale) < 0.02
        if isFit { applyFit() } else { notify() }
    }

    private func notify() { onChange?() }

    // MARK: test state

    var testState: [String: Any] {
        var result: [String: Any] = [
            "state": loadState, "path": url?.path ?? "", "fit": isFit, "zoomPercent": (percent * 10).rounded() / 10,
            "zoomLabel": ImageZoom.label(percent: isFit ? nil : percent), "bitmapSide": bitmapSide,
            "message": message.isHidden ? "" : message.stringValue,
        ]
        if isViewLoaded {
            result["pane"] = ["width": Double(box.width), "height": Double(box.height)]
        }
        if let natural {
            result["natural"] = ["width": Double(natural.width), "height": Double(natural.height)]
            result["shown"] = [
                "width": Double(natural.width) * Double(scrollView.magnification), "height": Double(natural.height) * Double(scrollView.magnification),
            ]
        }
        return result
    }
}

// MARK: pieces

/// The picture. It takes no mouse of its own: presses, drags and double-clicks are the scroll view's.
final class ViewerCanvasView: NSImageView {
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { enclosingScrollView?.mouseDown(with: event) }
    override func mouseDragged(with event: NSEvent) { enclosingScrollView?.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { enclosingScrollView?.mouseUp(with: event) }
}

/// The scroll view: a double-click is Fit ↔ the real size, a press-and-drag on a zoomed picture pans it (the hand), the keys that are not
/// a scroll go to the window, and smart zoom is ours.
final class ViewerScrollView: NSScrollView {
    var onDoubleClick: (() -> Void)?
    var onSmartMagnify: ((NSPoint) -> Void)?
    var onKey: ((NSEvent) -> Bool)?
    private var panning = false

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// The picture is bigger than the window at this zoom: there is something to drag.
    private var canPan: Bool {
        guard let document = documentView else { return false }
        let visible = contentView.bounds
        return document.frame.width > visible.width + 0.5 || document.frame.height > visible.height + 0.5
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if event.clickCount == 2 {
            onDoubleClick?()
            return
        }
        panning = canPan
        if panning { NSCursor.closedHand.push() }
    }

    override func mouseDragged(with event: NSEvent) {
        guard panning else { return }
        let m = max(magnification, 0.01)
        var origin = contentView.bounds.origin
        origin.x -= event.deltaX / m
        origin.y += event.deltaY / m  // the picture follows the pointer: up on screen is up in the (unflipped) picture
        contentView.scroll(to: contentView.constrainBoundsRect(NSRect(origin: origin, size: contentView.bounds.size)).origin)
        reflectScrolledClipView(contentView)
    }

    override func mouseUp(with event: NSEvent) {
        if panning { NSCursor.pop() }
        panning = false
    }

    override func smartMagnify(with event: NSEvent) { onSmartMagnify?(event.locationInWindow) }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) == true { return }
        super.keyDown(with: event)
    }
}
