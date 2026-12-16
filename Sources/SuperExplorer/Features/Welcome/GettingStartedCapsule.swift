import AppKit
import SuperExplorerCore

/// The **Getting Started** capsule in the title bar (ON2): "Getting Started  2 of 6", at the right end of every window's tab row, left of the
/// green Update capsule. Neutral — untinted system glass and the system's label colours, never green (green means "act now" here) — and 18 pt,
/// as the Update capsule. A click opens the checklist.
///
/// It gives way before the tabs do: with less room than it wants it drops the count ("Getting Started"), with less than that it takes no room
/// at all, and the tabs keep their least width. It is there only while the checklist is in use (`GettingStartedState.showsCapsule`).
final class GettingStartedCapsuleView: NSGlassEffectView {
    private let button = NSButton()
    private var loop: ObservationLoop?
    private static let height: CGFloat = 18
    private static let titleFont = NSFont.systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)
    private static let gap = "  "

    /// What the current room allows: the whole text, the words only, nothing.
    enum Fit { case full, words, none }
    private(set) var fit: Fit = .full
    private var state = GettingStartedState()

    init() {
        super.init(frame: .zero)
        cornerRadius = Self.height / 2
        button.isBordered = false
        button.font = Self.titleFont
        button.lineBreakMode = .byClipping
        button.alignment = .center
        button.target = self
        button.action = #selector(clicked)
        button.setAccessibilityIdentifier("gettingstarted.button")
        button.cell?.setAccessibilityIdentifier("gettingstarted.button")
        contentView = button
        isHidden = true
        loop = ObservationLoop { [weak self] in self?.refresh() }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var mouseDownCanMoveWindow: Bool { false }

    // MARK: text and size

    private func title(_ fit: Fit) -> NSAttributedString {
        let text = NSMutableAttributedString(
            string: String(localized: "Getting Started"), attributes: [.font: Self.titleFont, .foregroundColor: NSColor.labelColor])
        if fit == .full {
            text.append(
                NSAttributedString(
                    string: Self.gap + state.capsuleCount, attributes: [.font: Self.titleFont, .foregroundColor: NSColor.secondaryLabelColor]))
        }
        return text
    }

    private func width(_ fit: Fit) -> CGFloat { fit == .none ? 0 : (title(fit).size().width + 20).rounded(.up) }

    /// The width the room around allows: asked by the tab strip each time it lays itself out.
    override var fittingSize: NSSize {
        var wanted = Fit.full
        if let strip = superview as? TabStripView {
            let others = strip.trailingItems.filter { $0 !== self && !$0.isHidden }.reduce(CGFloat(0)) { $0 + $1.fittingSize.width + 4 }
            let room = strip.roomForTrailingItems - others - 4
            if room < width(.full) { wanted = room >= width(.words) ? .words : .none }
        }
        if wanted != fit {
            fit = wanted
            button.attributedTitle = title(fit)
            alphaValue = fit == .none ? 0 : 1
        }
        return NSSize(width: width(fit), height: Self.height)
    }

    /// Read the checklist (inside the observation loop, so a change comes back here).
    private func refresh() {
        state = WelcomeStore.shared.checklist
        button.attributedTitle = title(fit)
        let words = String(localized: "Getting Started, \(state.progressText)")
        toolTip = String(localized: "Getting Started")
        button.setAccessibilityLabel(words)
        button.cell?.setAccessibilityLabel(words)
        let hide = !state.showsCapsule
        if hide != isHidden { isHidden = hide }
        invalidateIntrinsicContentSize()
        superview?.needsLayout = true
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        superview?.needsLayout = true
    }

    @objc private func clicked() {
        // a button never reaches model code itself: it runs the command (the palette, Help and the test driver run the same one)
        CommandDispatcher.shared.run(commandID: GettingStartedController.command)
    }

    /// What the test driver reports for this capsule.
    var report: [String: Any] {
        ["visible": !isHidden && fit != .none, "text": button.attributedTitle.string, "fit": "\(fit)", "width": frame.width, "windowNumber": window?.windowNumber ?? 0]
    }
}
