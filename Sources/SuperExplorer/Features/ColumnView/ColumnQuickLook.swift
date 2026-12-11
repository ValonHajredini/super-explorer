import AppKit
import SuperExplorerCore

/// Quick Look (Q1) in the column view. Space, ⌘Y and the panel's control live on the window controller and the items are the
/// pane's selection, so the columns need no panel code — two things only the view knows:
///
/// - **Where the zoom starts** (`QuickLookSource`). The browser draws its rows itself: there is no `entry:` element for Q1's default
///   search to find, so the icon's frame is worked out from the row the item has in its column (`place(of:)`) — the file in the
///   column that lists it, the pane's folder (nothing selected) in its parent's column. A row scrolled out of sight gives `.zero`
///   and the panel fades instead of zooming.
/// - **Space in the middle of a name being typed.** `NSBrowser`'s own type-to-select asks its delegate before every key; a plain Space
///   with no search under way is Quick Look's, every other key the search's (`QuickLookTypeSelect`), exactly as in the list.
extension ColumnViewController: QuickLookSource {
    /// Where an item-based `NSBrowser` draws a row's icon inside the row's rectangle (measured on macOS 27): its cell starts drawing
    /// 18 pt in (the rounded selection takes 10 of them), and the icon sits on the name's baseline, a little above the row's middle.
    static let rowIconInset: CGFloat = 18
    static let rowIconRaise: CGFloat = 2.5

    func quickLookFrame(for url: URL) -> NSRect {
        guard let window = view.window, let place = self.place(of: url.fileNormalized), let table = columnTable(place.column),
            place.row < table.numberOfRows
        else { return .zero }
        let row = table.rect(ofRow: place.row)
        let size = ColumnRowText.iconSize
        let midY = row.midY + (table.isFlipped ? -Self.rowIconRaise : Self.rowIconRaise)
        let icon = NSRect(x: row.minX + Self.rowIconInset, y: midY - size / 2, width: size, height: size)
        func onScreen(_ rect: NSRect, of view: NSView) -> NSRect { window.convertToScreen(view.convert(rect, to: nil)) }
        // the column scrolls up and down (its clip view) and the browser left and right (its own visible part)
        var visible = onScreen(table.visibleRect, of: table)
        visible = visible.intersection(onScreen(browser.visibleRect, of: browser))
        return QuickLookRules.visibleSourceFrame(onScreen(icon, of: table), within: visible.isNull ? .zero : visible)
    }

    func quickLookTransitionImage(for url: URL) -> NSImage? {
        self.place(of: url.fileNormalized).map { AppServices.shared.icons.icon(for: $0.entry) }
    }
}

extension ColumnViewController {
    func browser(_ browser: NSBrowser, shouldTypeSelectFor event: NSEvent, withCurrentSearch searchString: String?) -> Bool {
        QuickLookTypeSelect.shouldTypeSelect(for: event, searchString: searchString, in: browser)
    }
}
