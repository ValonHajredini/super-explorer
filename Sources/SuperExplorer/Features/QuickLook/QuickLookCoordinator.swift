import AppKit
import QuickLookUI
import SuperExplorerCore

/// The data source and delegate of the system's Quick Look panel while a browser window controls it.
///
/// - **Items** are the active pane's selection, read from the model (`CommandContext.selection`, display order) — so every
///   view that pushes its selection into the model (list, icon grid, columns, search results) works without a line of its own.
///   **Nothing selected = the folder the pane shows**, as in Finder (Space in an empty selection previews the window's folder,
///   and so does the panel when the file it shows is deleted or deselected).
///   An `ObservationLoop` keeps the panel in step while it is open: arrow keys that move the selection (one item selected)
///   make the panel follow, clicking another file shows that file, a file that is written to while it is on show is drawn again.
/// - **Zoom animation**: `sourceFrameOnScreen` / `transitionImage` ask the view the pane shows (`QuickLookSource`, else the
///   same lookup through the pane's view tree).
/// - **Keys**: Space / Esc / ← → (several items) and the rest are the panel's own. It hands us the keys it has no use for
///   (↑ ↓, ← → with a single item, letters): they go to the file view, which moves the selection (arrows, type-to-select).
///
/// One instance for the app: there is one panel, and `QLPreviewPanel` tells us which window controls it.
final class QuickLookCoordinator: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = QuickLookCoordinator()

    /// The window whose pane the panel previews (the controller the panel last gave control to).
    private(set) weak var controller: BrowserWindowController?
    /// What the panel shows, in order: the active pane's selection, or the pane's folder when nothing is selected.
    private(set) var items: [URL] = []
    /// Modification date + size of each item when the panel was last told about it: a change means the file was written to.
    private var stamps: [Stamp] = []
    /// How often the item on show was drawn again because its file changed (test state).
    private(set) var refreshes = 0

    private struct Stamp: Equatable {
        var modified: Date?
        var size: Int64?
    }
    private var loop: ObservationLoop?
    private var closeObserver: NSObjectProtocol?

    // MARK: the panel

    /// Is the panel on screen?
    static var isOpen: Bool { QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared().isVisible }

    /// What Quick Look shows for a pane: its selection, or — with nothing selected — the folder the pane shows (Finder's rule).
    static func urls(in context: CommandContext) -> [URL] {
        let selection = context.selection
        return selection.isEmpty ? [context.path] : selection.map(\.url)
    }

    /// The names File ▸ Quick Look “…” is worded with (the same rule as `urls(in:)`).
    static func names(in context: CommandContext) -> [String] {
        let selection = context.selection
        return selection.isEmpty ? [FileManager.default.displayName(atPath: context.path.path)] : selection.map(\.name)
    }

    /// Quick Look the active pane's selection (or its folder), or close the panel when it is open (Space, ⌘Y and the preview
    /// pane's button).
    static func toggle(in context: CommandContext) {
        guard let panel = QLPreviewPanel.shared() else { return }
        if isOpen {
            panel.orderOut(nil)
            return
        }
        guard let target = context.window.controller else { return }
        // the panel finds its controller through the key window's responder chain; make sure that window is this one
        // (a command can come from a menu, a button or the driver while another window — or none — is key)
        if let window = target.window, !window.isKeyWindow, !AppServices.shared.environment.isE2E { window.makeKey() }
        // an e2e app is never activated, and the panel hides itself while its app is inactive (`hidesOnDeactivate`, as in
        // Finder): any activation change on the Mac — the owner switching apps during a run — would take it down mid-test
        if AppServices.shared.environment.isE2E { panel.hidesOnDeactivate = false }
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
        stamps = []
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
        stamps = []
        if panel.dataSource === self { panel.dataSource = nil }
        if panel.delegate === self { panel.delegate = nil }
    }

    /// Re-read the selection and, when it changed, tell the panel (keeping the item it shows when that is still selected).
    private func follow(_ panel: QLPreviewPanel) {
        guard let controller else { return }
        // reading the selection (and the pane's folder) here is what re-runs this loop when the user moves it
        let context = controller.context.commandContext()
        let urls = Self.urls(in: context)
        let newStamps = context.selection.map { Stamp(modified: $0.modified, size: $0.size) }
        let oldStamps = stamps
        stamps = newStamps
        guard urls != items else {
            // the same files, but the one on show was written to (a save in another app): draw it again, as Finder does
            let index = panel.currentPreviewItemIndex
            if oldStamps.count == newStamps.count, oldStamps.indices.contains(index), oldStamps[index] != newStamps[index] {
                refreshes += 1
                panel.refreshCurrentPreviewItem()
            }
            return
        }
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

    /// Keys the panel has no use for (with several items ← / → are its own and never get here). What moves the selection goes
    /// to the file view, as if the panel were not there — Apple's own pattern for this delegate method: the arrows move the selection
    /// the way the view does without a panel (↑ ↓ in the list, any arrow in the icon grid, columns in the column view), typing a name
    /// jumps to it (type-to-select), and the panel follows the selection. That is Finder's behaviour: in the list ← / → do nothing
    /// to the selection, so one selected item is stepped with ↑ / ↓ there, and several selected items with ← / → in the panel.
    /// **Space and Esc are refused** (`QuickLookRules.panelHandsToView`): the panel asks before it acts on them, and taking them
    /// would leave it open. A key with ⌘ is the menu bar's, never the view's.
    func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
        guard event.type == .keyDown, !event.modifierFlags.contains(.command),
            QuickLookRules.panelHandsToView(characters: event.charactersIgnoringModifiers),
            let responder = controller?.window?.firstResponder, !(responder is NSText)
        else { return false }
        responder.keyDown(with: event)
        return true
    }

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
