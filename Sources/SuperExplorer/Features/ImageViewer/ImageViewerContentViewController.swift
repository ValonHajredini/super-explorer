import AppKit
import SuperExplorerCore

/// What the viewer's window shows between its toolbar and its filmstrip: the picture, and over its left and right edges the ‹ › buttons
/// that appear while the pointer is over the picture (as in Windows' Photos). They are the one custom floating surface of the viewer:
/// system glass (`NSGlassEffectView`) holding a plain button, never drawn by hand.
/// What the viewer's stage shows right now.
enum ViewerPresentation: String {
    /// Nothing (before the first item, after the last).
    case empty
    /// A picture ImageIO decoded: the zoomable canvas.
    case image
    /// A picture only Quick Look can draw.
    case quicklook
    /// A video, in the system's player.
    case video
    /// Something that cannot be shown: its icon, the words and Open With…
    case message
}

final class ImageViewerContentViewController: NSViewController {
    let canvas: ImageViewerCanvasViewController
    let video = ImageViewerVideoViewController()
    private let quickLook = ViewerQuickLookView()
    private let unavailable = ViewerUnavailableView()
    private(set) var presentation = ViewerPresentation.empty
    private let previousEdge = EdgeStepButton(symbol: "chevron.left", label: String(localized: "Show Previous Picture"), identifier: "imageviewer.edge-previous")
    private let nextEdge = EdgeStepButton(symbol: "chevron.right", label: String(localized: "Show Next Picture"), identifier: "imageviewer.edge-next")
    private var hovering = false
    private var canStepBack = false
    private var canStepForward = false

    /// The ‹ (−1) or › (+1) button was pressed.
    var onStep: ((Int) -> Void)?

    init(canvas: ImageViewerCanvasViewController) {
        self.canvas = canvas
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func loadView() {
        let root = HoverView()
        root.onHover = { [weak self] inside in
            self?.hovering = inside
            self?.refreshEdges()
        }
        view = root
        root.setAccessibilityElement(false)

        addChild(canvas)
        canvas.view.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(canvas.view)
        let safe = root.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            canvas.view.topAnchor.constraint(equalTo: safe.topAnchor),
            canvas.view.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
            canvas.view.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
            canvas.view.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
        ])

        addChild(video)
        let others: [NSView] = [video.view, quickLook, unavailable]
        for other in others {
            other.translatesAutoresizingMaskIntoConstraints = false
            other.isHidden = true
            root.addSubview(other, positioned: .above, relativeTo: canvas.view)
            NSLayoutConstraint.activate([
                other.topAnchor.constraint(equalTo: safe.topAnchor), other.bottomAnchor.constraint(equalTo: safe.bottomAnchor),
                other.leadingAnchor.constraint(equalTo: safe.leadingAnchor), other.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            ])
        }

        previousEdge.onPress = { [weak self] in self?.onStep?(-1) }
        nextEdge.onPress = { [weak self] in self?.onStep?(1) }
        for edge in [previousEdge, nextEdge] {
            edge.translatesAutoresizingMaskIntoConstraints = false
            edge.isHidden = true
            root.addSubview(edge)
            edge.centerYAnchor.constraint(equalTo: safe.centerYAnchor).isActive = true
        }
        previousEdge.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16).isActive = true
        nextEdge.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16).isActive = true
    }

    /// Put `new` on the stage (the others are hidden). The keyboard stays with the viewer: the picture's scroll view, or — for a
    /// presentation without one — the window itself, where ← → Home End Esc Space are read.
    func present(_ new: ViewerPresentation, url: URL? = nil, message: String = "") {
        presentation = new
        canvas.view.isHidden = new != .image
        video.view.isHidden = new != .video
        quickLook.isHidden = new != .quicklook
        unavailable.isHidden = new != .message
        if new == .message, let url { unavailable.show(url: url, message: message) }
        if new != .quicklook { quickLook.clear() }
        if new == .quicklook, let url { quickLook.show(url) }
        // a stepped-away presentation holds nothing: no player, no Quick Look item (the picture's own bitmap is the loader's)
        if new != .video { video.stop() }
        if new == .video, let url { video.show(url) }
        if new != .image { canvas.clear() }
        if new == .image { canvas.takeKeyboard() } else { view.window?.makeFirstResponder(nil) }
    }

    var unavailableText: String { unavailable.text }

    /// The window closes: nothing is held (no player item, no Quick Look view).
    func tearDown() {
        present(.empty)
        quickLook.close()
    }

    /// Which way there is a picture to go to (an edge button of a direction with none stays away).
    func setStepping(canStepBack back: Bool, canStepForward forward: Bool) {
        canStepBack = back
        canStepForward = forward
        refreshEdges()
    }

    /// The pointer is over the picture (the test driver cannot move a pointer: it says so with this).
    func setHovering(_ on: Bool) {
        hovering = on
        refreshEdges()
    }

    private func refreshEdges() {
        previousEdge.isHidden = !(hovering && canStepBack)
        nextEdge.isHidden = !(hovering && canStepForward)
    }

    var testState: [String: Any] {
        ["hovering": hovering, "previousVisible": !previousEdge.isHidden, "nextVisible": !nextEdge.isHidden]
    }

    var presentationState: [String: Any] {
        var state: [String: Any] = ["presentation": presentation.rawValue, "player": video.testState]
        if presentation == .message { state["message"] = unavailable.text }
        return state
    }
}

/// The view that knows whether the pointer is over it.
final class HoverView: NSView {
    var onHover: ((Bool) -> Void)?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }
}

/// A round glass button over the picture's edge.
final class EdgeStepButton: NSView {
    private let glass = NSGlassEffectView()
    private let button = NSButton()
    var onPress: (() -> Void)?

    static let side: CGFloat = 48

    init(symbol: String, label: String, identifier: String) {
        super.init(frame: NSRect(x: 0, y: 0, width: Self.side, height: Self.side))
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 20, weight: .semibold))
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.contentTintColor = .labelColor
        button.target = self
        button.action = #selector(pressed)
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.setAccessibilityIdentifier(identifier)
        button.frame = NSRect(x: 0, y: 0, width: Self.side, height: Self.side)
        glass.cornerRadius = Self.side / 2
        glass.contentView = button
        if #available(macOS 27, *) { glass.effectIsInteractive = true }
        glass.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glass)
        setAccessibilityElement(false)
        NSLayoutConstraint.activate([
            glass.leadingAnchor.constraint(equalTo: leadingAnchor), glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            glass.topAnchor.constraint(equalTo: topAnchor), glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            widthAnchor.constraint(equalToConstant: Self.side), heightAnchor.constraint(equalToConstant: Self.side),
        ])
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc private func pressed() { onPress?() }
}
