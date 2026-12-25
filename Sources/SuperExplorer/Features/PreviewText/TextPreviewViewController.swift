import AppKit
import SuperExplorerCore

/// The text renderer of the preview pane: source code with syntax colours and line numbers, plain text, and Markdown rendered or as
/// source. The text is a real `NSTextView` (selectable, ⌘A / ⌘C / ⌘F, VoiceOver reads it); the file is read off the main thread, at
/// most 1 MB of it, and a file that is not text says "Binary file" instead of showing garbage.
final class TextPreviewViewController: NSViewController, PreviewRendering, NSTextViewDelegate {
    enum Mode: String {
        /// Source code: syntax colours, line numbers.
        case code
        /// Plain text: no gutter.
        case plain
        /// Markdown, rendered.
        case rendered
        /// Markdown as written: coloured, with line numbers.
        case source
    }

    enum Phase: String {
        case loading, ready, binary, empty, unreadable
    }

    private(set) var entry: FileEntry
    let kind: TextKind
    private(set) var phase: Phase = .loading
    private(set) var mode: Mode
    private var loaded: LoadedText?
    private var rendered: (text: NSAttributedString, stats: MarkdownRenderer.Stats)?
    private var loadTask: Task<Void, Never>?
    private var pendingScroll: NSPoint?

    private let textView = PreviewTextView.make()
    private let scrollView = NSScrollView()
    private var ruler: LineNumberRulerView!
    private let box = NSBox()
    private let message = NSStackView()
    private let messageIcon = NSImageView()
    private let messageLabel = NSTextField(wrappingLabelWithString: "")
    private let note = NSTextField(labelWithString: "")
    private let modeControl = NSSegmentedControl()
    private let column = NSStackView()
    private let bar = NSStackView()
    private var tokenCounts: [String: Int] = [:]

    init(entry: FileEntry) {
        self.entry = entry
        kind = TextKinds.classify(name: entry.name, ext: entry.ext, contentType: entry.contentTypeIdentifier, isDirectory: entry.isDirectoryOnDisk)
            ?? TextKind(type: .text, language: .plain, label: "Plain text")
        switch kind.type {
        case .code: mode = .code
        case .text: mode = .plain
        case .markdown:
            let saved = AppServices.shared.settings.get(PreviewTextSettings.namespace, fallback: PreviewTextSettings())
            mode = saved.markdownMode == .source ? .source : .rendered
        }
        super.init(nibName: nil, bundle: nil)
        Self.live += 1
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// How many text renderers are alive (the test state: the pane must let go of the ones the selection passed).
    private(set) static var live = 0

    /// The pane lets go of a renderer the moment the selection moves on: its load is cancelled with it (`TextLoader.load` leaves
    /// the queue, or its result is dropped).
    isolated deinit {
        loadTask?.cancel()
        if #available(macOS 27, *) { textView.textSelectionManager = nil }  // it outlives its text otherwise, 18 KB a file (measured, 27.2.1)
        Self.live -= 1
    }

    // MARK: views

    override func loadView() {
        let root = NSView()
        root.setAccessibilityIdentifier("preview.text")
        root.setAccessibilityElement(false)
        view = root

        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.documentView = textView
        scrollView.findBarPosition = .aboveContent
        scrollView.wantsLayer = true
        scrollView.layer?.cornerRadius = 8
        scrollView.layer?.masksToBounds = true
        ruler = LineNumberRulerView(textView: textView, scrollView: scrollView)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = false
        scrollView.rulersVisible = false
        ruler.setAccessibilityIdentifier("preview.text.gutter")
        ruler.setAccessibilityLabel(String(localized: "Line numbers"))

        textView.delegate = self
        textView.onLink = { [weak self] url in LinkConfirmation.ask(url, in: self?.view.window) }
        textView.setAccessibilityIdentifier("preview.text.view")
        textView.setAccessibilityLabel(String(localized: "Contents of \(entry.name)"))

        // the well the text sits in: the system's text-background colour with a hairline, rounded like the pane's other cards
        box.boxType = .custom
        box.titlePosition = .noTitle
        box.cornerRadius = 8
        box.borderWidth = 0.5
        box.borderColor = .separatorColor
        box.fillColor = .textBackgroundColor
        box.contentViewMargins = .zero
        box.contentView = scrollView
        box.setContentHuggingPriority(.defaultLow, for: .vertical)
        box.setAccessibilityIdentifier("preview.text.box")

        note.font = .preferredFont(forTextStyle: .caption1)
        note.textColor = .secondaryLabelColor
        note.lineBreakMode = .byTruncatingTail
        note.isHidden = true
        note.setAccessibilityIdentifier("preview.text.note")

        modeControl.segmentCount = 2
        modeControl.setLabel(String(localized: "Rendered"), forSegment: 0)
        modeControl.setLabel(String(localized: "Source"), forSegment: 1)
        modeControl.trackingMode = .selectOne
        modeControl.controlSize = .small
        modeControl.target = self
        modeControl.action = #selector(modeChanged)
        modeControl.setAccessibilityIdentifier("preview.text.mode")
        modeControl.setAccessibilityLabel(String(localized: "Markdown view"))
        modeControl.setContentHuggingPriority(.required, for: .horizontal)
        modeControl.isHidden = kind.type != .markdown

        bar.setViews([modeControl, NSView()], in: .leading)
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.setHuggingPriority(.required, for: .vertical)
        bar.isHidden = kind.type != .markdown

        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 6
        column.setViews([box, note, bar], in: .leading)
        column.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(column)

        messageIcon.contentTintColor = .tertiaryLabelColor
        messageIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 28, weight: .light)
        messageLabel.alignment = .center
        messageLabel.textColor = .secondaryLabelColor
        messageLabel.font = .preferredFont(forTextStyle: .callout)
        messageLabel.setAccessibilityIdentifier("preview.text.message")
        message.orientation = .vertical
        message.alignment = .centerX
        message.spacing = 8
        message.setViews([messageIcon, messageLabel], in: .center)
        message.translatesAutoresizingMaskIntoConstraints = false
        message.isHidden = true
        root.addSubview(message)

        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: root.topAnchor),
            column.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            column.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            box.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            box.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            note.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            note.trailingAnchor.constraint(lessThanOrEqualTo: column.trailingAnchor),
            bar.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            message.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            message.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            message.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor, constant: 8),
            message.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor, constant: -8),
        ])
        syncModeControl()
        load()
    }

    // MARK: loading

    private func load() {
        loadTask?.cancel()
        let url = entry.url
        let kind = kind
        loadTask = Task { [weak self] in
            guard let result = await TextLoader.load(url, kind: kind), !Task.isCancelled, let self else { return }
            apply(result)
        }
    }

    private func apply(_ result: TextLoadResult) {
        rendered = nil
        switch result {
        case .unreadable:
            loaded = nil
            fileFacts(lines: nil, encoding: nil)
            showMessage(.unreadable, symbol: "exclamationmark.triangle", text: String(localized: "This file can’t be read."))
        case .loaded(let value):
            loaded = value
            switch value.model.content {
            case .empty:
                fileFacts(lines: nil, encoding: nil)
                showMessage(.empty, symbol: "doc", text: String(localized: "This file is empty."))
            case .binary:
                fileFacts(lines: nil, encoding: nil)
                showMessage(.binary, symbol: "doc.badge.gearshape", text: String(localized: "Binary file"))
            case .text:
                tokenCounts = Dictionary(value.spans.map { (String(describing: $0.kind), 1) }, uniquingKeysWith: +)
                fileFacts(lines: TextDecoding.linesLabel(value.model), encoding: value.model.encoding == .utf8 ? nil : value.model.encoding.rawValue)
                phase = .ready
                showText()
            }
        }
    }

    private func fileFacts(lines: String?, encoding: String?) {
        TextFacts.shared.set(TextFacts.Facts(lines: lines, encoding: encoding), for: entry)
    }

    private func showMessage(_ phase: Phase, symbol: String, text: String) {
        self.phase = phase
        // what is about to be hidden may have the keyboard (a file that became empty or binary while it was being read)
        if let context = (view.window?.windowController as? BrowserWindowController)?.context {
            PreviewPanes.pane(for: context)?.giveUpKeyboard(of: box)
        }
        messageIcon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        messageLabel.stringValue = text
        message.setAccessibilityLabel(text)
        message.isHidden = false
        box.isHidden = true
        note.isHidden = true
        bar.isHidden = true
        textView.textStorage?.setAttributedString(NSAttributedString())
    }

    /// Put the text for the current mode into the text view.
    private func showText() {
        guard let loaded, loaded.model.content == .text else { return }
        message.isHidden = true
        box.isHidden = false
        let attributed: NSAttributedString
        var wantsGutter = false
        switch mode {
        case .rendered:
            attributed = renderedMarkdown(loaded).text
        case .source:
            attributed = CodeText.attributed(text: loaded.model.text, spans: loaded.spans)
            wantsGutter = true
        case .code:
            attributed = CodeText.attributed(text: loaded.model.text, spans: loaded.spans)
            wantsGutter = true
        case .plain:
            attributed = CodeText.attributed(text: loaded.model.text, spans: [])
        }
        let keep = pendingScroll
        pendingScroll = nil
        // A new storage, not `setAttributedString` on the old one: replacing 20,000 list paragraphs in place took the text system a
        // second (measured), a fresh storage takes milliseconds. The selection is dropped first: its range belongs to the old text.
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.layoutManager?.replaceTextStorage(NSTextStorage(attributedString: attributed))
        ruler.lineStarts = wantsGutter ? loaded.lineStarts : []
        scrollView.hasVerticalRuler = wantsGutter
        scrollView.rulersVisible = wantsGutter
        textView.setAccessibilityLabel(
            mode == .rendered ? String(localized: "Rendered Markdown of \(entry.name)") : String(localized: "Contents of \(entry.name)"))
        // the top of the text is below the find bar when that is up (the bar insets the clip view), not at zero
        scrollView.contentView.scroll(to: keep ?? NSPoint(x: 0, y: -scrollView.contentView.contentInsets.top))
        scrollView.reflectScrolledClipView(scrollView.contentView)

        var words: [String] = []
        if let limit = TextDecoding.truncationNote(loaded.model) { words.append(limit) }
        if mode == .rendered, loaded.renderCut, !loaded.model.byteLimited {
            words.append(String(localized: "Rendering the first \(Formatting.formatSize(Int64(TextDecoding.maxRenderedMarkdown)))"))
        }
        if loaded.model.linesCut > 0 { words.append(String(localized: "Long lines are cut")) }
        note.stringValue = words.joined(separator: " · ")
        note.isHidden = words.isEmpty
        bar.isHidden = kind.type != .markdown
    }

    private func renderedMarkdown(_ loaded: LoadedText) -> (text: NSAttributedString, stats: MarkdownRenderer.Stats) {
        if let rendered { return rendered }
        var renderer = MarkdownRenderer()
        let text = renderer.render(loaded.blocks ?? [])
        rendered = (text, renderer.stats)
        return (text, renderer.stats)
    }

    // MARK: Markdown's Rendered / Source switch

    private func syncModeControl() { modeControl.selectedSegment = mode == .source ? 1 : 0 }

    @objc private func modeChanged() { setMarkdownMode(modeControl.selectedSegment == 1 ? .source : .rendered) }

    /// Rendered ↔ Source, remembered for every Markdown file. Switching keeps nothing of the old scroll position (the two have different heights).
    func setMarkdownMode(_ new: Mode) {
        guard kind.type == .markdown, new == .rendered || new == .source, new != mode else { return syncModeControl() }
        mode = new
        syncModeControl()
        try? AppServices.shared.settings.set(
            PreviewTextSettings.namespace, PreviewTextSettings(markdownMode: new == .source ? .source : .rendered))
        if phase == .ready { showText() }
    }

    var isMarkdown: Bool { kind.type == .markdown }

    /// The text takes the keyboard and shows its find bar (command `preview.text.find`).
    func showFind() {
        guard phase == .ready else { return }
        view.window?.makeFirstResponder(textView)
        textView.showFindBar()
    }

    func toggleMarkdownMode() { setMarkdownMode(mode == .source ? .rendered : .source) }

    // MARK: PreviewRendering

    func update(entry new: FileEntry) -> Bool {
        guard new.url == entry.url else { return false }
        let changed = new.modified != entry.modified || new.size != entry.size
        entry = new
        if changed, isViewLoaded {
            pendingScroll = scrollView.contentView.bounds.origin  // an edited file keeps the place the user was reading
            load()
        }
        return true
    }

    var testState: [String: Any] {
        guard isViewLoaded else { return ["state": "loading"] }
        var result: [String: Any] = [
            "state": phase.rawValue,
            "kind": kind.type.rawValue,
            "language": kind.language.rawValue,
            "label": kind.label,
            "mode": mode.rawValue,
            "findBar": textView.usesFindBar,
            "findBarShown": textView.isFindBarShown,
            "firstResponder": view.window?.firstResponder === textView,
        ]
        if let link = LinkConfirmation.last { result["lastLink"] = ["url": link.url, "outcome": link.outcome.rawValue] }
        result["openedLinks"] = LinkConfirmation.opened
        switch phase {
        case .binary, .empty, .unreadable:
            result["message"] = messageLabel.stringValue
        case .ready:
            guard let loaded else { break }
            let model = loaded.model
            result["encoding"] = model.encoding.rawValue
            result["lines"] = model.lineCount
            result["shownLines"] = model.shownLines
            result["linesLabel"] = TextDecoding.linesLabel(model)
            result["truncated"] = model.isTruncated
            result["byteLimited"] = model.byteLimited
            result["lineLimited"] = model.lineLimited
            result["linesCut"] = model.linesCut
            result["note"] = note.isHidden ? "" : note.stringValue
            result["length"] = textView.textStorage?.length ?? 0
            result["string"] = String((textView.textStorage?.string ?? "").prefix(6_000))
            result["selectedLength"] = textView.selectedRange().length
            // how far the text is scrolled from its top (0 = the first line is the first thing under the find bar, if that is up)
            result["scrollOffset"] = Double(scrollView.contentView.bounds.origin.y + scrollView.contentView.contentInsets.top)
            result["gutter"] = ["visible": scrollView.rulersVisible, "digits": ruler.digits, "lines": ruler.lineStarts.count, "width": Double(ruler.ruleThickness)]
            result["wraps"] = textView.textContainer?.widthTracksTextView ?? false
            result["highlightedLength"] = loaded.coloredLength
            result["spanCount"] = loaded.spans.count
            result["tokens"] = tokenCounts
            result["colors"] = colorState()
            if mode == .rendered {
                let stats = renderedMarkdown(loaded).stats
                result["markdown"] = [
                    "headings": stats.headings, "paragraphs": stats.paragraphs, "lists": stats.lists, "tasksOpen": stats.tasksOpen,
                    "tasksDone": stats.tasksDone, "tables": stats.tables, "codeBlocks": stats.codeBlocks, "quotes": stats.quotes,
                    "rules": stats.rules, "links": stats.links, "inertLinks": stats.inertLinks, "images": stats.images,
                    "tablesCut": stats.tablesCut, "tableRowsHidden": stats.tableRowsHidden, "tablesAsText": stats.tablesAsText,
                    "renderCut": loaded.renderCut,
                ]
                result["linkFrames"] = linkFrames()
            }
        case .loading:
            break
        }
        return result
    }

    /// The colour of each kind of run that is on screen as `#RRGGBB` (as the view's appearance resolves it), the text colour, and the
    /// first runs of the text with their kind and colour: what the e2e checks "the code is coloured" against.
    private func colorState() -> [String: Any] {
        var kinds: [String: String] = [:]
        var runs: [[String: Any]] = []
        guard let storage = textView.textStorage else { return [:] }
        let scan = NSRange(location: 0, length: min(storage.length, 8_000))
        storage.enumerateAttribute(SyntaxPalette.tokenKey, in: scan, options: []) { value, range, _ in
            guard let raw = value as? UInt8, let kind = SyntaxKind(rawValue: raw) else { return }
            let name = String(describing: kind)
            let color = hex(storage.attribute(.foregroundColor, at: range.location, effectiveRange: nil) as? NSColor)
            kinds[name] = color
            if runs.count < 40 { runs.append(["text": String(storage.attributedSubstring(from: range).string.prefix(24)), "token": name, "color": color]) }
        }
        return ["text": hex(NSColor.labelColor), "tokens": kinds, "runs": runs]
    }

    private func hex(_ color: NSColor?) -> String {
        var result = "?"
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            if let rgb = color?.usingColorSpace(.sRGB) {
                result = String(format: "#%02X%02X%02X", Int((rgb.redComponent * 255).rounded()), Int((rgb.greenComponent * 255).rounded()), Int((rgb.blueComponent * 255).rounded()))
            }
        }
        return result
    }

    /// Where the offered links are that are on screen, in the driver's window coordinates (origin top-left of the window frame, y down),
    /// so a test can click one with a real mouse event.
    private func linkFrames() -> [[String: Any]] {
        guard let storage = textView.textStorage, let layout = textView.layoutManager, let container = textView.textContainer,
            let window = view.window
        else { return [] }
        var frames: [[String: Any]] = []
        let visible = textView.visibleRect
        storage.enumerateAttribute(.link, in: NSRange(location: 0, length: storage.length), options: []) { value, range, _ in
            guard frames.count < 20, let url = value as? URL else { return }
            let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            // a link that wraps has several rects; the first one is where a click lands
            var first: NSRect?
            layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { rect, stop in
                first = rect
                stop.pointee = true
            }
            guard var rect = first else { return }
            rect.origin.x += textView.textContainerOrigin.x
            rect.origin.y += textView.textContainerOrigin.y
            rect = rect.intersection(visible)
            guard !rect.isNull, rect.width > 1, rect.height > 1 else { return }
            let inWindow = textView.convert(rect, to: nil)
            frames.append([
                "text": storage.attributedSubstring(from: range).string, "url": url.absoluteString,
                "x": Double(inWindow.minX), "y": Double(window.frame.height - inWindow.maxY),
                "width": Double(inWindow.width), "height": Double(inWindow.height),
            ])
        }
        return frames
    }
}
