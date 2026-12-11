import AppKit
import SuperExplorerCore

/// ⌘-double-click on a folder opens it in a new tab (Finder's gesture, with its "open folders in tabs" preference on).
///
/// It is decided at the event, not in each view: every entry element of every view carries the accessibility identifier
/// `entry:<path>` (CLAUDE.md, rules of the road), so one hit test finds the entry under the pointer whether it is a list row,
/// an icon or a column cell — and a view added later needs no code for it. The second mouse-down is swallowed, so the table
/// neither toggles the row off again nor runs its own double-click action (a plain double-click is unchanged).
enum CommandDoubleClick {
    /// Returns whether `event` was consumed. Called from `SuperExplorerApplication.sendEvent`.
    static func handle(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown, event.clickCount == 2,
            event.modifierFlags.intersection(KeyChord.relevantModifiers) == .command,
            let window = event.window, let controller = window.windowController as? BrowserWindowController,
            let url = entryURL(under: event.locationInWindow, in: window),
            let folder = folderEntry(at: url, in: controller.context)
        else { return false }
        controller.context.openInNewTab(folder.url)
        return true
    }

    /// The path of the `entry:<path>` element under `point` (window coordinates), if there is one.
    static func entryURL(under point: NSPoint, in window: NSWindow) -> URL? {
        var view = window.contentView?.superview?.hitTest(point)
        while let current = view {
            if let url = entryURL(of: current) { return url }
            // While a mouse-down is being dispatched, a table subclass that takes its own presses (the list's: the selection
            // rectangle) is hit-tested as the table itself, never its rows — the row under the point names the entry then.
            if let table = current as? NSTableView {
                let local = table.convert(point, from: nil)
                let row = table.row(at: local), column = table.column(at: local)
                if row >= 0 {
                    if let rowView = table.rowView(atRow: row, makeIfNecessary: false), let url = entryURL(of: rowView) { return url }
                    if column >= 0, let cell = table.view(atColumn: column, row: row, makeIfNecessary: false), let url = entryURL(of: cell) {
                        return url
                    }
                }
            }
            view = current.superview
        }
        return nil
    }

    private static func entryURL(of view: NSView) -> URL? {
        let id = view.accessibilityIdentifier()
        return id.hasPrefix("entry:") ? PathUtil.url(String(id.dropFirst("entry:".count))) : nil
    }

    /// The entry for `url` when one of the window's panes lists it and it is a folder (a package is a file).
    private static func folderEntry(at url: URL, in context: WindowContext) -> FileEntry? {
        for pane in context.model.activeTab.panes {
            if let entry = context.model.paneEntries(pane.id).entries.first(where: { $0.url == url }) {
                return entry.isDirectory ? entry : nil
            }
        }
        return nil
    }
}
