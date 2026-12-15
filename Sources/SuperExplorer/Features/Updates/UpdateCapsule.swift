import AppKit
import SuperExplorerCore

/// The green **Update** capsule at the right end of every window's title bar (X19): an arrow-down icon and the word "Update"; while the
/// update is on its way "Updating… 42%"; waiting for a quit that was held back "Restart to Update". Hidden — and without room — otherwise.
///
/// System glass (`NSGlassEffectView`) tinted `systemGreen` around a plain button — the glass keeps its tint in a window that is not the
/// active one (a bezel style would go grey there). The title bar's item is the glass; the button inside is what VoiceOver and the test
/// driver find (`updates.button`).
final class UpdateCapsuleView: NSGlassEffectView {
    private let button = NSButton()
    /// The green itself: a fill under the label that stays green in a window that is not the active one, where glass alone goes grey.
    private let fill = GreenFill()
    private var loop: ObservationLoop?
    /// 18 pt in the title bar’s 26 pt band: 4 pt above and below, so it never touches the line over the toolbar.
    private static let height: CGFloat = 18

    init() {
        super.init(frame: .zero)
        tintColor = .systemGreen
        cornerRadius = Self.height / 2
        button.isBordered = false
        button.font = .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .semibold)
        button.image = NSImage(systemSymbolName: "arrow.down.circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 12, weight: .semibold))
        button.imagePosition = .imageLeading
        button.imageHugsTitle = true
        button.contentTintColor = .white
        button.lineBreakMode = .byClipping
        button.target = self
        button.action = #selector(clicked)
        button.setAccessibilityIdentifier("updates.button")
        button.cell?.setAccessibilityIdentifier("updates.button")
        fill.addSubview(button)
        button.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: fill.leadingAnchor), button.trailingAnchor.constraint(equalTo: fill.trailingAnchor),
            button.topAnchor.constraint(equalTo: fill.topAnchor), button.bottomAnchor.constraint(equalTo: fill.bottomAnchor),
        ])
        contentView = fill
        isHidden = true
        loop = ObservationLoop { [weak self] in self?.refresh() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// The icon, the words and an even margin — measured from the words themselves (a button that has just been given a longer title
    /// still reports its old size until it is laid out).
    override var fittingSize: NSSize {
        let words = button.attributedTitle.size().width
        return NSSize(width: (10 + 14 + 5 + words + 12).rounded(.up), height: Self.height)
    }

    override var mouseDownCanMoveWindow: Bool { false }

    /// Read the updater (inside the observation loop, so a change comes back here).
    private func refresh() {
        let updater = Updater.shared
        let state = updater.state, known = updater.known
        let title = UpdateWords.capsuleTitle(state: state, known: known)
        let help = UpdateWords.capsuleHelp(state: state, known: known)
        let changed = title != button.title || (title == nil) != isHidden
        if let title {
            // white on green, whatever the appearance
            button.attributedTitle = NSAttributedString(
                string: title, attributes: [.font: button.font as Any, .foregroundColor: NSColor.white])
        }
        isHidden = title == nil
        toolTip = help
        button.toolTip = help
        button.setAccessibilityLabel(help)
        button.cell?.setAccessibilityLabel(help)
        if changed {
            invalidateIntrinsicContentSize()
            superview?.needsLayout = true
        }
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        superview?.needsLayout = true
    }

    @objc private func clicked() {
        // a button never reaches model code itself: it runs the command (so the palette and the test driver run the same thing)
        CommandDispatcher.shared.run(commandID: "updates.install")
    }
}

/// A `systemGreen` background that follows the appearance (a layer colour is resolved once, so it is set again when the appearance changes).
private final class GreenFill: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var mouseDownCanMoveWindow: Bool { false }

    override func updateLayer() { layer?.backgroundColor = NSColor.systemGreen.withAlphaComponent(0.92).cgColor }
    override var wantsUpdateLayer: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
