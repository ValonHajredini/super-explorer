import AppKit
import Observation
import SuperExplorerCore
import SwiftUI

/// ⌥⌘I, Finder's Show Inspector: one floating panel that always shows the selection of the browser window you are working in
/// (nothing selected: that window's folder) and follows it as you click around. It is the same view as a Get Info window over the
/// same model, retargeted.
final class GetInfoInspector: NSObject, NSWindowDelegate {
    static let shared = GetInfoInspector()

    private(set) var panel: GetInfoInspectorPanel?
    let model = GetInfoModel()
    private var loop: ObservationLoop?
    /// Weak: a browser window that closes is not kept alive by the Inspector that followed it.
    private weak var followed: BrowserModel?
    private var observers: [NSObjectProtocol] = []

    var isShown: Bool { panel?.isVisible == true }

    // MARK: show / hide

    func toggle() {
        isShown ? hide() : show()
    }

    func show() {
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.orderFront(nil)
        observeFocus()
        follow(AppServices.shared.windows.focused?.context.model)
    }

    func hide() {
        panel?.orderOut(nil)
        stopFollowing()
        model.setTargets([])
    }

    private func makePanel() -> GetInfoInspectorPanel {
        let panel = GetInfoInspectorPanel(
            contentRect: NSRect(x: 0, y: 0, width: GetInfoMetrics.width, height: 560),
            styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = String(localized: "Info")
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = !AppServices.shared.environment.isE2E
        panel.isReleasedWhenClosed = false
        panel.isRestorable = false
        panel.identifier = NSUserInterfaceItemIdentifier("get-info-inspector")
        let host = NSHostingView(rootView: GetInfoView(model: model))
        host.sizingOptions = []
        panel.contentView = host
        panel.contentMinSize = NSSize(width: GetInfoMetrics.width, height: 220)
        panel.contentMaxSize = NSSize(width: GetInfoMetrics.width, height: 4000)
        panel.setContentSize(NSSize(width: GetInfoMetrics.width, height: 560))
        panel.delegate = self
        model.window = panel
        model.onTitleChange = { [weak panel] title in panel?.title = title }
        // an item that went away leaves the panel showing the selection again, not an empty window
        model.onGone = { [weak self] in self?.refollow() }
        // right of the browser window it follows, as Finder opens it beside the Finder window
        if let frame = AppServices.shared.windows.focused?.window?.frame {
            panel.setFrameTopLeftPoint(NSPoint(x: frame.maxX + 12, y: frame.maxY))
        } else {
            panel.center()
        }
        return panel
    }

    func windowWillClose(_ notification: Notification) {
        stopFollowing()
        model.setTargets([])
    }

    // MARK: following

    private func observeFocus() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification] {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    // a turn later: the window's own delegate has noted by then which browser window is the one in front
                    Task { @MainActor [weak self] in self?.follow(AppServices.shared.windows.focused?.context.model) }
                })
        }
    }

    private func stopFollowing() {
        loop?.cancel()
        loop = nil
        followed = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }

    func refollow() { follow(followed ?? AppServices.shared.windows.focused?.context.model) }

    /// Shows what `browser`'s active pane has selected, now and whenever that changes.
    func follow(_ browser: BrowserModel?) {
        guard let browser else { return }
        if followed !== browser {
            loop?.cancel()
            followed = browser
            loop = ObservationLoop { [weak self, weak browser] in
                guard let self, let browser else { return }
                // only the pane's selection and folder are read here; the retarget happens next turn, outside the tracking, so the
                // loop is not woken by everything the model itself changes
                let targets = Self.targets(of: browser)
                Task { @MainActor [weak self] in self?.model.setTargets(targets) }
            }
        } else {
            model.setTargets(Self.targets(of: browser))
        }
    }

    /// What the Inspector shows for a window: its selection, else its folder.
    static func targets(of browser: BrowserModel) -> [URL] {
        let pane = browser.activePane
        return pane.selection.isEmpty ? [pane.path] : pane.selection
    }
}
