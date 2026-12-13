import AppKit

/// A rounded, hairline-bordered box that clips what it holds — the frame around a rendered page, a page's source and an archive's
/// list. The border is the system's separator colour, read again whenever the appearance changes (a `CGColor` does not follow it).
final class PreviewCardView: NSView {
    /// What is painted behind the contents (`nil` = nothing: the pane's glass shows through).
    var fill: NSColor? { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 1
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        // inside `updateLayer` the current appearance is the view's own, so the dynamic colours resolve for it
        layer?.borderColor = NSColor.separatorColor.cgColor
        layer?.backgroundColor = fill?.cgColor
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}
