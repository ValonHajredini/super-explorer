import AppKit
import SuperExplorerCore
import WebKit

/// The web view of the HTML preview, locked down: nothing in it loads from the network, opens a window, shows a menu or takes a
/// drop — and **it takes no click and no key**: the page is something to read and scroll, as in Quick Look. A press on a link never
/// reaches WebKit, so nothing is even attempted (WebKit opens a connection to a link's server the moment it is clicked, before
/// anybody is asked whether the navigation may happen — measured; the navigation delegate would still cancel the navigation itself).
/// Scrolling (wheel, trackpad) works; the keyboard stays where it was, in the file list.
final class PreviewWebView: WKWebView {
    /// `true` only in an e2e run that hands clicks through to prove the navigation delegate holds alone (`HTMLPreviewWalls`).
    var takesInput = false

    override var acceptsFirstResponder: Bool { takesInput }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { takesInput }
    override func mouseDown(with event: NSEvent) { if takesInput { super.mouseDown(with: event) } }
    override func mouseUp(with event: NSEvent) { if takesInput { super.mouseUp(with: event) } }
    override func mouseDragged(with event: NSEvent) { if takesInput { super.mouseDragged(with: event) } }
    override func mouseMoved(with event: NSEvent) { if takesInput { super.mouseMoved(with: event) } }
    override func mouseEntered(with event: NSEvent) { if takesInput { super.mouseEntered(with: event) } }
    override func mouseExited(with event: NSEvent) { if takesInput { super.mouseExited(with: event) } }
    override func rightMouseDown(with event: NSEvent) { if takesInput { super.rightMouseDown(with: event) } }
    override func rightMouseUp(with event: NSEvent) { if takesInput { super.rightMouseUp(with: event) } }
    override func rightMouseDragged(with event: NSEvent) { if takesInput { super.rightMouseDragged(with: event) } }
    override func otherMouseDown(with event: NSEvent) { if takesInput { super.otherMouseDown(with: event) } }
    override func otherMouseUp(with event: NSEvent) { if takesInput { super.otherMouseUp(with: event) } }
    override func otherMouseDragged(with event: NSEvent) { if takesInput { super.otherMouseDragged(with: event) } }
    override func pressureChange(with event: NSEvent) { if takesInput { super.pressureChange(with: event) } }
    override func quickLook(with event: NSEvent) {}
    override func keyDown(with event: NSEvent) { if takesInput { super.keyDown(with: event) } else { nextResponder?.keyDown(with: event) } }
    override func keyUp(with event: NSEvent) { if takesInput { super.keyUp(with: event) } else { nextResponder?.keyUp(with: event) } }
    override func performKeyEquivalent(with event: NSEvent) -> Bool { takesInput ? super.performKeyEquivalent(with: event) : false }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) { menu.removeAllItems() }
    override func menu(for event: NSEvent) -> NSMenu? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        unregisterDraggedTypes()
    }
}

/// A page gets the keyboard only by being clicked, and it takes no click. Saying no in the view is not enough: WebKit itself asks the
/// window to make the web view first responder when the page calls `focus()` or has an `autofocus` field (measured; also with
/// scripts off), and `makeFirstResponder` asks nobody's `acceptsFirstResponder`. So the window refuses, before the file list is made
/// to let go.
extension BrowserWindow {
    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        if let page = responder as? PreviewWebView, !page.takesInput { return false }
        // …and so does a column that is only being reloaded while the user is somewhere else (`ColumnBrowser.mayTakeKeyboard`)
        if let view = responder as? NSView, ColumnBrowser.around(view)?.mayTakeKeyboard?() == false { return false }
        return super.makeFirstResponder(responder)
    }
}

/// The navigation and UI delegate of the preview's web view. The one thing it allows is the main-frame load of the page it was asked to
/// show (`HTMLPreview.navigation` decides); a link, a frame, a refresh, a redirect, a pop-up, a download, a login prompt — all
/// refused and counted. A script that asks the user anything (an alert, a question, a file, the camera) is answered "no" at once,
/// and nothing is put on screen.
@MainActor
final class HTMLWebGuard: NSObject, WKNavigationDelegate, WKUIDelegate {
    struct Blocked: Equatable { var url: String; var reason: String }

    /// The page we are about to load; cleared when its load is allowed, so a second main-frame navigation is a refused one.
    var expecting: URL?
    private(set) var allowed = 0
    private(set) var blocked: [Blocked] = []
    private(set) var popupsBlocked = 0
    private(set) var processTerminations = 0
    /// A script can try to leave for ever: this many refusals are remembered, the rest only refused.
    private static let remembered = 200
    var onFinish: (@MainActor () -> Void)?
    var onFail: (@MainActor () -> Void)?

    // MARK: navigation policy

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, preferences: WKWebpagePreferences,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        preferences.allowsContentJavaScript = true
        let url = navigationAction.request.url
        let decision = HTMLPreview.navigation(to: url, isMainFrame: navigationAction.targetFrame?.isMainFrame ?? false, expecting: expecting)
        switch decision {
        case .allow:
            allowed += 1
            expecting = nil
            decisionHandler(.allow, preferences)
        case .block(let reason):
            refuse(url, reason: reason.rawValue)
            decisionHandler(.cancel, preferences)
        }
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor (WKNavigationResponsePolicy) -> Void
    ) {
        // only our own answers are ever shown
        decisionHandler(navigationResponse.response.url?.scheme?.lowercased() == HTMLPreview.scheme ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onFinish?() }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) { onFail?() }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        // a navigation WE cancelled ends here too (NSURLErrorCancelled): the page is still the one that was loaded
        if (error as NSError).code == NSURLErrorCancelled { return }
        onFail?()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        processTerminations += 1
        onFail?()
    }

    func webView(
        _ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        completionHandler(.cancelAuthenticationChallenge, nil)
    }

    // MARK: UI

    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        popupsBlocked += 1
        refuse(navigationAction.request.url, reason: "popup")
        return nil
    }

    private func refuse(_ url: URL?, reason: String) {
        guard blocked.count < Self.remembered else { return }
        blocked.append(Blocked(url: String((url?.absoluteString ?? "(none)").prefix(400)), reason: reason))
    }

    // the sandbox refuses dialogs before these are asked; they are here so that no WebKit can put one up
    func webView(
        _ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor () -> Void
    ) { completionHandler() }

    func webView(
        _ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (Bool) -> Void
    ) { completionHandler(false) }

    func webView(
        _ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (String?) -> Void
    ) { completionHandler(nil) }

    func webView(
        _ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor ([URL]?) -> Void
    ) { completionHandler(nil) }

    func webView(
        _ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
        decisionHandler: @escaping @MainActor (WKPermissionDecision) -> Void
    ) { decisionHandler(.deny) }
}
