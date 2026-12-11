import AppKit
import QuickLookUI
import SuperExplorerCore

/// The data source and delegate of the system's Quick Look panel while a browser window controls it.
///
/// - **Items** are the active pane's selection, read from the model (`CommandContext.selection`, display order) — so every
///   view that pushes its selection into the model (list, icon grid, columns, search results) works without a line of its own.
///   An `ObservationLoop` keeps the panel in step while it is open: arrow keys that move the selection (one item selected)
///   make the panel follow, clicking another file shows that file, deselecting everything empties the panel.
/// - **Zoom animation**: `sourceFrameOnScreen` / `transitionImage` ask the view the pane shows (`QuickLookSource`, else the
///   same lookup through the pane's view tree).
/// - **Keys**: Space / Esc / ← → (several items) and the rest are the panel's own. The one thing it hands to us is an arrow key
///   it has no use for (↑ ↓, or ← → with a single item): that goes to the file view, which moves the selection.
///
/// One instance for the app: there is one panel, and `QLPreviewPanel` tells us which window controls it.
final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookCoordinator()

    /// The window whose pane the panel previews (the controller the panel last gave control to).
    private(set) weak var controller: BrowserWindowController?
    /// What the panel shows, in order: the active pane's selection.
    private(set) var items: [URL] = []
    private var loop: ObservationLoop?
    private var closeObserver: NSObjectProtocol?

    // MARK: the panel

    /// Is the panel on screen?
    static var isOpen: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    /// Quick Look the active pane's selection, or close the panel when it is open (Space, ⌘Y and the preview pane's button).
    /// With nothing selected and the panel closed there is nothing to show and nothing happens.
    static func toggle(in context: CommandContext) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if isOpen {
            panel.orderOut(nil)
            return
        }
        guard !context.selection.isEmpty, let target = context.window.controller else { return }
        // the panel finds its controller through the key window's responder chain; make sure that window is this one
        // (a command can come from a menu, a button or the driver while another window — or none — is key)
        if let window = target.window, !window.isKeyWindow, !AppServices.shared.environment.isE2E { window.makeKey() }
        panel.makeKeyAndOrderFront(nil)
        if panel.currentController as? BrowserWindowController !== target {
            // no key window in this process (an e2e app is never activated): take control by hand
            shared.take(panel, for: target)
        }
    }

    /// The panel asks the responder chain for a controller and this window answered (`BrowserWindowController+QuickLook`).
    func begin(_ panel: QLPreviewPanel, for controller: BrowserWindowController) { take(panel, for: controller) }

    func end(_ panel: QLPreviewPanel, for controller: BrowserWindowController) {
        guard self.controller === controller else { return }  // another window already took over
        release(panel)
    }

    private func take(_ panel: QLPreviewPanel, for controller: BrowserWindowController) {
        loop?.cancel()
        closeObserver.map(NotificationCenter.default.removeObserver)
        self.controller = controller
        panel.dataSource = self
        panel.delegate = self
        items = []
        loop = ObservationLoop { [weak self] in self?.follow(panel) }
        // the window that holds the panel goes away (⌘W in it, with the panel left open): the panel goes with it, as in Finder
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: controller.window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                panel.orderOut(nil)
                self.release(panel)
            }
        }
    }

    private func release(_ panel: QLPreviewPanel) {
        loop?.cancel()
        loop = nil
        closeObserver.map(NotificationCenter.default.removeObserver)
        closeObserver = nil
        controller = nil
        items = []
        if panel.dataSource === self { panel.dataSource = nil }
        if panel.delegate === self { panel.delegate = nil }
    }

    /// Re-read the selection and, when it changed, tell the panel (keeping the item it shows when that is still selected).
    private func follow(_ panel: QLPreviewPanel) {
        guard let controller else { return }
        // reading the selection here is what re-runs this loop when the user moves it
        let urls = controller.context.commandContext().selection.map(\.url)
        guard urls != items else { return }
        let old = items
        let oldIndex = panel.currentPreviewItemIndex
        items = urls
        panel.reloadData()
        if let index = QuickLookRules.indexAfterReload(old: old, oldIndex: oldIndex, new: urls), index != panel.currentPreviewItemIndex {
            panel.currentPreviewItemIndex = index
        }
    }

    // MARK: QLPreviewPanelDataSource

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { items.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
        items.indices.contains(index) ? items[index] as NSURL : nil
    }

    // MARK: QLPreviewPanelDelegate

    /// Keys the panel did not handle. Only arrows reach us (Space, Esc, ⌘-keys and — with several items — ← / → are the panel's own):
    /// they go to the file view, which moves the selection the way it does without a panel (↑ ↓ in the list, any arrow in the icon
    /// grid, columns in the column view) and the panel follows the selection. That is Finder's behaviour: in the list ← / → do nothing
    /// to the selection, so one selected item is stepped with ↑ / ↓ there, and several selected items with ← / → in the panel.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, event.specialKey.map(Self.arrows.contains) == true,
            let responder = controller?.window?.firstResponder, !(responder is NSText)
        else { return false }
        responder.keyDown(with: event)
        return true
    }

    private static let arrows: Set<NSEvent.SpecialKey> = [.upArrow, .downArrow, .leftArrow, .rightArrow]

    /// Where the item's icon is on screen: the panel opens out of it and closes back into it.
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect {
        guard let url = Self.url(of: item) else { return .zero }
        return sourceFrame(for: url)
    }

    func previewPanel(_ panel: QLPreviewPanel!, transitionImageFor item: (any QLPreviewItem)!, contentRect: UnsafeMutablePointer<NSRect>!) -> Any! {
        guard let url = Self.url(of: item) else { return nil }
        let image = source(for: url).quickLookTransitionImage(for: url) ?? NSWorkspace.shared.icon(forFile: url.path)
        contentRect.pointee = NSRect(origin: .zero, size: image.size)
        return image
    }

    // MARK: the view

    /// The icon's frame in screen coordinates, `.zero` when it is not on screen.
    func sourceFrame(for url: URL) -> NSRect { source(for: url).quickLookFrame(for: url) }

    /// The view that shows `url`: the pane's content when it conforms to `QuickLookSource`, else a stand-in that looks through
    /// the pane's whole view tree for the `entry:` element.
    private func source(for url: URL) -> any QuickLookSource {
        let pane = controller.flatMap { $0.contentViewController?.paneController($0.context.model.activePane.id) }
        if let pane, let source = pane.children.lazy.compactMap({ $0 as? any QuickLookSource }).first { return source }
        return TreeSource(root: pane?.view)
    }

    private final class TreeSource: QuickLookSource {
        weak var root: NSView?
        init(root: NSView?) { self.root = root }
        func quickLookFrame(for url: URL) -> NSRect { root.map { QuickLookLocator.screenFrame(of: url, in: $0) } ?? .zero }
        func quickLookTransitionImage(for url: URL) -> NSImage? { root.flatMap { QuickLookLocator.image(of: url, in: $0) } }
    }

    private static func url(of item: (any QLPreviewItem)?) -> URL? { item?.previewItemURL }
}
