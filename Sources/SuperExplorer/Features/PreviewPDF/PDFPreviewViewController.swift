import AppKit
import PDFKit
import SuperExplorerCore

/// The PDF renderer of the preview pane: PDFKit's `PDFView` fitted to the pane's width and scrolling continuously, a strip of page
/// thumbnails (`PDFThumbnailView`, left of the page — it steps aside in a narrow pane), "Page N of M" with previous / next, Find in PDF with
/// its own counter and next / previous, and zoom (Fit, − / +, pinch, View ▸ Zoom In / Out / to Fit / Actual Size).
/// A locked PDF shows a lock and a password field; a damaged one says so. The document is opened off the main thread and a search runs on
/// PDFKit's own thread; both stop when the selection moves on (the pane drops this controller). A PDF is shown, never run and never
/// followed: see `PreviewPDFView` for what a link or an action can do (a click on a web address opens it in the browser; nothing else).
final class PDFPreviewViewController: NSViewController, PreviewRendering, PreviewZoomable, PDFViewDelegate, NSSearchFieldDelegate {
    private(set) var entry: FileEntry

    private enum Phase: String { case loading, loaded, locked, failed }
    private var phase = Phase.loading

    private let area = NSView()
    private let pdfView = PreviewPDFView()
    private let thumbnails = PDFThumbnailView()
    private let lockView = PDFLockView()
    private let message = PreviewMessage.label()
    private let spinner = NSProgressIndicator()

    private let pageLabel = NSTextField(labelWithString: "")
    private let previousPageButton = NSButton()
    private let nextPageButton = NSButton()
    private let fitButton = NSButton()
    private let zoomOutButton = NSButton()
    private let zoomInButton = NSButton()
    private let findField = NSSearchField()
    private let findCount = NSTextField(labelWithString: "")
    private let previousMatchButton = NSButton()
    private let nextMatchButton = NSButton()
    private let footer = NSStackView()
    private let pageBar = NSStackView()
    private let findBar = NSStackView()

    private let finder = PDFFinder()
    private var openTask: Task<Void, Never>?
    private var searchTask: Task<Void, Never>?
    private var highlightTask: Task<Void, Never>?
    private var lastCurrentMatch: PDFSelection?
    private var observers: [NSObjectProtocol] = []

    /// 1-based. The label names it; `PDFPreview.currentPage` decides it after every scroll.
    private var currentPage = 1
    /// A page the app itself scrolled to (a step, a Find match): the label names it while any of it shows, until the user scrolls on.
    private struct Pin {
        var page: Int
        var origin: CGPoint
    }
    private var pin: Pin?
    /// The user's choice for the strip of thumbnails (nil = by width) and what the width made of it.
    private var thumbnailsChoice: Bool? = AppServices.shared.settings.get(PDFPreview.Settings.namespace, fallback: PDFPreview.Settings()).thumbnails
    private var thumbnailsShown = true
    private var stripConstraints: [NSLayoutConstraint] = []
    private var fullWidthConstraints: [NSLayoutConstraint] = []
    private var areaBottom: NSLayoutConstraint?
    /// A page to go back to once a reloaded document is in (the user was reading it).
    private var pageToRestore: Int?
    private var openedAt = ContinuousClock.now
    private var openMilliseconds: Int?

    /// PDFKit's thumbnail view draws each page 28 pt smaller than `thumbnailSize` (the selection highlight and shadow live in that margin),
    /// so 60 × 76 gives 32 pt wide pages in a strip 60 pt wide.
    private static let stripWidth: CGFloat = 60
    private static let thumbnailSize = NSSize(width: 60, height: 76)

    /// How many of these exist right now (the driver checks that the pane lets go of the ones the selection stepped past).
    private(set) static var live = 0

    init(entry: FileEntry) {
        self.entry = entry
        super.init(nibName: nil, bundle: nil)
        Self.live += 1
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// The pane lets go of a renderer the moment the selection moves on: its open is cancelled with it (`openForPreview` leaves the
    /// queue, or its result is dropped) and so is a search that is still reading pages.
    isolated deinit {
        Self.live -= 1
        openTask?.cancel()
        searchTask?.cancel()
        highlightTask?.cancel()
        finder.cancel(notify: false)
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    // MARK: view

    override func loadView() {
        let root = NSView()
        root.setAccessibilityIdentifier("preview.pdf")
        root.setAccessibilityElement(false)
        view = root

        area.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(area)

        // the page(s): fitted to the width, scrolling continuously, in the pane's own (transparent) colours
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.minScaleFactor = CGFloat(PDFPreview.minScale)
        pdfView.maxScaleFactor = CGFloat(PDFPreview.maxScale)
        pdfView.autoScales = true  // after the limits: setting them turns it off
        pdfView.backgroundColor = .clear
        pdfView.delegate = self
        pdfView.onPageKey = { [weak self] step in self?.stepPage(step) }
        pdfView.onWebLink = { url in AppServices.shared.opener.openLink(url) }  // the default browser; recorded, not opened, under e2e
        pdfView.setAccessibilityIdentifier("preview.pdf.view")
        pdfView.setAccessibilityLabel(entry.name)
        area.addSubview(pdfView)

        thumbnails.translatesAutoresizingMaskIntoConstraints = false
        thumbnails.pdfView = pdfView
        thumbnails.thumbnailSize = Self.thumbnailSize
        thumbnails.maximumNumberOfColumns = 1
        thumbnails.backgroundColor = .clear
        thumbnails.labelFont = .systemFont(ofSize: NSFont.smallSystemFontSize - 1)
        thumbnails.allowsDragging = false
        thumbnails.setAccessibilityIdentifier("preview.pdf.thumbnails")
        thumbnails.setAccessibilityLabel(String(localized: "Pages"))
        area.addSubview(thumbnails)

        lockView.translatesAutoresizingMaskIntoConstraints = false
        lockView.tryPassword = { [weak self] password in self?.unlock(with: password) ?? false }
        lockView.isHidden = true
        area.addSubview(lockView)

        message.isHidden = true
        PreviewMessage.center(message, in: area)

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isIndeterminate = true
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.setAccessibilityLabel(String(localized: "Loading"))
        area.addSubview(spinner)

        configureBars()
        tameThumbnailScroller()
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 4
        footer.detachesHiddenViews = true
        footer.setViews([pageBar, findBar], in: .top)
        footer.translatesAutoresizingMaskIntoConstraints = false
        footer.setAccessibilityElement(false)
        root.addSubview(footer)

        let areaBottom = area.bottomAnchor.constraint(equalTo: footer.topAnchor)
        self.areaBottom = areaBottom
        NSLayoutConstraint.activate([
            area.topAnchor.constraint(equalTo: root.topAnchor),
            area.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            area.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            areaBottom,
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            pageBar.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            pageBar.trailingAnchor.constraint(equalTo: footer.trailingAnchor),
            findBar.leadingAnchor.constraint(equalTo: footer.leadingAnchor),
            findBar.trailingAnchor.constraint(equalTo: footer.trailingAnchor),

            lockView.topAnchor.constraint(equalTo: area.topAnchor),
            lockView.bottomAnchor.constraint(equalTo: area.bottomAnchor),
            lockView.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            lockView.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            spinner.centerXAnchor.constraint(equalTo: area.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: area.centerYAnchor),
        ])
        stripConstraints = [
            thumbnails.leadingAnchor.constraint(equalTo: area.leadingAnchor),
            thumbnails.topAnchor.constraint(equalTo: area.topAnchor),
            thumbnails.bottomAnchor.constraint(equalTo: area.bottomAnchor),
            thumbnails.widthAnchor.constraint(equalToConstant: Self.stripWidth),
            pdfView.leadingAnchor.constraint(equalTo: thumbnails.trailingAnchor, constant: 4),
        ]
        fullWidthConstraints = [pdfView.leadingAnchor.constraint(equalTo: area.leadingAnchor)]
        NSLayoutConstraint.activate([
            pdfView.trailingAnchor.constraint(equalTo: area.trailingAnchor),
            pdfView.topAnchor.constraint(equalTo: area.topAnchor),
            pdfView.bottomAnchor.constraint(equalTo: area.bottomAnchor),
        ])
        NSLayoutConstraint.activate(stripConstraints)

        finder.onChange = { [weak self] in self?.findChanged() }
        observe()
        applyPhase()
        open()
    }

    private func configureBars() {
        pageLabel.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        pageLabel.textColor = .secondaryLabelColor
        pageLabel.lineBreakMode = .byTruncatingTail
        pageLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pageLabel.setAccessibilityIdentifier("preview.pdf.page-label")

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        configure(previousPageButton, symbol: "chevron.up", label: String(localized: "Previous Page"), id: "preview.pdf.previous-page", action: #selector(previousPagePressed))
        configure(nextPageButton, symbol: "chevron.down", label: String(localized: "Next Page"), id: "preview.pdf.next-page", action: #selector(nextPagePressed))
        configure(fitButton, symbol: "arrow.up.left.and.down.right.magnifyingglass", label: String(localized: "Zoom to Fit"), id: "preview.pdf.zoom-fit", action: #selector(fitPressed))
        configure(zoomOutButton, symbol: "minus.magnifyingglass", label: String(localized: "Zoom Out"), id: "preview.pdf.zoom-out", action: #selector(zoomOutPressed))
        configure(zoomInButton, symbol: "plus.magnifyingglass", label: String(localized: "Zoom In"), id: "preview.pdf.zoom-in", action: #selector(zoomInPressed))
        pageBar.orientation = .horizontal
        pageBar.spacing = 2
        pageBar.alignment = .centerY
        pageBar.setViews([pageLabel, previousPageButton, nextPageButton, spacer, fitButton, zoomOutButton, zoomInButton], in: .leading)
        pageBar.setCustomSpacing(6, after: pageLabel)
        pageBar.translatesAutoresizingMaskIntoConstraints = false
        pageBar.setAccessibilityIdentifier("preview.pdf.page-bar")
        pageBar.setAccessibilityLabel(String(localized: "PDF controls"))
        pageBar.heightAnchor.constraint(equalToConstant: 22).isActive = true

        findField.placeholderString = String(localized: "Find in PDF")
        findField.controlSize = .small
        findField.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        findField.delegate = self
        findField.sendsSearchStringImmediately = false
        findField.setAccessibilityIdentifier("preview.pdf.find")
        findField.setAccessibilityLabel(String(localized: "Find in PDF"))
        findField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        findField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        findField.widthAnchor.constraint(greaterThanOrEqualToConstant: 70).isActive = true

        findCount.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        findCount.textColor = .secondaryLabelColor
        findCount.lineBreakMode = .byTruncatingTail
        findCount.alignment = .right
        findCount.setContentCompressionResistancePriority(.defaultLow + 1, for: .horizontal)
        findCount.setContentHuggingPriority(.required, for: .horizontal)
        findCount.setAccessibilityIdentifier("preview.pdf.find-count")
        findCount.isHidden = true
        configure(previousMatchButton, symbol: "chevron.up", label: String(localized: "Previous Match"), id: "preview.pdf.previous-match", action: #selector(previousMatchPressed))
        configure(nextMatchButton, symbol: "chevron.down", label: String(localized: "Next Match"), id: "preview.pdf.next-match", action: #selector(nextMatchPressed))
        previousMatchButton.isHidden = true
        nextMatchButton.isHidden = true
        findBar.orientation = .horizontal
        findBar.spacing = 2
        findBar.alignment = .centerY
        findBar.setViews([findField, findCount, previousMatchButton, nextMatchButton], in: .leading)
        findBar.setCustomSpacing(6, after: findField)
        findBar.translatesAutoresizingMaskIntoConstraints = false
        findBar.setAccessibilityIdentifier("preview.pdf.find-bar")
        findBar.setAccessibilityLabel(String(localized: "Find in PDF"))
        findBar.heightAnchor.constraint(equalToConstant: 22).isActive = true
    }

    /// An icon button like the image preview's toolbar (an SF Symbol, secondary colour); its symbol description is the VoiceOver label.
    private func configure(_ button: NSButton, symbol: String, label: String, id: String, action: Selector) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        button.imagePosition = .imageOnly
        button.isBordered = false
        button.bezelStyle = .toolbar
        button.contentTintColor = .secondaryLabelColor
        button.target = self
        button.action = action
        button.controlSize = .small
        button.toolTip = label
        button.setAccessibilityIdentifier(id)
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
    }

    /// The strip's own scroll view uses overlay scrollers whatever the Mac is set to: a legacy scroller would eat a third of a 60 pt strip.
    private func tameThumbnailScroller() {
        func find(_ view: NSView) -> NSScrollView? {
            if let scroll = view as? NSScrollView { return scroll }
            for sub in view.subviews { if let found = find(sub) { return found } }
            return nil
        }
        guard let scroll = find(thumbnails) else { return }
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
    }

    private func observe() {
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, object: AnyObject?, _ handler: @escaping @MainActor (PDFPreviewViewController) -> Void) {
            observers.append(
                center.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { if let self { handler(self) } }
                })
        }
        on(.PDFViewScaleChanged, object: pdfView) { $0.refreshChrome() }
        on(.PDFViewPageChanged, object: pdfView) { $0.recomputeCurrentPage() }
        on(.PDFViewVisiblePagesChanged, object: pdfView) { $0.recomputeCurrentPage() }
    }

    /// The inner scroll view (PDFView hides it) tells us about every scroll: the page the label names follows it.
    private var watchedClip: NSClipView?
    private func watchScrolling() {
        guard let clip = pdfView.documentView?.enclosingScrollView?.contentView, clip !== watchedClip else { return }
        watchedClip = clip
        clip.postsBoundsChangedNotifications = true
        observers.append(
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.recomputeCurrentPage() }
            })
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        updatePlacement()
    }

    /// The strip of thumbnails goes left of the page when the user wants it, or — they have not said — when the pane has the width for it.
    private func updatePlacement() {
        let wanted = PDFPreview.showsThumbnails(width: Double(view.bounds.width), choice: thumbnailsChoice, previous: thumbnailsShown)
        guard wanted != thumbnailsShown else { return }
        thumbnailsShown = wanted
        applyStrip()
    }

    private func applyStrip() {
        NSLayoutConstraint.deactivate(thumbnailsShown ? fullWidthConstraints : stripConstraints)
        NSLayoutConstraint.activate(thumbnailsShown ? stripConstraints : fullWidthConstraints)
        thumbnails.isHidden = !(phase == .loaded && thumbnailsShown)
        view.needsLayout = true
    }

    /// View ▸ Show / Hide Page Thumbnails: the choice is remembered (and beats the width).
    func toggleThumbnails() {
        thumbnailsChoice = !thumbnailsShown
        try? AppServices.shared.settings.set(PDFPreview.Settings.namespace, PDFPreview.Settings(thumbnails: thumbnailsChoice))
        updatePlacement()
    }

    var thumbnailsAreShown: Bool { thumbnailsShown }

    // MARK: loading

    private func open() {
        openTask?.cancel()
        openedAt = .now
        let url = entry.url
        openTask = Task { [weak self] in
            guard let opened = await PDFLoading.openForPreview(url), !Task.isCancelled, let self else { return }
            if case .document(let document) = opened { show(document) } else { show(nil) }
        }
    }

    /// The file changed on disk: read it again, and go back to the page the user was on.
    private func reload() {
        pageToRestore = phase == .loaded ? currentPage : pageToRestore
        open()
    }

    /// Test seam: reads the view's `document` on a background thread, as PDFKit itself does.
    func readDocumentOffMain() {
        pdfView.performSelector(inBackground: #selector(getter: PDFView.document), with: nil)
    }

    private func show(_ document: PDFDocument?) {
        finder.cancel(notify: false)
        guard let document else {
            pdfView.install(nil)
            phase = .failed
            message.stringValue = String(localized: "This PDF can’t be shown. It may be damaged or unsupported.")
            applyPhase()
            return
        }
        if document.isLocked {
            // the password is asked for, tried once and forgotten (see `PDFLockView`); the locked document waits here until it is
            lockedDocument = document
            pdfView.install(nil)
            lockView.reset()
            phase = .locked
            applyPhase()
            return
        }
        install(document)
    }

    private var lockedDocument: PDFDocument?

    /// `PDFLockView` has a password to try. Returns whether it opened the document.
    private func unlock(with password: String) -> Bool {
        guard let document = lockedDocument else { return false }
        guard document.unlock(withPassword: password) else { return false }
        lockedDocument = nil
        install(document)
        return true
    }

    private func install(_ document: PDFDocument) {
        lockedDocument = nil
        pdfView.install(document)
        phase = document.pageCount > 0 ? .loaded : .failed
        if phase == .failed {
            message.stringValue = String(localized: "This PDF has no pages to show.")
        } else {
            PDFPageCounts.shared.record(document.pageCount, for: entry)
            let page = PDFPreview.clampPage(pageToRestore ?? 1, count: document.pageCount)
            pageToRestore = nil
            currentPage = page
            if page > 1 { goToPage(page) }
            watchScrolling()
            openMilliseconds = Int((ContinuousClock.now - openedAt) / .milliseconds(1))
            if findField.stringValue.isEmpty == false { scheduleSearch(after: .zero) }  // the file was rewritten: look again
        }
        applyPhase()
    }

    /// Show what the phase calls for: the page and its controls, the lock, the message or the spinner.
    private func applyPhase() {
        let loaded = phase == .loaded
        pdfView.isHidden = !loaded
        thumbnails.isHidden = !(loaded && thumbnailsShown)
        lockView.isHidden = phase != .locked
        message.isHidden = phase != .failed
        footer.isHidden = !loaded
        areaBottom?.constant = loaded ? -6 : 0
        if phase == .loading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        refreshChrome()
        view.needsLayout = true
    }

    // MARK: pages

    private var pageCount: Int { pdfView.document?.pageCount ?? 0 }
    var pageTotal: Int { pageCount }
    var currentPageNumber: Int { currentPage }

    /// Go to a page (1-based) and put its top at the top of the view.
    func goToPage(_ number: Int) {
        guard let document = pdfView.document, document.pageCount > 0 else { return }
        let page = PDFPreview.clampPage(number, count: document.pageCount)
        currentPage = page
        pin = nil  // an earlier hold must not follow this scroll
        if let target = document.page(at: page - 1) { pdfView.go(to: target) }
        pinCurrentPage()
        refreshChrome()
    }

    private func pinCurrentPage() {
        pin = Pin(page: currentPage, origin: watchedClip?.bounds.origin ?? .zero)
    }

    func stepPage(_ step: Int) { goToPage(currentPage + step) }

    private func recomputeCurrentPage() {
        guard phase == .loaded, let document = pdfView.document, document.pageCount > 0 else { return }
        var extents: [PDFPreview.PageExtent] = []
        for page in pdfView.visiblePages {
            let index = document.index(for: page)
            guard index != NSNotFound else { continue }
            let rect = pdfView.convert(page.bounds(for: pdfView.displayBox), from: page)
            extents.append(.init(page: index + 1, top: Double(rect.minY), bottom: Double(rect.maxY)))
        }
        extents.sort { $0.page < $1.page }
        if let held = pin {
            // the app's own scroll is done when go(to:) returns; any later move of the view is the user's, and ends the hold
            let origin = watchedClip?.bounds.origin ?? .zero
            if abs(origin.x - held.origin.x) < 0.5, abs(origin.y - held.origin.y) < 0.5, extents.contains(where: { $0.page == held.page }) {
                if currentPage != held.page {
                    currentPage = held.page
                    refreshChrome()
                }
                return
            }
            pin = nil
        }
        let page = PDFPreview.currentPage(
            current: currentPage, extents: extents, viewTop: Double(pdfView.bounds.minY), viewBottom: Double(pdfView.bounds.maxY),
            count: document.pageCount)
        guard page != currentPage else { return }
        currentPage = page
        refreshChrome()
    }

    @objc private func previousPagePressed() { stepPage(-1) }
    @objc private func nextPagePressed() { stepPage(1) }

    /// The bars follow the document: "Page 2 of 3", the buttons at their limits, the zoom state.
    private func refreshChrome() {
        let count = pageCount
        pageLabel.stringValue = count > 0 ? PDFPreview.pageLabel(page: currentPage, count: count) : ""
        previousPageButton.isEnabled = phase == .loaded && currentPage > 1
        nextPageButton.isEnabled = phase == .loaded && currentPage < count
        fitButton.isHidden = pdfView.autoScales
        zoomOutButton.isEnabled = canZoomOut
        zoomInButton.isEnabled = canZoomIn
        updateFindChrome()
    }

    // MARK: zoom

    private var scale: Double { Double(pdfView.scaleFactor) }
    var canZoomIn: Bool { phase == .loaded && PDFPreview.canZoomIn(scale: scale) }
    var canZoomOut: Bool { phase == .loaded && PDFPreview.canZoomOut(scale: scale) }
    var canZoomToFit: Bool { phase == .loaded && !pdfView.autoScales }
    var canActualSize: Bool { phase == .loaded && !PDFPreview.isActualSize(scale: scale) }

    func zoomIn() { if canZoomIn { setScale(PDFPreview.zoomStep(scale: scale, direction: 1)) } }
    func zoomOut() { if canZoomOut { setScale(PDFPreview.zoomStep(scale: scale, direction: -1)) } }
    func zoomToFit() {
        pdfView.autoScales = true
        refreshChrome()
    }
    func actualSize() { setScale(1) }

    private func setScale(_ value: Double) {
        pdfView.autoScales = false
        pdfView.scaleFactor = CGFloat(min(PDFPreview.maxScale, max(PDFPreview.minScale, value)))
        refreshChrome()
    }

    @objc private func fitPressed() { zoomToFit() }
    @objc private func zoomOutPressed() { zoomOut() }
    @objc private func zoomInPressed() { zoomIn() }

    // MARK: find

    /// Put the cursor in the find field (Edit ▸ Find in PDF).
    func focusFind() {
        guard phase == .loaded else { return }
        view.window?.makeFirstResponder(findField)
        findField.selectText(nil)
    }

    var hasMatches: Bool { finder.state.count > 0 }

    func findNext() { move(finder.next()) }
    func findPrevious() { move(finder.previous()) }

    private func move(_ selection: PDFSelection?) {
        guard selection != nil else { return }
        showCurrentMatch()
    }

    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === findField else { return }
        scheduleSearch(after: .milliseconds(200))
    }

    /// Return = next match, ⇧Return = previous; Esc clears the field (and the highlights).
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === findField else { return false }
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            if searchTask != nil { scheduleSearch(after: .zero) } else if NSEvent.modifierFlags.contains(.shift) { findPrevious() } else { findNext() }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            guard !findField.stringValue.isEmpty else { return false }
            findField.stringValue = ""
            scheduleSearch(after: .zero)
            return true
        default:
            return false
        }
    }

    /// The search field was cleared with its own ✕ button.
    func searchFieldDidEndSearching(_ sender: NSSearchField) { scheduleSearch(after: .zero) }

    private func scheduleSearch(after delay: Duration) {
        searchTask?.cancel()
        searchTask = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled, let self else { return }
            searchTask = nil
            runSearch()
        }
    }

    private func runSearch() {
        guard let document = pdfView.document else { return }
        lastCurrentMatch = nil
        pdfView.highlightedSelections = nil
        finder.search(findField.stringValue, in: document)
    }

    /// PDFKit reports: a match came in, or the search ended.
    private func findChanged() {
        updateFindChrome()
        if finder.state.count == 1, lastCurrentMatch == nil { showCurrentMatch() }  // the first match: go there
        if finder.matches.isEmpty {
            pdfView.highlightedSelections = nil
        } else if finder.state.isSearching {
            scheduleHighlights()
        } else {
            highlightTask?.cancel()
            highlightTask = nil
            pdfView.highlightedSelections = finder.matches  // the search is over: the last matches show at once
        }
    }

    private func updateFindChrome() {
        let state = finder.state
        findCount.stringValue = state.label
        findCount.isHidden = !state.isActive
        previousMatchButton.isHidden = !state.isActive
        nextMatchButton.isHidden = !state.isActive
        previousMatchButton.isEnabled = state.count > 0
        nextMatchButton.isEnabled = state.count > 0
    }

    /// Highlights are handed to PDFView in batches while matches pour in (each hand-over redraws).
    private func scheduleHighlights() {
        guard highlightTask == nil else { return }
        highlightTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60))
            guard !Task.isCancelled, let self else { return }
            highlightTask = nil
            pdfView.highlightedSelections = finder.matches.isEmpty ? nil : finder.matches
        }
    }

    /// The current match in the stronger colour, scrolled into view.
    private func showCurrentMatch() {
        guard let selection = finder.current else { return }
        if let last = lastCurrentMatch, last !== selection { last.color = .findHighlightColor }
        selection.color = .systemOrange
        lastCurrentMatch = selection
        pdfView.highlightedSelections = finder.matches
        pin = nil  // an earlier hold must not follow this scroll
        if let page = selection.pages.first, let document = pdfView.document {
            let index = document.index(for: page)
            if index != NSNotFound { currentPage = index + 1 }
            // the match goes near the top of the view with a little of what is above it (a plain go(to: selection) scrolls the least:
            // a match on the next page may then leave the previous page whole in view and the label on it)
            var rect = selection.bounds(for: page)
            rect.size.height += 36
            pdfView.go(to: rect, on: page)
        } else {
            pdfView.go(to: selection)
        }
        pinCurrentPage()
        recomputeCurrentPage()
        refreshChrome()
    }

    @objc private func previousMatchPressed() { findPrevious() }
    @objc private func nextMatchPressed() { findNext() }

    // MARK: PDFViewDelegate — a document is shown, never followed: every request of its own is refused

    // (a link opens in two places only, both the user's own press on a web address: a click, in `PreviewPDFView.mouseUp`, and an assistive
    // technology's press, in `PreviewPDFView.perform`. Whatever PDFKit comes to ask here it decided for itself — a link it handled some
    // other way, the document's own Print / Find / Go to Page / other-PDF actions.)

    func pdfViewWillClick(onLink sender: PDFView, with url: URL) { pdfView.refused() }
    func pdfViewPerformPrint(_ sender: PDFView) { pdfView.refused() }
    func pdfViewPerformFind(_ sender: PDFView) { pdfView.refused() }
    func pdfViewPerformGo(toPage sender: PDFView) { pdfView.refused() }
    func pdfViewOpenPDF(_ sender: PDFView, forRemoteGoToAction action: PDFActionRemoteGoTo) { pdfView.refused() }

    // MARK: PreviewRendering

    func update(entry new: FileEntry) -> Bool {
        guard new.url == entry.url else { return false }
        let changed = new.modified != entry.modified || new.size != entry.size
        entry = new
        if changed, isViewLoaded { reload() }  // a rewritten PDF is read again, at the page and zoom the user left it
        return true
    }

    var testState: [String: Any] {
        guard isViewLoaded else { return ["state": Phase.loading.rawValue] }
        let find = finder.state
        let findPhase = !find.isActive ? "idle" : find.isSearching ? "searching" : "done"
        var findState: [String: Any] = [
            "query": findField.stringValue, "state": findPhase, "count": find.count, "label": find.label, "capped": find.isCapped,
            "highlighted": pdfView.highlightedSelections?.count ?? 0,
        ]
        if let current = find.current { findState["current"] = current + 1 }
        if let selection = finder.current, let page = selection.pages.first, let document = pdfView.document {
            findState["currentPage"] = document.index(for: page) + 1
        }
        var result: [String: Any] = [
            "state": phase.rawValue,
            "pageCount": pageCount,
            "page": currentPage,
            "pageLabel": pageLabel.stringValue,
            "thumbnails": Self.frame(of: thumbnails, hidden: thumbnails.isHidden).merging(["choice": thumbnailsChoice as Any]) { $1 },
            "pages": Self.frame(of: pdfView, hidden: pdfView.isHidden),
            "fit": pdfView.autoScales,
            "zoomPercent": (scale * 1000).rounded() / 10,
            "zoomLabel": PDFPreview.zoomLabel(scale: scale, isFit: pdfView.autoScales),
            "find": findState,
            "blockedActions": pdfView.blockedActions,
            "openedLinks": AppServices.shared.opener.links,
            "locked": phase == .locked,
            "lockError": lockView.hasFailure,
            "pane": ["width": Double(view.bounds.width), "height": Double(view.bounds.height)],
            "keyboardInPDF": view.window?.firstResponder === pdfView,
        ]
        if let openMilliseconds { result["openMilliseconds"] = openMilliseconds }
        // what the context menu on the selected text would offer (PDFKit's menu, cut down by `PreviewPDFView.tame`)
        if let selection = pdfView.currentSelection, let page = selection.pages.first, let text = selection.string, !text.isEmpty {
            let rect = pdfView.convert(selection.bounds(for: page), from: page)
            result["selection"] = text
            result["selectionMenu"] = pdfView.menuActions(atViewPoint: NSPoint(x: rect.midX, y: rect.midY))
        }
        if phase == .failed { result["message"] = message.stringValue }
        if let document = pdfView.document { result["encrypted"] = document.isEncrypted }
        return result
    }

    private static func frame(of view: NSView, hidden: Bool) -> [String: Any] {
        ["x": Double(view.frame.minX), "y": Double(view.frame.minY), "width": Double(view.frame.width), "height": Double(view.frame.height), "hidden": hidden]
    }
}
