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
    /// The process of the last page that was let go (the test asks the system whether it is gone).
    var lastEndedProcess: pid_t = 0
}

/// **e2e only** (`SE_E2E=1`; an installed app drops every `SE_*` variable): `SE_HTML_WALLS_OFF=csp,rules,proxy,input,lockdown` takes the
/// named walls of the HTML preview away, so a test can prove that each of the others holds alone — and that the test itself can tell a
/// page that reached the network from one that did not. The scheme handler and the navigation delegate can never be switched off.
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
    static var lockdown: Bool { !off.contains("lockdown") }
}

/// The HTML renderer of the preview pane: the page drawn by a locked-down `WKWebView` — **its scripts run and nothing is fetched** —
/// with a Rendered / Source switch over it, the file's address in a small bar and, under it, the note that says what a page cannot do
/// here. Source is the text preview's own view (P2): colours, line numbers, Find.
///
/// The walls (Core `HTMLPreview` holds the decisions, unit-tested):
/// 1. **One place to load from**: the page is served by `HTMLSchemeHandler` under `se-preview://local/<path>`, which reads only the
///    page and the pictures, style sheets, scripts and fonts of **its own folder** (real paths, so no `..` and no link leads out).
/// 2. **A Content-Security-Policy on every answer**: inline and own-folder scripts only, no `fetch` / XHR / WebSocket / beacon, no
///    frame, worker, form or media — and `sandbox allow-scripts`, an origin of its own with no storage, pop-ups, dialogs or downloads.
/// 3. **A content rule list** that blocks every `http(s)`, `ws(s)`, `ftp` and `file` load, whatever asks for it.
/// 4. **A proxy nothing answers on** (`HTMLBlackHole`): what gets past the rest still has nowhere to go.
/// 5. **The navigation delegate** (`HTMLWebGuard`): the one main-frame load of the page is allowed; a link, a frame, a redirect, a
///    refresh, a pop-up, another app's scheme — cancelled and counted.
/// 6. **Nothing that goes around those** (`HTMLLockdown`, `HTMLPreview.guardScript`): no WebRTC, speculative connections, sound or
///    permissions; and the page's process is ended when the pane lets go of it, so a script that loops stops there.
/// 7. **Nothing kept, nothing touched**: a non-persistent data store, no bridge into the app, no click or key reaches the page.
///
/// A page is laid out up to 1280 px wide and scaled to the pane (never below 60 %, Hap's Q2.9), so a small page reads at a sensible
/// size and the pane's width is never the page's. The web view follows the system's appearance: a page that knows dark mode
/// (`color-scheme`, `prefers-color-scheme`) is dark, any other is drawn on WebKit's own white canvas — black on white, readable on a
/// dark pane, as in Safari. The web view is made only once the selection has rested for a moment, and goes with the renderer.
final class HTMLPreviewViewController: NSViewController, PreviewRendering, PreviewTextHosting {
    enum Mode: String { case rendered, source }

    private(set) var entry: FileEntry
    private(set) var mode: Mode = .rendered
    private let modeControl = NSSegmentedControl(
        labels: [String(localized: "Rendered"), String(localized: "Source")], trackingMode: .selectOne, target: nil, action: nil)
    private let card = PreviewCardView()
    private let addressLabel = NSTextField(labelWithString: "")
    private let addressBar = NSView()
    private let content = NSView()
    private let noteLabel = NSTextField(wrappingLabelWithString: "")
    private let message = PreviewMessage.label()

    private var webView: PreviewWebView?
    private var webGuard: HTMLWebGuard?
    private var handler: HTMLSchemeHandler?
    /// The source view, made the first time Source is asked for.
    private(set) var sourceController: TextPreviewViewController?
    private var pageTask: Task<Void, Never>?
    private var probeTask: Task<Void, Never>?

    /// `waiting` (the selection has not rested yet) → `loading` → `loaded` | `failed` | `tooBig`.
    private var pageState = "waiting"
    private var pageMessage: String?
    private var appliedScale: Double = 1
    /// Set when the page was rewritten to be drawable at all (`HTMLStage`).
    private var staged: HTMLStage.Info?
    /// The loaded page is one flat colour.
    private var drewNothing = false
    private var blankTask: Task<Void, Never>?
    /// The colour of the page's top-left corner once it is drawn (e2e only: "is this page readable?" without running a script).
    private var pageBackground: String?

    /// How long a selection rests before its web view is made (holding ↓ through a folder of pages makes one, not one per page).
    /// e2e only: `SE_PREVIEW_DELAY_MS` (P1's knob) is added to it, so a test can step on before any page has rested.
    private static let restDelay: Duration = {
        let env = ProcessInfo.processInfo.environment
        let extra = env["SE_E2E"] == "1" ? env["SE_PREVIEW_DELAY_MS"].flatMap { Int($0) }.map { max(0, $0) } ?? 0 : 0
        return .milliseconds(120 + extra)
    }()
    var shownText: TextPreviewViewController? { mode == .source ? sourceController : nil }

    init(entry: FileEntry) {
        self.entry = entry
        super.init(nibName: nil, bundle: nil)
        HTMLPreviewStats.shared.liveRenderers += 1
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not used") }

    /// The pane lets go of a renderer the moment the selection moves on: the page stops loading, the reads end, the web view goes.
    isolated deinit {
        pageTask?.cancel()
        probeTask?.cancel()
        blankTask?.cancel()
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
        // a page with a canvas scales itself (`HTMLStage`): it is laid out at the box's own size
        let layout =
            staged?.width != nil
            ? HTMLPreview.Layout(width: Double(content.bounds.width), scale: 1) : HTMLPreview.layout(boxWidth: Double(content.bounds.width))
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
        if new == .source { showSource() } else { hideSource() }
        refreshChrome()
    }

    /// Source is the text preview's view (P2), under the switch in place of the page's card: the same colours, line numbers, limits
    /// and Find as for any other code file.
    private func showSource() {
        if let sourceController {
            sourceController.view.isHidden = false
            return
        }
        let source = TextPreviewViewController(entry: entry)
        HTMLPreviewStats.shared.sourceReads += 1
        sourceController = source
        addChild(source)
        source.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(source.view)
        NSLayoutConstraint.activate([
            source.view.topAnchor.constraint(equalTo: modeControl.bottomAnchor, constant: 8),
            source.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            source.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            source.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
    }

    private func hideSource() {
        guard let source = sourceController?.view else { return }
        // what is about to be hidden may have the keyboard (the text being read, its find field)
        if let context = (view.window?.windowController as? BrowserWindowController)?.context {
            PreviewPanes.pane(for: context)?.giveUpKeyboard(of: source)
        }
        source.isHidden = true
    }

    /// Show what the mode and the page's load say: the page or a message in its place, with the note under the card — or the source.
    private func refreshChrome() {
        guard isViewLoaded else { return }
        modeControl.selectedSegment = mode == .source ? 1 : 0
        card.isHidden = mode == .source
        webView?.isHidden = mode == .source || pageMessage != nil
        noteLabel.stringValue =
            drewNothing
            ? HTMLPreview.blankNote
            : staged.map { $0.isScene ? HTMLPreview.sceneNote : HTMLPreview.stagedNote } ?? HTMLPreview.renderedNote
        noteLabel.isHidden = mode == .source
        message.stringValue = pageMessage ?? ""
        message.isHidden = pageMessage == nil
    }

    // MARK: the rendered page

    private func loadPage() {
        pageTask?.cancel()
        probeTask?.cancel()
        blankTask?.cancel()
        pageBackground = nil
        staged = nil
        drewNothing = false
        if let size = entry.size, size > HTMLPreview.documentLimit {
            // a page of many megabytes would stall the pane: say so; its source (the first megabyte) is one click away
            dropWebView()
            pageState = "tooBig"
            pageMessage = Self.tooBigMessage(size)
            refreshChrome()
            return
        }
        pageMessage = nil
        let rested = webView != nil  // an edited page is drawn again at once: only a new selection waits
        // and in a new process: one whose script loops would never take the new load
        dropWebView()
        if !rested { pageState = "waiting" }
        refreshChrome()
        let file = entry.url
        let version = Int((entry.modified?.timeIntervalSince1970 ?? 0).rounded())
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

    private static func tooBigMessage(_ size: Int64) -> String {
        String(localized: "This page is too big to preview here (\(Formatting.formatSize(size))). Open it in a browser, or look at its source.")
    }

    /// `realpath` asks the disk: off the main thread.
    @concurrent private static func resolver(for file: URL) async -> HTMLResourceResolver? { HTMLResourceResolver(document: file) }

    private func start(file: URL, version: Int, resolver: HTMLResourceResolver, rules: WKContentRuleList?) {
        makeWebView(resolver: resolver, rules: rules)
        guard let webView, let webGuard else { return }
        pageState = "loading"
        let address = HTMLPreview.documentURL(for: file, version: version)
        webGuard.expecting = address
        requestedPath = HTMLPreview.path(of: address)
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
        configuration.defaultWebpagePreferences.allowsContentJavaScript = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.preferences.isFraudulentWebsiteWarningEnabled = false  // nothing is ever asked about a page
        configuration.preferences.isElementFullscreenEnabled = false
        configuration.mediaTypesRequiringUserActionForPlayback = .all
        configuration.allowsAirPlayForMediaPlayback = false
        configuration.suppressesIncrementalRendering = false
        configuration.upgradeKnownHostsToHTTPS = false
        configuration.setURLSchemeHandler(handler, forURLScheme: HTMLPreview.scheme)
        if let rules, HTMLPreviewWalls.rules { configuration.userContentController.add(rules) }
        if HTMLPreviewWalls.lockdown { HTMLLockdown.apply(to: configuration) }

        let webView = PreviewWebView(frame: content.bounds, configuration: configuration)
        webView.takesInput = !HTMLPreviewWalls.input
        HTMLLockdown.mute(webView)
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
    /// The path of the page's own request, as the scheme handler reports it.
    private var requestedPath: String?

    private func dropWebView() {
        guard let webView else { return }
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        handler?.cancelAll()
        HTMLPreviewStats.shared.lastEndedProcess = HTMLLockdown.processIdentifier(of: webView)
        HTMLLockdown.end(webView)
        webView.removeFromSuperview()
        self.webView = nil
        webGuard = nil
        handler = nil
        HTMLPreviewStats.shared.liveWebViews -= 1
    }

    /// The scheme handler answered: when the page itself could not be read there is nothing to draw. Only the answer for the page
    /// counts — matched by the path that was asked for, which is not the real path for a link (or under `/tmp`) — never one of its
    /// pictures or style sheets: a refused one (`//host/logo.png` is such a request) leaves the page as it is.
    private func answered(_ served: HTMLSchemeHandler.Served) {
        guard pageState == "loading", served.path == requestedPath else { return }
        if served.status == 200 {
            guard let info = served.staged else { return }
            staged = info
            applyPageScale()
            refreshChrome()
            return
        }
        if served.reason == HTMLResourceResolver.Refusal.tooBig.rawValue {
            var info = stat()
            _ = stat(entry.url.path, &info)  // the file behind a link: `entry.size` is the link's own
            fail(Self.tooBigMessage(Int64(info.st_size)))
        } else {
            fail(String(localized: "This file can’t be read."))
        }
    }

    private func finished() {
        guard pageState == "loading" else { return }
        pageState = "loaded"
        applyPageScale()
        refreshChrome()
        probeBackground()
        lookForBlankPage()
    }

    /// A page that is filled from the internet or by another program loads fine and shows one flat colour: say why instead of
    /// leaving an empty box. Looked at after its scripts had a moment to draw.
    private func lookForBlankPage() {
        blankTask?.cancel()
        blankTask = Task { [weak self] in
            // a 3D scene is compiled and built first: a page that is still empty is looked at again before the note stays
            for wait in [1500, 3000, 4500] {
                try? await Task.sleep(for: .milliseconds(wait))
                guard !Task.isCancelled, let webView = self?.webView else { return }
                let configuration = WKSnapshotConfiguration()
                configuration.snapshotWidth = 320
                guard let image = try? await webView.takeSnapshot(configuration: configuration), !Task.isCancelled, let self else { return }
                drewNothing = Self.isFlat(image)
                refreshChrome()
                if !drewNothing { return }
            }
        }
    }

    private static func isFlat(_ image: NSImage) -> Bool {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil), cg.width > 0, cg.height > 0 else { return false }
        var pixels = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        guard
            let context = CGContext(
                data: &pixels, width: cg.width, height: cg.height, bitsPerComponent: 8, bytesPerRow: cg.width * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return false }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return stride(from: 0, to: pixels.count, by: 4).allSatisfy { i in
            (0..<3).allSatisfy { abs(Int(pixels[i + $0]) - Int(pixels[$0])) <= 8 }
        }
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

    // MARK: PreviewRendering

    /// The same file changed on disk: draw it again (the web view and the mode stay).
    func update(entry new: FileEntry) -> Bool {
        guard new.url == entry.url else { return false }
        let changed = new.modified != entry.modified || new.size != entry.size
        entry = new
        _ = sourceController?.update(entry: new)
        guard changed, isViewLoaded else { return true }
        loadPage()
        return true
    }

    var testState: [String: Any] {
        guard isViewLoaded else { return ["state": "waiting", "mode": mode.rawValue] }
        let text = sourceController?.testState
        let textState = text?["state"] as? String
        let sourceState = textState.map { $0 == "ready" || $0 == "empty" ? "loaded" : $0 == "loading" ? $0 : "failed" } ?? "idle"
        var result: [String: Any] = [
            "mode": mode.rawValue, "state": pageState, "sourceState": sourceState,
            "message": mode == .source ? text?["message"] as? String ?? "" : message.isHidden ? "" : message.stringValue,
            "note": mode == .source ? text?["note"] as? String ?? "" : noteLabel.stringValue,
            "address": addressLabel.stringValue,
            "hasWebView": webView != nil,
            "sourceLength": text?["length"] as? Int ?? 0,
            "source": String((text?["string"] as? String ?? "").prefix(400)),
            "sourceShown": sourceController.map { !$0.view.isHidden && textState == "ready" } ?? false,
            "pageShown": mode == .rendered && webView.map { !$0.isHidden } ?? false,
            "pageBackground": pageBackground as Any? ?? NSNull(),
            "staged": staged != nil,
            "blank": drewNothing,
        ]
        if mode == .source, let text { result["sourceView"] = text }
        result["firstResponder"] = view.window?.firstResponder.map { String(describing: type(of: $0)) } ?? ""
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
            result["processIdentifier"] = Int(HTMLLockdown.processIdentifier(of: webView))
            result["requests"] = handler.requests
            result["served"] = handler.served.map { ["path": $0.path, "status": $0.status, "reason": $0.reason as Any? ?? NSNull()] as [String: Any] }
            result["url"] = webView.url?.absoluteString ?? ""
        }
        return result
    }
}
