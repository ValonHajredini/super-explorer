import AppKit
import SuperExplorerCore

/// Share… from the File menu and from the preview pane: the system's `NSSharingServicePicker` (AirDrop, Mail, Messages…) over the
/// selected files, anchored at what the user clicked. The app writes no sharing code — the picker does everything.
///
/// Test seam: what a picker was offered is noted (`features.share.offers`), and **under e2e no picker is shown** by these two: a
/// test must never be able to send anything. The right-click menu's Share… is the system's own item (`ServicesSupport`), which notes
/// its offer here too.
@MainActor
final class SharePresenter: NSObject, NSSharingServicePickerDelegate {
    static let shared = SharePresenter()

    struct Offer {
        /// "menu", "preview" or "context".
        let source: String
        let paths: [String]
        /// Where the picker was anchored, in the window's frame with y down (the space the test driver's element frames use).
        let anchor: CGRect
    }

    /// Under e2e only: the last offers (newest last, at most 20). The right-click menu is rebuilt often (every test-state poll): only its latest
    /// offer is kept.
    private(set) var offers: [Offer] = []
    private(set) var contextOffer: [String] = []
    /// The picker on screen: it must live as long as it is open.
    private var picker: NSSharingServicePicker?
    /// The probe's answer (see `probe`).
    private(set) var probed: [String: Any] = [:]

    private var isE2E: Bool { AppServices.shared.environment.isE2E }

    /// The test driver reads this state with every poll, so a huge selection is noted by its first paths only.
    private static let notedPaths = 100
    private static func note(_ urls: [URL]) -> [String] { urls.prefix(notedPaths).map(\.path) }

    func noteContextOffer(_ urls: [URL]) {
        if isE2E { contextOffer = Self.note(urls) }
    }

    /// Show the picker for the selection. `atPointer`: the click that asked (the preview pane's button) is the anchor.
    func share(_ ctx: CommandContext, atPointer: Bool) {
        let urls = ctx.selection.map(\.url)
        guard !urls.isEmpty, let window = ctx.window.window, let content = window.contentView else { return }
        let anchor = (atPointer ? Self.pointerAnchor(in: window) : nil) ?? Self.selectionAnchor(ctx, in: window)
        guard isE2E else { return show(urls, anchor: anchor, in: content) }
        let flipped = CGRect(x: anchor.minX, y: window.frame.height - anchor.maxY, width: anchor.width, height: anchor.height)
        offers.append(Offer(source: atPointer ? "preview" : "menu", paths: Self.note(urls), anchor: flipped))
        if offers.count > 20 { offers.removeFirst(offers.count - 20) }
    }

    /// Share from a window that is not a browser window (X18's picture viewer toolbar): the picker hangs from the toolbar's right side.
    func share(_ urls: [URL], from window: NSWindow, source: String) {
        guard !urls.isEmpty, let content = window.contentView else { return }
        let layout = window.contentLayoutRect
        let anchor = NSRect(x: layout.maxX - 130, y: layout.maxY - 1, width: 2, height: 2)
        guard isE2E else { return show(urls, anchor: anchor, in: content) }
        let flipped = CGRect(x: anchor.minX, y: window.frame.height - anchor.maxY, width: anchor.width, height: anchor.height)
        offers.append(Offer(source: source, paths: Self.note(urls), anchor: flipped))
        if offers.count > 20 { offers.removeFirst(offers.count - 20) }
    }

    private func show(_ urls: [URL], anchor: NSRect, in content: NSView) {
        let picker = NSSharingServicePicker(items: urls)
        picker.delegate = self
        self.picker = picker
        picker.show(
            relativeTo: content.convert(anchor, from: nil), of: content, preferredEdge: content.isFlipped ? .maxY : .minY)
    }

    /// The point the user clicked, when the command comes from a click in `window`.
    private static func pointerAnchor(in window: NSWindow) -> NSRect? {
        guard let event = NSApp.currentEvent, event.window === window, [.leftMouseDown, .leftMouseUp].contains(event.type) else { return nil }
        return NSRect(x: event.locationInWindow.x - 1, y: event.locationInWindow.y - 1, width: 2, height: 2)
    }

    /// The icon of the first selected item (in whatever view shows it), else the top of the pane.
    private static func selectionAnchor(_ ctx: CommandContext, in window: NSWindow) -> NSRect {
        let pane = window.contentViewController?.paneController(ctx.paneID)
        if let url = ctx.selection.first?.url, let pane {
            let source = pane.children.lazy.compactMap { $0 as? any QuickLookSource }.first
            let frame = source?.quickLookFrame(for: url) ?? QuickLookLocator.screenFrame(of: url, in: pane.view)
            if !frame.isEmpty { return window.convertFromScreen(frame) }
        }
        let area = pane.map { $0.view.convert($0.view.bounds, to: nil) } ?? window.contentLayoutRect
        return NSRect(x: area.midX - 1, y: area.maxY - 60, width: 2, height: 2)
    }

    // MARK: the delegate

    func sharingServicePicker(
        _ sharingServicePicker: NSSharingServicePicker, sharingServicesForItems items: [Any], proposedSharingServices proposed: [NSSharingService]
    ) -> [NSSharingService] {
        if isE2E { probed["services"] = proposed.map(\.title) }
        return proposed
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        picker = nil
    }

    // MARK: test seam

    /// e2e only: open the **real** picker over the selection for a moment and close it again, noting which services the system
    /// proposes for these files. Nothing is chosen, so nothing is sent.
    func probe(_ ctx: CommandContext) {
        let urls = ctx.selection.map(\.url)
        guard isE2E, !urls.isEmpty, let window = ctx.window.window, let content = window.contentView else { return }
        probed = ["paths": urls.map(\.path), "done": false]
        show(urls, anchor: Self.selectionAnchor(ctx, in: window), in: content)
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            picker?.close()
            picker = nil
            probed["done"] = true
        }
    }

    var testState: [String: Any] {
        [
            "offers": offers.map { offer -> [String: Any] in
                let a = offer.anchor
                return ["source": offer.source, "paths": offer.paths, "anchor": ["x": a.minX, "y": a.minY, "width": a.width, "height": a.height]]
            },
            "contextOffer": contextOffer,
            "probe": probed,
        ]
    }
}
