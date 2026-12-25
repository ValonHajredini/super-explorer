import AppKit

/// The browser: a stock `NSBrowser` (Finder's own column control). It adds only what Finder's has and `NSBrowser` leaves to
/// the app: the right-click menu comes from the `contextMenuItems` contributions, through a closure the controller sets.
/// ← in the first column does nothing, as in Finder (⌘↑ is how you go to the enclosing folder).
final class ColumnBrowser: NSBrowser {
    /// Builds the right-click menu for the row (−1 = empty space) of `column`, after making it the selection.
    var menuProvider: ((_ row: Int, _ column: Int) -> NSMenu?)?

    /// May a column of this browser become the first responder now (X28)? `NSBrowser` asks the window to make the column it reloads or
    /// selects a row in just that, whoever has the keyboard: with a file selected here, a change in its folder took the keyboard from the
    /// terminal beside it. `BrowserWindow.makeFirstResponder` asks before anybody is made to let go.
    var mayTakeKeyboard: (() -> Bool)?

    /// The column browser `view` is (a part of), if any.
    static func around(_ view: NSView) -> ColumnBrowser? {
        sequence(first: view, next: \.superview).lazy.compactMap { $0 as? ColumnBrowser }.first
    }

    /// Type to select (X14, `GridTypeSelect`): the rows (count and names) of a column, and what to do with the row a typed word
    /// picks in it. The browser's own type-select is replaced: it cannot select the row a word began on, and has no nearest name.
    var typeSelectRows: ((_ column: Int) -> (count: Int, name: (Int) -> String)?)?
    var onTypeSelect: ((_ column: Int, _ row: Int) -> Void)?
    fileprivate let typeSelect = GridTypeSelect()

    /// The column the keyboard is in: the one that holds the selection (Finder's focus), else the last one.
    private var typingColumn: Int { selectedColumn >= 0 ? selectedColumn : lastColumn }

    override func keyDown(with event: NSEvent) {
        let column = typingColumn
        if column >= 0, onTypeSelect != nil, let rows = typeSelectRows?(column),
            case .typed(let row) = typeSelect.handle(event, count: rows.count, name: rows.name)
        {
            if let row { onTypeSelect?(column, row) }
            return
        }
        super.keyDown(with: event)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    /// Where the last left press landed, in window coordinates (MS1): a drag from a row's blank rest must not carry the file,
    /// and the browser asks that with the DRAGGED event, by which time the pointer has moved. Noted while the window looks for
    /// the view under the press — the columns' own tables take the press itself, and they are not ours to subclass.
    private(set) var pressLocation: NSPoint?

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let event = NSApp.currentEvent, event.type == .leftMouseDown, event.window === window { pressLocation = event.locationInWindow }
        return super.hitTest(point)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        var row = -1
        var column = -1
        guard getRow(&row, column: &column, for: convert(event.locationInWindow, from: nil)) || column >= 0 else {
            return menuProvider?(-1, -1)
        }
        return menuProvider?(row, column)
    }

    /// → on a file does nothing: it is already the last column (the preview). `NSBrowser` would step down the column instead.
    override func moveRight(_ sender: Any?) {
        if let node = selectedNode, node.isLeaf { return }
        super.moveRight(sender)
    }

    /// The single item selected in the focused column, if there is one.
    private var selectedNode: ColumnNode? {
        let column = selectedColumn
        guard column >= 0 else { return nil }
        let row = selectedRow(inColumn: column)
        guard row >= 0 else { return nil }
        return item(atRow: row, inColumn: column) as? ColumnNode
    }
}

/// A row's content: the file's icon and its name as one attributed string (an item-based `NSBrowser` draws every row with a
/// stock text cell, which has no image of its own). No colour is set, so the system draws the text in the colour a stock
/// row has and flips it on the selection highlight.
enum ColumnRowText {
    static let iconSize: CGFloat = 16
    /// Where the row's icon starts and where its text's measure starts, from the row frame's left edge (`frame(ofRow:)` of an
    /// inset-style column: the highlight is 10 pt in, the icon 20 pt), measured on macOS 27 (MS1).
    static let iconStart: CGFloat = 16
    static let textInset: CGFloat = 20

    static func make(name: String, icon: NSImage) -> NSAttributedString {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        let attachment = NSTextAttachment()
        attachment.image = icon
        // the icon sits on the text's baseline, centred on the x-height like a list row's
        let drop = (font.capHeight - iconSize) / 2
        attachment.bounds = CGRect(x: 0, y: drop, width: iconSize, height: iconSize)
        let text = NSMutableAttributedString(attachment: attachment)
        text.append(NSAttributedString(string: " ", attributes: [.font: font]))
        text.append(NSAttributedString(string: name, attributes: [.font: font]))
        return text
    }
}

/// While a name is being typed a Space is part of it, not Quick Look's (`QuickLookTypeSelect`).
extension ColumnBrowser: TypeSelectsWithSpaces {
    var typeSelectInProgress: Bool { onTypeSelect != nil && typeSelect.isTyping }
}
