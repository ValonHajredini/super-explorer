import AppKit
import SuperExplorerCore
import SwiftUI

/// One Get Info window — for one item, or the summary of several. It is its own window (not a browser window and not a tab):
/// `⌘W` closes it (`CloseableAuxiliaryWindow`), it stays when the browser behind goes, and it closes itself when its item is deleted.
final class GetInfoWindowController: NSWindowController, NSWindowDelegate, CloseableAuxiliaryWindow {
    let model: GetInfoModel
    private weak var coordinator: GetInfoCoordinator?
    private(set) var isClosed = false

    init(urls: [URL], coordinator: GetInfoCoordinator) {
        model = GetInfoModel()
        self.coordinator = coordinator
        let window = GetInfoWindow(
            contentRect: NSRect(x: 0, y: 0, width: GetInfoMetrics.width, height: 560),
            styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        window.isRestorable = false
        window.setFrameAutosaveName("")
        window.collectionBehavior.insert(.fullScreenNone)
        window.identifier = NSUserInterfaceItemIdentifier("get-info-window")
        // the hosting VIEW, not a hosting controller: a controller negotiates the window's size with its content and puts a
        // frame we set ourselves back (the window follows the content in `fit`)
        let host = NSHostingView(rootView: GetInfoView(model: model))
        host.sizingOptions = []
        window.contentView = host
        // Finder's Get Info window is as wide as its content and only as tall as you pull it
        window.contentMinSize = NSSize(width: GetInfoMetrics.width, height: 220)
        window.contentMaxSize = NSSize(width: GetInfoMetrics.width, height: 4000)
        window.setContentSize(NSSize(width: GetInfoMetrics.width, height: 560))
        super.init(window: window)
        window.delegate = self
        model.window = window
        model.onTitleChange = { [weak window] title in window?.title = title }
        model.onGone = { [weak self] in self?.close() }
        model.onContentHeight = { [weak self] height in self?.fit(contentHeight: height) }
        model.setTargets(urls)
        window.title = model.title
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// The item(s) this window is about (a rename keeps the window and changes this).
    var targets: [URL] { model.targets }

    /// The window is as tall as its sections (capped by the screen), and follows when one opens or closes — until the person pulls
    /// the window's edge themselves, after which their height stays.
    private var followsContent = true

    private var fitScheduled = false
    private var lastContentHeight: CGFloat = 0

    /// Called as the content's height changes (while SwiftUI is still laying out): the window is resized a turn later, once, and
    /// only when the content really changed — never inside the layout pass, so the two cannot chase each other.
    private func fit(contentHeight: CGFloat) {
        guard followsContent, contentHeight > 40, !isClosed, abs(contentHeight - lastContentHeight) > 1.5, !fitScheduled else { return }
        fitScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.fitScheduled = false
            self.applyFit(self.model.contentHeight)
        }
    }

    private func applyFit(_ contentHeight: CGFloat) {
        guard followsContent, let window, !isClosed, abs(contentHeight - lastContentHeight) > 1.5 else { return }
        lastContentHeight = contentHeight
        let available = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let chrome = window.frame.height - window.contentRect(forFrameRect: window.frame).height
        let height = min(max(contentHeight, 220), available - chrome - 40) + chrome
        var frame = window.frame
        guard abs(frame.height - height) > 0.5 else { return }
        frame.origin.y += frame.height - height  // the top edge stays where it is
        frame.size.height = height
        window.setFrame(frame, display: true, animate: false)
    }

    func windowDidEndLiveResize(_ notification: Notification) { followsContent = false }

    func windowWillClose(_ notification: Notification) {
        guard !isClosed else { return }
        isClosed = true
        model.stop()
        coordinator?.closed(self)
    }
}

/// The window itself: never the main window, so the browser window behind stays the one the menus and commands act on.
final class GetInfoWindow: NSWindow {
    override var canBecomeMain: Bool { false }

    /// ⌘W closes THIS window. AppKit offers a key equivalent to the key window before the menu bar, whose Close Window line acts
    /// on the browser window behind (`tab.close`, which also learns about this window for a click on the menu line).
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if GetInfoCloseKey.matches(event) {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// The Inspector's panel: ⌘W closes it while it is the key window (its name field has the keyboard), like a Get Info window —
/// not the browser tab behind it.
final class GetInfoInspectorPanel: NSPanel, CloseableAuxiliaryWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if GetInfoCloseKey.matches(event) {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// ⌘W, whatever Caps Lock says.
enum GetInfoCloseKey {
    static func matches(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask).subtracting([.capsLock, .numericPad, .function])
        return flags == .command && event.charactersIgnoringModifiers?.lowercased() == "w"
    }
}
