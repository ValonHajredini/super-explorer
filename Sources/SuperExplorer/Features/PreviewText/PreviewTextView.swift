import AppKit
import SuperExplorerCore

/// The text of the preview: a selectable, read-only `NSTextView` on a TextKit 1 stack (the line-number ruler and Markdown's tables
/// are TextKit 1 features). ⌘A, ⌘C, Look Up, Services and the find bar are the text view's own.
final class PreviewTextView: NSTextView {
    /// Called for a click on a link.
    var onLink: ((URL) -> Void)?

    /// A text view on its own TextKit 1 stack; `NSTextView()` would use TextKit 2, which has neither `NSLayoutManager` nor text tables.
    static func make() -> PreviewTextView {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true  // a megabyte is laid out where it is looked at, not all at once
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 4
        layout.addTextContainer(container)
        let view = PreviewTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = true
        view.importsGraphics = false
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 4, height: 8)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.usesFindBar = true
        view.isIncrementalSearchingEnabled = true
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.allowsUndo = false
        view.linkTextAttributes = [
            .foregroundColor: NSColor.linkColor, .underlineStyle: NSUnderlineStyle.single.rawValue, .cursor: NSCursor.pointingHand,
        ]
        return view
    }

    /// ⌘F finds in the text while the text has the keyboard (the text view's own find bar). The menu's ⌘F is "find files in this
    /// folder"; AppKit offers a key to the views before the menu bar, so the one that has the keyboard answers first.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if flags == .command, event.charactersIgnoringModifiers?.lowercased() == "f", window?.firstResponder === self {
            showFindBar()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    func showFindBar() {
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        performTextFinderAction(item)
    }

    /// Whether the find bar is up (the test state).
    var isFindBarShown: Bool { enclosingScrollView?.isFindBarVisible ?? false }

    /// Under e2e the copy goes to the app's private pasteboard, never the developer's clipboard.
    override func copy(_ sender: Any?) {
        guard AppServices.shared.environment.isE2E else { return super.copy(sender) }
        let board = ClipboardState.shared.pasteboard
        board.clearContents()
        _ = writeSelection(to: board, types: writablePasteboardTypes)
    }

    override func clicked(onLink link: Any, at charIndex: Int) {
        if let url = link as? URL {
            onLink?(url)
        } else if let text = link as? String, let url = URL(string: text) {
            onLink?(url)
        }
    }
}

// MARK: - line numbers

/// The gutter of a source view: the number of each line, beside its first row when a long line wraps. A ruler is the system's way to
/// put something beside a scroll view's content, so the numbers scroll with the text, can not be selected and are not copied.
final class LineNumberRulerView: NSRulerView {
    /// UTF-16 offset of the start of each line.
    var lineStarts: [Int] = [] {
        didSet {
            updateThickness()
            needsDisplay = true
        }
    }
    private let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
    private var observer: NSObjectProtocol?

    init(textView: NSTextView, scrollView: NSScrollView) {
        super.init(scrollView: scrollView, orientation: .verticalRuler)
        clientView = textView
        ruleThickness = 34
        scrollView.contentView.postsBoundsChangedNotifications = true
        observer = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.needsDisplay = true } }
    }

    @available(*, unavailable) required init(coder: NSCoder) { fatalError("not used") }

    isolated deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    /// The digits of the highest line number, and the width they need.
    var digits: Int { String(max(1, lineStarts.count)).count }

    private func updateThickness() {
        let digitWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
        let wanted = ceil(digitWidth * CGFloat(max(2, digits))) + 16
        if abs(ruleThickness - wanted) > 0.5 { ruleThickness = wanted }
    }

    /// The index of the line that holds the character at `offset` (binary search).
    func line(containing offset: Int) -> Int {
        var low = 0
        var high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= offset { low = mid } else { high = mid - 1 }
        }
        return low
    }

    override func draw(_ dirtyRect: NSRect) {
        // a quiet gutter: the text well's own colour with a hairline between the numbers and the text
        NSColor.labelColor.withAlphaComponent(0.04).setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 0.5, y: bounds.minY, width: 0.5, height: bounds.height).fill()
        drawHashMarksAndLabels(in: dirtyRect)
    }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let textView = clientView as? NSTextView, let layout = textView.layoutManager, let container = textView.textContainer,
            let length = textView.textStorage?.length, length > 0, !lineStarts.isEmpty
        else { return }
        let origin = textView.textContainerOrigin
        let visible = textView.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = layout.glyphRange(forBoundingRect: visible, in: container)
        let characters = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var line = self.line(containing: characters.location)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.secondaryLabelColor]
        while line < lineStarts.count {
            let start = lineStarts[line]
            if start >= NSMaxRange(characters), start > characters.location { break }
            if start < length {
                let glyph = layout.glyphIndexForCharacter(at: start)
                let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let label = String(line + 1) as NSString
                let size = label.size(withAttributes: attributes)
                // the line's top in the text view's coordinates, then in this ruler's
                let top = convert(NSPoint(x: 0, y: fragment.minY + origin.y), from: textView).y
                let height = fragment.height
                let y = isFlipped ? top + (height - size.height) / 2 : top - (height + size.height) / 2
                label.draw(at: NSPoint(x: bounds.maxX - 8 - size.width, y: y), withAttributes: attributes)
            }
            line += 1
        }
    }
}
