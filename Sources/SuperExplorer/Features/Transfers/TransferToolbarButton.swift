import AppKit
import SuperExplorerCore

/// The toolbar's transfers button: a progress ring (the `progress.indicator` symbol with its value set from everything that is running)
/// that is there only while a transfer is shown, like Safari's downloads button. Pressing it opens the popover with the list.
///
/// It reads the `@Observable` centre in its own `ObservationLoop`, so the window's toolbar refresh is not run for every progress tick.
/// The ring is drawn by an image view inside the button (the button holds a clear picture of the same size, so the toolbar sizes it the
/// same): only an image view can play the system's symbol effect, and with no honest percentage the ring is the system's activity
/// indicator — `progress.indicator` with the iterative variable-colour effect, which the system tones down for Reduce Motion — never an
/// animation of our own.
@MainActor
final class TransferToolbarButton: NSButton {
    /// Every button there is (one per window's toolbar), so the popover can be anchored to the one of the window that asked.
    private static let all = NSHashTable<TransferToolbarButton>.weakObjects()

    static func button(for window: NSWindow?) -> TransferToolbarButton? {
        let buttons = all.allObjects.filter { $0.window != nil }
        return buttons.first { $0.window === window } ?? buttons.first
    }

    /// What the test driver is told about the buttons.
    static var testState: [[String: Any]] {
        all.allObjects.map { button in
            [
                "hidden": button.toolbarItem?.isHidden ?? true, "label": button.toolTip ?? "", "spinning": button.isSpinning,
                "ring": button.shownRing.map { $0 as Any } ?? NSNull(), "question": TransferCenter.shared.questions.first != nil, "inWindow": button.window != nil,
            ]
        }
    }

    weak var toolbarItem: NSToolbarItem?
    private var loop: ObservationLoop?
    /// What draws the ring (see the type's comment).
    private let glyph = Glyph()
    /// The system's activity effect is playing: no total is known.
    private(set) var isSpinning = false
    /// The ring value on show (0…1), `nil` while it spins.
    private(set) var shownRing: Double?

    init() {
        super.init(frame: NSRect(x: 0, y: 0, width: 36, height: PathBarView.height))
        bezelStyle = .toolbar
        imagePosition = .imageOnly
        isBordered = true
        target = self
        action = #selector(pressed(_:))
        image = Self.placeholder
        glyph.translatesAutoresizingMaskIntoConstraints = false
        glyph.imageScaling = .scaleNone
        glyph.setAccessibilityElement(false)
        addSubview(glyph)
        NSLayoutConstraint.activate([
            glyph.centerXAnchor.constraint(equalTo: centerXAnchor), glyph.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityIdentifier("toolbar.transfers.progress")
        setAccessibilityLabel(String(localized: "Transfers"))
        Self.all.add(self)
        update()
        loop = ObservationLoop { [weak self] in self?.update() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    isolated deinit { loop?.cancel() }

    @objc private func pressed(_ sender: Any?) {
        TransferPopover.shared.toggle(from: self)
    }

    // MARK: following the centre

    private func update() {
        let center = TransferCenter.shared
        let shown = center.visible
        let question = center.questions.first
        toolbarItem?.isHidden = shown.isEmpty && question == nil
        // a question waits: the button says so first (the ring comes back when it is answered)
        if let question {
            stopSpinning()
            shownRing = nil
            glyph.image = Self.questionGlyph
            toolTip = question.questionTitle
            toolbarItem?.toolTip = question.questionTitle
            setAccessibilityLabel(question.questionTitle)
            setAccessibilityValue(nil)
            return
        }
        guard !shown.isEmpty else {
            stopSpinning()
            shownRing = nil
            return
        }
        let text = shown.count == 1 ? shown[0].title : String(localized: "\(shown.count) transfers")
        toolTip = text
        toolbarItem?.toolTip = text
        setAccessibilityLabel(text)
        if center.allPaused {
            // every transfer waits for another computer: the ring stays where they stopped and does not turn
            let fraction = center.pausedFraction
            stopSpinning()
            shownRing = fraction
            glyph.image = Self.ring(fraction)
            setAccessibilityValue(String(localized: "Paused"))
        } else if let fraction = center.overallFraction {
            stopSpinning()
            shownRing = fraction
            glyph.image = Self.ring(fraction)
            setAccessibilityValue(String(localized: "\(Int((fraction * 100).rounded())) percent"))
        } else {
            // no honest percentage: the ring turns instead of claiming one
            shownRing = nil
            setAccessibilityValue(nil)
            startSpinning()
        }
    }

    /// The ring's place while somebody waits for an answer.
    private static let questionGlyph = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold))

    private static let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)

    /// The ring filled to `value` (0…1).
    private static func ring(_ value: Double) -> NSImage? {
        NSImage(systemSymbolName: "progress.indicator", variableValue: max(0, min(1, value)), accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
    }

    /// A clear picture as big as the ring: the button's own image, so it keeps the ring's size while `glyph` draws.
    private static let placeholder: NSImage = {
        let size = ring(0)?.size ?? NSSize(width: 18, height: 18)
        return NSImage(size: size, flipped: false) { @Sendable _ in true }  // AppKit may draw it on any thread: no main-actor check
    }()

    private func startSpinning() {
        guard !isSpinning else { return }
        isSpinning = true
        glyph.image = NSImage(systemSymbolName: "progress.indicator", accessibilityDescription: nil)?.withSymbolConfiguration(Self.configuration)
        glyph.addSymbolEffect(.variableColor.iterative, options: .repeat(.continuous))
    }

    private func stopSpinning() {
        guard isSpinning else { return }
        isSpinning = false
        glyph.removeAllSymbolEffects(animated: false)
    }

    /// Draws the ring and lets every click through to the button.
    private final class Glyph: NSImageView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
