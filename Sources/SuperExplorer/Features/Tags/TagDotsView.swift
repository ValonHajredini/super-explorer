import AppKit
import SuperExplorerCore

/// The coloured dots a tagged file wears next to its name, overlapping the way Finder's do, at most three. **The way a view shows
/// tags** — add one next to the name and set its `url`:
///
///     let dots = TagDotsView()            // a plain NSView; hidden (and zero-sized) while the file has no coloured tag
///     dots.url = entry.url                // reads `TagStore` (cached, read off the main thread) and repaints itself when the tags change
///     dots.ringColor = <the row's background>   // parts the overlapping dots; the selection colour on a selected row
///
/// Put it in an `NSStackView` after the name (a hidden arranged view takes no room) or react in `onChange`. Never ask `TagStore`
/// from `draw`. VoiceOver gets "Tags: Red, Urgent" (`accessibilityLabel`) while it shows anything.
final class TagDotsView: NSView {
    static let diameter: CGFloat = 10
    /// How far the next dot sits from the one before (less than the diameter: they overlap).
    static let step: CGFloat = 6
    /// The ring of background colour around each dot — what parts two overlapping dots.
    static let ring: CGFloat = 1.5

    private static let live = NSHashTable<TagDotsView>.weakObjects()

    /// The file whose tags are shown.
    var url: URL? {
        didSet {
            guard url?.fileNormalized != oldValue?.fileNormalized else { return }
            update()
        }
    }
    /// The colour of the ring (the row's background; a selected row's selection colour).
    var ringColor: NSColor = .controlBackgroundColor { didSet { if ringColor != oldValue { needsDisplay = true } } }
    /// Called after the dots changed (the owner re-lays itself out).
    var onChange: (() -> Void)?

    /// The tags of the file as last read (empty until the read lands).
    private(set) var tags: [FinderTag] = []
    private(set) var colors: [TagColor] = []

    override init(frame: NSRect) {
        super.init(frame: frame)
        isHidden = true
        setContentHuggingPriority(.required, for: .horizontal)
        setContentCompressionResistancePriority(.required, for: .horizontal)
        setAccessibilityElement(false)  // the row / tile names the tags itself
        Self.live.add(self)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Width the dots need: `n` dots, each `step` further right, the last one whole, plus its ring.
    static func width(forDots n: Int) -> CGFloat {
        n == 0 ? 0 : diameter + CGFloat(n - 1) * step + ring * 2
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: Self.width(forDots: colors.count), height: colors.isEmpty ? 0 : Self.diameter + Self.ring * 2)
    }

    /// Re-read from the store.
    func update() {
        let found = url.flatMap { TagStore.shared.tags(for: $0) } ?? []
        show(found)
    }

    private func show(_ newTags: [FinderTag]) {
        let newColors = TagDots.colors(of: newTags)
        tags = newTags
        guard newColors != colors || isHidden != newColors.isEmpty else { return }
        colors = newColors
        isHidden = newColors.isEmpty
        invalidateIntrinsicContentSize()
        needsDisplay = true
        onChange?()
    }

    /// Tags of these paths changed: every live dots view for one of them reads again.
    static func refresh(_ paths: Set<String>) {
        for view in live.allObjects {
            if let path = view.url?.fileNormalized.path, paths.contains(path) { view.update() }
        }
    }

    /// What every live dots view shows (the test driver): path → colour names.
    static var snapshot: [[String: Any]] {
        live.allObjects.compactMap { view in
            guard let path = view.url?.fileNormalized.path, !view.colors.isEmpty, view.window != nil else { return nil }
            return ["path": path, "dots": view.colors.map(\.englishName), "tags": view.tags.map(\.name)]
        }.sorted { ($0["path"] as? String ?? "") < ($1["path"] as? String ?? "") }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !colors.isEmpty else { return }
        let d = Self.diameter
        let y = (bounds.height - d) / 2
        // the first dot is the leftmost and lies BELOW the ones after it (Finder: the newest tag is on top)
        for (i, color) in colors.enumerated() {
            let x = Self.ring + CGFloat(i) * Self.step
            let dot = NSRect(x: x, y: y, width: d, height: d)
            if i > 0 {
                ringColor.setFill()
                NSBezierPath(ovalIn: dot.insetBy(dx: -Self.ring, dy: -Self.ring)).fill()
            }
            guard let fill = color.nsColor else { continue }
            let path = NSBezierPath(ovalIn: dot)
            fill.setFill()
            path.fill()
            NSColor.labelColor.withAlphaComponent(0.2).setStroke()
            path.lineWidth = 0.5
            path.stroke()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

extension TagStore {
    /// "Red, Urgent" — what a row says to VoiceOver and to a test.
    func accessibilityText(for tags: [FinderTag]) -> String { tags.map(\.name).joined(separator: ", ") }
}
