import AppKit
import SuperExplorerCore

/// **The seam for Quick Look's zoom animation.** The panel itself needs nothing from a view — the items are the pane's
/// selection (the model), the panel is the system's — but its open / close animation grows out of (and shrinks back into)
/// the item's icon, so something has to say where that icon is on screen. A pane view that wants to say it exactly conforms
/// to `QuickLookSource`; the coordinator asks the controllers below the active pane (`PaneViewController.children`).
///
/// A view whose rows / tiles follow the rule of the road (**every entry element carries the accessibility identifier
/// `entry:<absolute path>`**) conforms with an empty body — `extension IconViewController: QuickLookSource {}` — because
/// the defaults below find the element by that identifier, the icon inside it (its first `NSImageView`) and clip the frame to
/// what the scroll view shows. A view with no conformance at all is found the same way through the pane's whole view tree, so a
/// view that does nothing still gets the animation; the protocol is for a view that knows better (a tile whose picture is not
/// an `NSImageView`, a row drawn by hand).
protocol QuickLookSource: AnyObject {
    /// Where the icon of the entry at `url` is drawn, in SCREEN coordinates; `.zero` when it is not on screen (scrolled away
    /// or not in this view), and the panel fades instead of zooming.
    func quickLookFrame(for url: URL) -> NSRect
    /// The picture the panel cross-fades with while it zooms: the icon / thumbnail as the view draws it. `nil` = the file's icon.
    func quickLookTransitionImage(for url: URL) -> NSImage?
}

extension QuickLookSource where Self: NSViewController {
    func quickLookFrame(for url: URL) -> NSRect { QuickLookLocator.screenFrame(of: url, in: view) }
    func quickLookTransitionImage(for url: URL) -> NSImage? { QuickLookLocator.image(of: url, in: view) }
}

/// Finds an entry's element in a view tree by its `entry:<path>` identifier. Pure AppKit geometry — only the views that exist
/// are searched (the lists are windowed), so this is as cheap as the screen is small.
enum QuickLookLocator {
    static func itemView(for url: URL, in root: NSView) -> NSView? {
        let id = "entry:\(url.path)"
        func walk(_ view: NSView) -> NSView? {
            if view.accessibilityIdentifier() == id { return view }
            for sub in view.subviews { if let found = walk(sub) { return found } }
            return nil
        }
        return walk(root)
    }

    /// The icon inside an item: the item itself when it is an image view, else its first image view.
    static func iconView(in item: NSView) -> NSImageView? {
        if let image = item as? NSImageView { return image }
        for sub in item.subviews { if let found = iconView(in: sub) { return found } }
        return nil
    }

    /// The icon's frame in screen coordinates (the item's own frame when it has no image view), `.zero` when the element is
    /// missing, hidden or mostly scrolled out of sight.
    static func screenFrame(of url: URL, in root: NSView) -> NSRect {
        guard let item = itemView(for: url, in: root), let window = item.window, !item.isHiddenOrHasHiddenAncestor else { return .zero }
        let target = iconView(in: item).flatMap { $0.isHiddenOrHasHiddenAncestor ? nil : $0 } ?? item
        func onScreen(_ rect: NSRect, of view: NSView) -> NSRect { window.convertToScreen(view.convert(rect, to: nil)) }
        let frame = onScreen(target.bounds, of: target)
        let clip = item.enclosingScrollView?.contentView
        return QuickLookRules.visibleSourceFrame(frame, within: clip.map { onScreen($0.bounds, of: $0) })
    }

    static func image(of url: URL, in root: NSView) -> NSImage? {
        itemView(for: url, in: root).flatMap { iconView(in: $0)?.image }
    }
}

// the views that exist: each conforms with an empty body (their rows / tiles carry `entry:<path>`); the column view, whose rows the
// browser draws itself, implements both in `ColumnView/ColumnQuickLook.swift`
extension ListViewController: QuickLookSource {}
extension IconViewController: QuickLookSource {}
