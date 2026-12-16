import AppKit
import SwiftUI

/// The real controls a Getting Started tip can point at ("Show Me"). Each is found in the window it is shown for, from what that window
/// really has — no copy of any frame anywhere.
enum TipTarget {
    case addressBar, search, layoutSwitch, dropStack, fileList
}

@MainActor
enum TipAnchors {
    /// The control's view and the rectangle (in that view's coordinates) the popover points at; `nil` when the control is not on screen
    /// (a collapsed sidebar, a hidden card, a search field folded away in a narrow window).
    static func locate(_ target: TipTarget, in controller: BrowserWindowController) -> (view: NSView, rect: NSRect)? {
        guard let window = controller.window else { return nil }
        switch target {
        case .addressBar:
            guard let bar = PathBarView.find(in: window), bar.window != nil, !bar.isHiddenOrHasHiddenAncestor else { return nil }
            // the empty part at its right end (where "⌘L to type a path" is), not the middle of the crumbs
            return (bar, NSRect(x: max(bar.bounds.maxX - 110, bar.bounds.minX), y: bar.bounds.minY, width: min(100, bar.bounds.width), height: bar.bounds.height))
        case .search:
            guard let field = window.toolbar?.items.lazy.compactMap({ ($0 as? NSSearchToolbarItem)?.searchField }).first,
                field.window != nil
            else { return nil }
            // folded to its button (the field is hidden then), the button's own item view is what shows
            if field.isHiddenOrHasHiddenAncestor {
                guard let item = field.superview, !item.isHiddenOrHasHiddenAncestor else { return nil }
                return (item, item.bounds)
            }
            return (field, field.bounds)
        case .layoutSwitch:
            guard let control = layoutControl(in: window) else { return nil }
            return (control, control.bounds)
        case .dropStack:
            guard let marker = markers.compactMap(\.view).first(where: { $0.window === window }), !marker.isHiddenOrHasHiddenAncestor,
                marker.bounds.height > 1
            else { return nil }
            return (marker, marker.bounds)
        case .fileList:
            let id = "pane:\(controller.context.model.activePane.id.raw)"
            guard let content = window.contentView, let pane = find(in: content, where: { $0.accessibilityIdentifier() == id }) else { return nil }
            // the middle of the pane's list: the popover opens below that point, over the empty part of a short list
            let rect = NSRect(x: pane.bounds.midX - 1, y: pane.bounds.midY, width: 2, height: 2)
            return (pane, rect)
        }
    }

    /// The toolbar's layout switch is a segmented control inside the title bar; the one whose second segment is "Split Right" is the
    /// layout switch (the view switch is a segmented control of four, too).
    private static func layoutControl(in window: NSWindow) -> NSSegmentedControl? {
        guard let titleBar = window.standardWindowButton(.closeButton)?.superview else { return nil }
        let wanted = AppRegistry.shared.command("split.right")?.title
        return find(in: titleBar) { view in
            guard let control = view as? NSSegmentedControl, control.segmentCount == 4, control.window != nil else { return false }
            return control.image(forSegment: 1)?.accessibilityDescription == wanted
        } as? NSSegmentedControl
    }

    private static func find(in view: NSView, where match: (NSView) -> Bool) -> NSView? {
        if match(view) { return view }
        for child in view.subviews { if let found = find(in: child, where: match) { return found } }
        return nil
    }

    // MARK: views that mark themselves

    private struct Weak { weak var view: NSView? }
    private static var markers: [Weak] = []

    static func register(_ view: NSView) {
        markers.removeAll { $0.view == nil || $0.view === view }
        markers.append(Weak(view: view))
    }
}

private extension NSView {
    var isHiddenOrHasHiddenAncestor: Bool {
        var view: NSView? = self
        while let v = view {
            if v.isHidden { return true }
            view = v.superview
        }
        return false
    }
}

/// Put this behind a SwiftUI view a tip points at (the Drop Stack card): it registers the view the card is drawn in, so the popover can point
/// at the real thing wherever the sidebar puts it.
struct TipAnchorMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = MarkerView()
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class MarkerView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { MainActor.assumeIsolated { TipAnchors.register(self) } }
        }

        // never in the way of a click
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
