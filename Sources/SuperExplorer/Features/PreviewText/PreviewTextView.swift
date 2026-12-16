import AppKit
import QuickLookUI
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

    /// ⌘F finds in the text while the text (or its find bar) has the keyboard, and ⌘G goes to the next match. The menu's ⌘F is "find
    /// files in this folder"; AppKit offers a key to the views before the menu bar, so the one that has the keyboard answers first.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        if flags == .command, holdsKeyboard {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "f":
                showFindBar()
                return true
            case "g" where isFindBarShown:
                let item = NSMenuItem()
                item.tag = NSTextFinder.Action.nextMatch.rawValue
                performTextFinderAction(item)
                return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    /// The text itself, or the find bar's field (which edits through a field editor inside the scroll view).
    private var holdsKeyboard: Bool {
        guard let responder = window?.firstResponder as? NSView else { return false }
        return responder === self || (enclosingScrollView.map { responder.isDescendant(of: $0) } ?? false)
    }

    // MARK: a link is only ever opened through the question

    /// The lines of the text view's own context menu that a preview keeps. Everything else is cut: "Open With" hands a link to an
    /// app without asking, Quick Look of a link loads the page inside this app, and Cut / Paste / Font / Spelling / Substitutions
    /// mean nothing in a read-only text. "Open Link" stays where the system offers it (macOS 27.2.1 no longer does) — it goes
    /// through `clicked(onLink:)`, so it asks like a click.
    private static let keptMenuActions: Set<String> = [
        "_openLinkFromMenu:", "copyLink:", "copy:", "_searchWithGoogleFromMenu:", "_rvMenuItemAction", "_performStandardShareMenuItem:",
        "showWritingTools:",
    ]

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = super.menu(for: event)
        if let menu { trim(menu) }
        return menu
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        trim(menu)
    }

    private func trim(_ menu: NSMenu) {
        let speak = NSSelectorFromString("startSpeaking:")
        for item in menu.items where !item.isSeparatorItem {
            if let submenu = item.submenu {
                if !submenu.items.contains(where: { $0.action == speak }) { menu.removeItem(item) }
            } else if !(item.action.map { Self.keptMenuActions.contains(NSStringFromSelector($0)) } ?? false) {
                menu.removeItem(item)
            }
        }
        // no separator at an end, none twice in a row
        for item in menu.items.reversed() where item.isSeparatorItem {
            let index = menu.index(of: item)
            if index == 0 || index == menu.numberOfItems - 1 || menu.item(at: index + 1)?.isSeparatorItem == true { menu.removeItem(item) }
        }
    }

    // MARK: no preview of a link's page ("no remote content")

    private func isLink(at point: NSPoint) -> Bool {
        guard let storage = textStorage, let layoutManager, let textContainer else { return false }
        let inContainer = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: inContainer, in: textContainer)
        guard glyph < layoutManager.numberOfGlyphs,
            layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(inContainer)
        else { return false }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        return index < storage.length && storage.attribute(.link, at: index, effectiveRange: nil) != nil
    }

    /// A force click looks a word up; on a link it would load the page in a popover.
    override func quickLook(with event: NSEvent) {
        guard !isLink(at: convert(event.locationInWindow, from: nil)) else { return }
        super.quickLook(with: event)
    }

    /// The same for the force click's own gesture recognizer (an undeclared delegate method of the system's; see `PreviewPDFView`).
    @objc(immediateActionRecognizerWillPrepare:) func immediateActionWillPrepare(_ recognizer: NSGestureRecognizer) {
        guard !isLink(at: recognizer.location(in: self)) else { return }
        let selector = NSSelectorFromString("immediateActionRecognizerWillPrepare:")
        guard let method = class_getInstanceMethod(NSTextView.self, selector) else { return }
        typealias Prepare = @convention(c) (AnyObject, Selector, NSGestureRecognizer) -> Void
        unsafeBitCast(method_getImplementation(method), to: Prepare.self)(self, selector, recognizer)
    }

    /// The text view would offer the system's Quick Look panel the pages its links point at; the panel is the window's (Q1): it
    /// shows the selected file, also while the text has the keyboard.
    override func quickLookPreviewableItems(inRanges ranges: [NSValue]) -> [any QLPreviewItem] { [] }

    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { false }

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
