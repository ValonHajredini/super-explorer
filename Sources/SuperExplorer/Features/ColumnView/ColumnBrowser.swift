import AppKit

/// The browser: a stock `NSBrowser` (Finder's own column control). It adds only what Finder's has and `NSBrowser` leaves to
/// the app — the right-click menu comes from the `contextMenuItems` contributions — plus Hap's decision for ← at the first
/// column, through closures the controller sets.
final class ColumnBrowser: NSBrowser {
    /// ← with the first column focused: there is no column to the left, so the folder above becomes the first one.
    var goUp: (() -> Void)?
    /// Builds the right-click menu for the row (−1 = empty space) of `column`, after making it the selection.
    var menuProvider: ((_ row: Int, _ column: Int) -> NSMenu?)?


    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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

    /// ← in the first column goes up one folder (Hap's E3.2); everywhere else it is `NSBrowser`'s: back one column.
    override func moveLeft(_ sender: Any?) {
        if selectedColumn <= 0, let goUp {
            goUp()
            return
        }
        super.moveLeft(sender)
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
