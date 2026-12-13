import AppKit
import SuperExplorerCore
import WebKit

/// What the HTML preview did, for the test driver (`features.preview-html`).
@MainActor
final class HTMLPreviewStats {
    static let shared = HTMLPreviewStats()
    /// Renderers alive right now (the pane must let go of the ones the selection stepped past) and web views alive / ever made (a
    /// web view is a process: arrowing through a folder of pages must not start one per page).
    var liveRenderers = 0
    var liveWebViews = 0
    var webViewsMade = 0
    var sourceReads = 0
}

/// **e2e only** (`SE_E2E=1`; an installed app drops every `SE_*` variable): `SE_HTML_WALLS_OFF=csp,rules,proxy,input` takes the named walls of
/// the HTML preview away, so a test can prove that each of the others holds alone — and that the test itself can tell a page that
/// reached the network from one that did not. JavaScript, the scheme handler and the navigation delegate can never be switched off.
@MainActor
enum HTMLPreviewWalls {
    static let off: Set<String> = {
        guard AppServices.shared.environment.isE2E else { return [] }
        return Set((ProcessInfo.processInfo.environment["SE_HTML_WALLS_OFF"] ?? "").split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) })
    }()
    static var policy: Bool { !off.contains("csp") }
    static var rules: Bool { !off.contains("rules") }
    static var proxy: Bool { !off.contains("proxy") }
    static var input: Bool { !off.contains("input") }
}

/// The HTML renderer of the preview pane: the page drawn by a locked-down `WKWebView` — **nothing runs and nothing is fetched** —
/// with a Rendered / Source switch over it, the file's address in a small bar and, under it, the note that says why the page may
/// look still: "Scripts and network requests are off in the preview. Open in a browser to run it."
///
/// The walls, each one enough by itself (Core `HTMLPreview` holds every decision, unit-tested):
/// 1. **No JavaScript**: `allowsContentJavaScript = false` on the configuration and again on every navigation.
/// 2. **No origin but ours**: the page is served by `HTMLSchemeHandler` under `se-preview://local/<path>`, which reads only the page
///    and the pictures, style sheets and fonts of **its own folder** (real paths, so no `..` and no link leads out).
/// 3. **A Content-Security-Policy on every answer**: `default-src 'none'` + `sandbox` — no script, no frame, no form, no fetch, no
///    media, pictures / styles / fonts from our scheme only.
/// 4. **A content rule list** that blocks every `http(s)`, `ws(s)`, `ftp` and `file` load, whatever asks for it.
/// 5. **The navigation delegate** (`HTMLWebGuard`): the one main-frame load of the page is allowed; a link, a frame, a redirect, a
///    refresh, a pop-up — cancelled and counted. A click on a link does nothing.
/// 6. **Nothing kept**: a non-persistent data store (no cookies, no cache, no storage on disk).
///
/// A page is laid out up to 1280 px wide and scaled to the pane (never below 60 %, Hap's Q2.9), so a small page reads at a sensible
/// size and the pane's width is never the page's. The web view follows the system's appearance: a page that knows dark mode
/// (`color-scheme`, `prefers-color-scheme`) is dark, any other is drawn on WebKit's own white canvas — black on white, readable on a
/// dark pane, as in Safari. The web view is made only once the selection has rested for a moment, and goes with the renderer.
final class HTMLPreviewViewController: NSViewController, PreviewRendering {
    enum Mode: String { case rendered, source }

    private(set) var entry: FileEntry
    private(set) var mode: Mode = .rendered
    private let modeControl = NSSegmentedControl(
        labels: [String(localized: "Rendered"), String(localized: "Source")], trackingMode: .selectOne, target: nil, action: nil)
    private let card = PreviewCardView()
    private let addressLabel = NSTextField(labelWithString: "")
    private let addressBar = NSView()
    private let content = NSView()
    private let sourceScroll = NSScrollView()
    private let sourceText = NSTextView()
    private let noteLabel = NSTextField(wrappingLabelWithString: "")
    private let message = PreviewMessage.label()

    private var webView: PreviewWebView?
    private var webGuard: HTMLWebGuard?
    private var handler: HTMLSchemeHandler?
    private var pageTask: Task<Void, Never>?
    private var sourceTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?

    /// `waiting` (the selection has not rested yet) → `loading` → `loaded` | `failed` | `tooBig`.
    private var pageState = "waiting"
    private var pageMessage: String?
    /// `idle` (never asked for) → `loading` → `loaded` | `failed`.
    private var sourceState = "idle"
    private var sourceCutNote: String?
    private var sourceLength = 0
    private var loadedVersion: Date?
    private var sourceVersion: Date?
    private var appliedScale: Double = 1
    /// The colour of the page's top-left corner once it is drawn (e2e only: "is this page readable?" without running a script).
    private var pageBackground: String?

    /// How long a selection rests before its web view is made (holding ↓ through a folder of pages makes one, not one per page).
    /// e2e only: `SE_PREVIEW_DELAY_MS` (P1's knob) is added to it, so a test can step on before any page has rested.
    private static let restDelay: Duration = {
        let env = ProcessInfo.processInfo.environment
        let extra = env["SE_E2E"] == "1" ? env["SE_PREVIEW_DELAY_MS"].flatMap { Int($0) }.map { max(0, $0) } ?? 0 : 0
        return .milliseconds(120 + extra)
    }()
    private static let gate = LIFOGate(limit: 2)

    init(entry: FileEntry) {
        self.entry = entry
        super.init(nibName: nil, bundle: nil)
        HTMLPreviewStats.shared.liveRenderers += 1
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// The pane lets go of a renderer the moment the selection moves on: the page stops loading, the reads end, the web view goes.
    isolated deinit {
        pageTask?.cancel()
        sourceTask?.cancel()
        probeTask?.cancel()
        dropWebView()
        HTMLPreviewStats.shared.liveRenderers -= 1
    }

    // MARK: view

    override func loadView() {
        let root = NSView()
        root.setAccessibilityIdentifier("preview.html")
        root.setAccessibilityElement(false)
        view = root

        modeControl.segmentStyle = .automatic
        modeControl.controlSize = .small
        modeControl.selectedSegment = 0
        modeControl.target = self
        modeControl.action = #selector(modePicked)
        modeControl.setAccessibilityIdentifier("preview.html.mode")
        modeControl.setAccessibilityLabel(String(localized: "HTML preview mode"))
        modeControl.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(modeControl)

        card.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(card)

        // the address of the file, for reading only: where a browser would show its URL
        addressLabel.stringValue = HTMLPreview.addressLine(for: entry.url)
        addressLabel.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize - 1, weight: .regular)
        addressLabel.textColor = .secondaryLabelColor
        addressLabel.lineBreakMode = .byTruncatingMiddle
        addressLabel.toolTip = addressLabel.stringValue
        addressLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        addressLabel.setAccessibilityIdentifier("preview.html.address")
        addressLabel.setAccessibilityLabel(String(localized: "Address"))
        addressLabel.translatesAutoresizingMaskIntoConstraints = false
        addressBar.translatesAutoresizingMaskIntoConstraints = false
        addressBar.addSubview(addressLabel)
        let rule = NSBox()
        rule.boxType = .separator
        rule.translatesAutoresizingMaskIntoConstraints = false
        addressBar.addSubview(rule)
        card.addSubview(addressBar)

        content.translatesAutoresizingMaskIntoConstraints = false
        card.addSubview(content)

        // the source: plain text in the system's monospaced font, selectable, wrapped to the pane
        sourceText.isEditable = false
        sourceText.isSelectable = true
        sourceText.isRichText = false
        sourceText.usesFindBar = true
        sourceText.isIncrementalSearchingEnabled = true
        sourceText.font = .monospacedSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        sourceText.textColor = .labelColor
        sourceText.drawsBackground = false
        sourceText.textContainerInset = NSSize(width: 6, height: 6)
        sourceText.isVerticallyResizable = true
        sourceText.isHorizontallyResizable = false
        sourceText.autoresizingMask = [.width]
        sourceText.textContainer?.widthTracksTextView = true
        sourceText.isAutomaticLinkDetectionEnabled = false
        sourceText.isAutomaticDataDetectionEnabled = false
        sourceText.setAccessibilityIdentifier("preview.html.source")
        sourceText.setAccessibilityLabel(String(localized: "Source of “\(entry.name)”"))
        sourceScroll.documentView = sourceText
        sourceScroll.hasVerticalScroller = true
        sourceScroll.hasHorizontalScroller = false
        sourceScroll.autohidesScrollers = true
        sourceScroll.drawsBackground = false
        sourceScroll.borderType = .noBorder
        sourceScroll.isHidden = true
        sourceScroll.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(sourceScroll)

        noteLabel.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        noteLabel.textColor = .tertiaryLabelColor
        noteLabel.alignment = .center
        noteLabel.setAccessibilityIdentifier("preview.html.note")
        noteLabel.translatesAutoresizingMaskIntoConstraints = false
        noteLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        root.addSubview(noteLabel)

        message.isHidden = true
        PreviewMessage.center(message, in: content)
        // a text field is seen through its cell by the accessibility tree: the identifier goes on both
        for label in [addressLabel, noteLabel, message] { label.cell?.setAccessibilityIdentifier(label.accessibilityIdentifier()) }

        NSLayoutConstraint.activate([
            modeControl.topAnchor.constraint(equalTo: root.topAnchor),
            modeControl.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            modeControl.leadingAnchor.constraint(greaterThanOrEqualTo: root.leadingAnchor),
            modeControl.trailingAnchor.constraint(lessThanOrEqualTo: root.trailingAnchor),

            card.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 8),
            card.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: root.trailingAnchor),

            addressBar.topAnchor.constraint(equalTo: card.topAnchor),
            addressBar.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            addressBar.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            addressBar.heightAnchor.constraint(equalToConstant: 22),
            addressLabel.leadingAnchor.constraint(equalTo: addressBar.leadingAnchor, constant: 8),
            addressLabel.trailingAnchor.constraint(equalTo: addressBar.trailingAnchor, constant: -8),
            addressLabel.centerYAnchor.constraint(equalTo: addressBar.centerYAnchor),
            rule.leadingAnchor.constraint(equalTo: addressBar.leadingAnchor),
            rule.trailingAnchor.constraint(equalTo: addressBar.trailingAnchor),
            rule.bottomAnchor.constraint(equalTo: addressBar.bottomAnchor),

            content.topAnchor.constraint(equalTo: addressBar.bottomAnchor),
            content.leadingAnchor.constraint(equalTo: card.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: card.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: card.bottomAnchor),
            sourceScroll.topAnchor.constraint(equalTo: content.topAnchor),
            sourceScroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            sourceScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            sourceScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),

            noteLabel.topAnchor.constraint(equalTo: card.bottomAnchor, constant: 6),
            noteLabel.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            noteLabel.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            noteLabel.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        refreshChrome()
        loadPage()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        applyPageScale()
    }

    /// The page is laid out up to 1280 px wide and zoomed to the box it has (`HTMLPreview.layout`): the pane's width is never the page's.
    private func applyPageScale() {
        guard let webView, content.bounds.width > 1 else { return }
        let layout = HTMLPreview.layout(boxWidth: Double(content.bounds.width))
        guard abs(layout.scale - appliedScale) > 0.001 || abs(Double(webView.pageZoom) - layout.scale) > 0.001 else { return }
        appliedScale = layout.scale
        webView.pageZoom = CGFloat(layout.scale)
    }

    // MARK: the mode

    /// The switch runs the command (`preview.html.rendered` / `preview.html.source`), which calls `setMode`.
    @objc private func modePicked() {
        let wanted: Mode = modeControl.selectedSegment == 1 ? .source : .rendered
        let context = (view.window?.windowController as? BrowserWindowController)?.context.commandContext()
        if !CommandDispatcher.shared.run(commandID: "preview.html.\(wanted.rawValue)", in: context) { setMode(wanted) }
    }

    func setMode(_ new: Mode) {
        guard new != mode || modeControl.selectedSegment != (new == .source ? 1 : 0) else { return }
        mode = new
        if new == .source, sourceState == "idle" || sourceVersion != entry.modified { loadSource() }
        refreshChrome()
    }

    /// Show what the mode and the two loads say: the web view or the source, a message in their place, the note under the card.
    private func refreshChrome() {
        guard isViewLoaded else { return }
        modeControl.selectedSegment = mode == .source ? 1 : 0
        let text: String?
        switch mode {
        case .rendered:
            text = pageMessage
            webView?.isHidden = pageMessage != nil
            sourceScroll.isHidden = true
            card.fill = nil
            noteLabel.stringValue = HTMLPreview.renderedNote
        case .source:
            text = sourceState == "failed" ? String(localized: "This file can’t be read.") : nil
            webView?.isHidden = true
            sourceScroll.isHidden = sourceState != "loaded"
            card.fill = .textBackgroundColor
            noteLabel.stringValue = sourceCutNote ?? ""
        }
        message.stringValue = text ?? ""
        message.isHidden = text == nil
        noteLabel.isHidden = noteLabel.stringValue.isEmpty
    }

    // MARK: the rendered page

    private func loadPage() {
        pageTask?.cancel()
        probeTask?.cancel()
        pageBackground = nil
        loadedVersion = entry.modified
        if let size = entry.size, size > HTMLPreview.documentLimit {
            // a page of many megabytes would stall the pane: say so; its source (the first megabyte) is one click away
            dropWebView()
            pageState = "tooBig"
            pageMessage = String(localized: "This page is too big to preview here (\(Formatting.formatSize(size))). Open it in a browser, or look at its source.")
            refreshChrome()
            return
        }
        pageMessage = nil
        if webView == nil { pageState = "waiting" }
        refreshChrome()
        let file = entry.url
        let version = Int((entry.modified?.timeIntervalSince1970 ?? 0).rounded())
        let rested = webView != nil  // an edited page is drawn again at once: only a new selection waits
        pageTask = Task { [weak self] in
            if !rested { try? await Task.sleep(for: Self.restDelay) }
            guard !Task.isCancelled else { return }
            let rules = await HTMLRuleList.shared.get()
            let resolver = await Self.resolver(for: file)
            guard !Task.isCancelled, let self else { return }
            guard let resolver else {
                fail(String(localized: "This file can’t be read."))
                return
            }
            // the rule list is the one wall that stops a `preconnect` hint: without it (WebKit could not compile it) no page is drawn
            guard rules != nil || !HTMLPreviewWalls.rules else {
                fail(String(localized: "This page can’t be previewed here. Look at its source instead."))
                return
            }
            start(file: file, version: version, resolver: resolver, rules: rules)
        }
    }

    /// `realpath` asks the disk: off the main thread.
    @concurrent private static func resolver(for file: URL) async -> HTMLResourceResolver? { HTMLResourceResolver(document: file) }

    private func start(file: URL, version: Int, resolver: HTMLResourceResolver, rules: WKContentRuleList?) {
        if webView == nil || handler?.resolver != resolver { makeWebView(resolver: resolver, rules: rules) }
        guard let webView, let webGuard else { return }
        pageState = "loading"
        let address = HTMLPreview.documentURL(for: file, version: version)
        webGuard.expecting = address
        webView.load(URLRequest(url: address, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData))
        refreshChrome()
    }

    private func makeWebView(resolver: HTMLResourceResolver, rules: WKContentRuleList?) {
        dropWebView()
        let handler = HTMLSchemeHandler(resolver: resolver, sendsPolicy: HTMLPreviewWalls.policy)
        handler.onAnswer = { [weak self] served in self?.answered(served) }
        let webGuard = HTMLWebGuard()
        webGuard.onFinish = { [weak self] in self?.finished() }
        webGuard.onFail = { [weak self] in self?.fail(String(localized: "This page can’t be shown.")) }

        let configuration = WKWebViewConfiguration()
        let store = WKWebsiteDataStore.nonPersistent()  // no cookies, cache or storage on disk — and none shared with anything
        if HTMLPreviewWalls.proxy { store.proxyConfigurations = HTMLBlackHole.proxyConfigurations() }
        configuration.websiteDataStore = store
        configuration.defaultWebpagePreferences.allowsContentJavaScript = false
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isFraudulentWebsiteWarningEnabled = false  // nothing is ever asked about a page
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.suppressesIncrementalRendering = false
        configuration.upgradeKnownHostsToHTTPS = false
        configuration.setURLSchemeHandler(handler, forURLScheme: HTMLPreview.scheme)
        if let rules, HTMLPreviewWalls.rules { configuration.userContentController.add(rules) }

        let webView = PreviewWebView(frame: content.bounds, configuration: configuration)
        webView.takesInput = !HTMLPreviewWalls.input
        webView.navigationDelegate = webGuard
        webView.uiDelegate = webGuard
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = false
        webView.allowsLinkPreview = false
        webView.setAccessibilityIdentifier("preview.html.page")
        webView.setAccessibilityLabel(String(localized: "Rendered preview of “\(entry.name)”"))
        webView.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(webView, positioned: .below, relativeTo: message)
        NSLayoutConstraint.activate([
            webView.topAnchor.constraint(equalTo: content.topAnchor),
            webView.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            webView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
        ])
        self.webView = webView
        self.webGuard = webGuard
        self.handler = handler
        hadRules = rules != nil && HTMLPreviewWalls.rules
        appliedScale = 1
        HTMLPreviewStats.shared.liveWebViews += 1
        HTMLPreviewStats.shared.webViewsMade += 1
        applyPageScale()
    }

    private var hadRules = false

    private func dropWebView() {
        guard let webView else { return }
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        handler?.cancelAll()
        self.webView = nil
        webGuard = nil
        handler = nil
        HTMLPreviewStats.shared.liveWebViews -= 1
    }

    /// The scheme handler answered: when the page itself could not be read there is nothing to draw.
    private func answered(_ served: HTMLSchemeHandler.Served) {
        guard let handler, served.path == handler.resolver.documentPath || served.reason == "malformed" else { return }
        if served.status != 200, pageState == "loading" { fail(String(localized: "This file can’t be read.")) }
    }

    private func finished() {
        guard pageState == "loading" else { return }
        pageState = "loaded"
        applyPageScale()
        refreshChrome()
        probeBackground()
    }

    private func fail(_ text: String) {
        pageState = "failed"
        pageMessage = text
        refreshChrome()
    }

    /// e2e only: the colour of the drawn page's top-left corner, so a test can tell "black on white" from "black on nothing".
    private func probeBackground() {
        guard AppServices.shared.environment.isE2E, let webView else { return }
        probeTask?.cancel()
        probeTask = Task { [weak self, weak webView] in
            for _ in 0..<20 {
                guard !Task.isCancelled, let webView else { return }
                let configuration = WKSnapshotConfiguration()
                configuration.rect = CGRect(x: 1, y: 1, width: 6, height: 6)
                if let image = try? await webView.takeSnapshot(configuration: configuration), let color = Self.averageColor(of: image) {
                    self?.pageBackground = color
                    return
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
        }
    }

    private static func averageColor(of image: NSImage) -> String? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var pixel = [UInt8](repeating: 0, count: 4)
        guard
            let context = CGContext(
                data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard pixel[3] > 0 else { return nil }
        return String(format: "#%02x%02x%02x", pixel[0], pixel[1], pixel[2])
    }

    // MARK: the source

    private func loadSource() {
        sourceTask?.cancel()
        sourceState = "loading"
        sourceVersion = entry.modified
        HTMLPreviewStats.shared.sourceReads += 1
        let file = entry.url
        sourceTask = Task { [weak self] in
            let read = await Self.readSource(file)
            guard !Task.isCancelled, let self else { return }
            if let read {
                sourceText.string = read.text
                sourceLength = (read.text as NSString).length
                sourceCutNote = HTMLPreview.cutNote(shown: HTMLPreview.sourceLimit, of: read.total)
                sourceState = "loaded"
            } else {
                sourceText.string = ""
                sourceLength = 0
                sourceCutNote = nil
                sourceState = "failed"
            }
            refreshChrome()
        }
    }

    private struct Source: Sendable { var text: String; var total: Int64 }

    private static func readSource(_ file: URL) async -> Source? {
        do { try await gate.acquire() } catch { return nil }
        let source = await readSourceBlocking(file)
        await gate.release()
        return source
    }

    /// The first megabyte, never the whole file (a 2 GB page costs 1 MB).
    @concurrent private static func readSourceBlocking(_ file: URL) async -> Source? {
        guard !Task.isCancelled, let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        var info = stat()
        guard fstat(handle.fileDescriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let total = Int64(info.st_size)
        guard let data = try? handle.read(upToCount: HTMLPreview.sourceLimit) else { return nil }
        return Source(text: HTMLPreview.decodeSource(data, wasCut: total > Int64(data.count)), total: total)
    }

    // MARK: PreviewRendering

    /// The same file changed on disk: draw it again (the web view and the mode stay).
    func update(entry new: FileEntry) -> Bool {
        guard new.url == entry.url else { return false }
        let changed = new.modified != entry.modified || new.size != entry.size
        entry = new
        guard changed, isViewLoaded else { return true }
        loadPage()
        if mode == .source { loadSource() }
        return true
    }

    var testState: [String: Any] {
        guard isViewLoaded else { return ["state": "waiting", "mode": mode.rawValue] }
        var result: [String: Any] = [
            "mode": mode.rawValue, "state": pageState, "sourceState": sourceState,
            "message": message.isHidden ? "" : message.stringValue,
            "note": noteLabel.isHidden ? "" : noteLabel.stringValue,
            "address": addressLabel.stringValue,
            "hasWebView": webView != nil,
            "sourceLength": sourceLength,
            "source": String(sourceText.string.prefix(400)),
            "sourceShown": !sourceScroll.isHidden,
            "pageShown": webView.map { !$0.isHidden } ?? false,
            "pageBackground": pageBackground as Any? ?? NSNull(),
        ]
        if let webView, let webGuard, let handler {
            let configuration = webView.configuration
            result["title"] = webView.title ?? ""
            result["scale"] = Double(webView.pageZoom)
            result["boxWidth"] = Double(content.bounds.width)
            result["javaScript"] = configuration.defaultWebpagePreferences.allowsContentJavaScript
            result["persistentStore"] = configuration.websiteDataStore.isPersistent
            result["ruleList"] = hadRules
            result["policy"] = HTMLPreviewWalls.policy
            result["proxied"] = !configuration.websiteDataStore.proxyConfigurations.isEmpty
            result["allowed"] = webGuard.allowed
            result["blocked"] = webGuard.blocked.map { ["url": $0.url, "reason": $0.reason] }
            result["popupsBlocked"] = webGuard.popupsBlocked
            result["served"] = handler.served.map { ["path": $0.path, "status": $0.status, "reason": $0.reason as Any? ?? NSNull()] as [String: Any] }
            result["url"] = webView.url?.absoluteString ?? ""
        }
        return result
    }
}
