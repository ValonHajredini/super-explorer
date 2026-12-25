import AppKit
import SuperExplorerCore

/// Edits the name an entry shows, in place: the text field that displays the name turns into a stock editable field (bezel,
/// focus ring) with the field editor's selection on the name WITHOUT its extension (`notes.md` → `notes` selected). Return commits,
/// Esc cancels, a click elsewhere commits (Finder). It validates nothing itself: `onEnd` gets the typed text and the runner applies
/// Finder's rules (illegal characters, the extension question, a taken name) and, when it must, starts a new session with the text
/// the user had typed.
///
/// A view that shows names (list now, icon / column later) only passes the field that holds the name; nothing else about the
/// view changes while the field is edited.
final class InlineRename: NSObject, NSTextFieldDelegate {
    enum Outcome { case commit(String), cancel }

    /// The session in progress (there is at most one in the app).
    private(set) static var current: InlineRename?

    let url: URL
    private let isFolder: Bool
    private let original: String
    private var field: NSTextField
    private weak var restoreFocus: NSView?
    private let onEnd: (Outcome) -> Void
    private var finished = false
    /// Between `suspend()` and `resume(on:)`: the table is reloading its cells, the editor is not there for a moment.
    private var suspended = false
    /// What was typed when the session was parked.
    private var parkedText = ""
    private weak var window: NSWindow?
    private var saved: Saved

    private struct Saved {
        let isEditable: Bool
        let isSelectable: Bool
        let isBezeled: Bool
        let isBordered: Bool
        let drawsBackground: Bool
        let lineBreak: NSLineBreakMode
        let identifier: String
        let focusRing: NSFocusRingType
        let text: String
        let textColor: NSColor?
        let backgroundStyle: NSView.BackgroundStyle

        init(of field: NSTextField) {
            isEditable = field.isEditable
            isSelectable = field.isSelectable
            isBezeled = field.isBezeled
            isBordered = field.isBordered
            drawsBackground = field.drawsBackground
            lineBreak = field.lineBreakMode
            identifier = field.accessibilityIdentifier()
            focusRing = field.focusRingType
            text = field.stringValue
            textColor = field.textColor
            backgroundStyle = field.cell?.backgroundStyle ?? .normal
        }

        func restore(on field: NSTextField) {
            field.delegate = nil
            field.isEditable = isEditable
            field.isSelectable = isSelectable
            field.isBezeled = isBezeled
            field.isBordered = isBordered
            field.drawsBackground = drawsBackground
            field.lineBreakMode = lineBreak
            field.focusRingType = focusRing
            field.textColor = textColor
            field.cell?.backgroundStyle = backgroundStyle
            field.setAccessibilityIdentifier(identifier)
            field.cell?.setAccessibilityIdentifier(identifier)
            field.stringValue = text  // the row shows the old name until the rename really happened
        }
    }

    /// Start editing `field`, which shows the name of `url`. `text` replaces the name in the field (a second attempt after a
    /// refused name keeps what was typed). `restoreFocus` takes the keyboard back when editing ends (the list).
    @discardableResult
    static func begin(
        field: NSTextField, url: URL, isFolder: Bool, text: String? = nil, restoreFocus: NSView?, onEnd: @escaping (Outcome) -> Void
    ) -> InlineRename? {
        if let parked = current, parked.suspended {
            // Return in the very turn in which the view has parked the name: the user is done with it
            parked.end(.commit(parked.parkedText))
            if parked.url == url { return nil }
        }
        current?.end(.cancel)
        guard let window = field.window else { return nil }
        let session = InlineRename(field: field, url: url, isFolder: isFolder, text: text, restoreFocus: restoreFocus, onEnd: onEnd)
        current = session
        window.makeFirstResponder(field)
        session.selectName()
        return session
    }

    private init(field: NSTextField, url: URL, isFolder: Bool, text: String?, restoreFocus: NSView?, onEnd: @escaping (Outcome) -> Void) {
        self.field = field
        self.url = url
        self.isFolder = isFolder
        self.original = url.lastPathComponent
        self.restoreFocus = restoreFocus
        self.onEnd = onEnd
        window = field.window
        saved = Saved(of: field)
        super.init()
        configure(field, text: text ?? original)
    }

    /// Turn `field` into the editable field.
    private func configure(_ field: NSTextField, text: String) {
        field.stringValue = text
        field.isEditable = true
        field.isSelectable = true
        // a flat field on the text background with the system focus ring — what Finder's rename field looks like. (A bezel draws a
        // translucent fill in dark mode that turns blue on the selected row.)
        field.isBezeled = false
        field.isBordered = false
        field.drawsBackground = true
        // the row is selected, so its cells are drawn "emphasized" (white text); the field is a normal text field on a text background
        field.backgroundColor = .textBackgroundColor
        field.textColor = .textColor
        field.cell?.backgroundStyle = .normal
        field.focusRingType = .exterior
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        // while a field is edited, accessibility shows its cell (not the view): both carry the identifier
        field.setAccessibilityIdentifier("rename.field")
        field.cell?.setAccessibilityIdentifier("rename.field")
        field.delegate = self
    }

    // MARK: selection

    /// The name without its extension is selected (a folder's, a dotfile's and an extension-less name: all of it).
    private func selectName() {
        guard let editor = field.currentEditor() as? NSTextView else { return }
        let length = FileNaming.baseNameLength(editor.string, isFolder: isFolder)
        editor.setSelectedRange(NSRange(location: 0, length: length))
    }

    // MARK: the list reloads under the editor

    /// What was typed and where the cursor was, kept while the list rebuilds its cells (a file arriving in the folder must not end a
    /// rename, and must never commit half a name).
    struct Suspended {
        fileprivate let session: InlineRename
        fileprivate let text: String
        fileprivate let selection: NSRange
        var url: URL { session.url }
        /// Still waiting for its field? Not when the user has gone elsewhere meanwhile (`leaveParked`).
        var isWaiting: Bool { session.suspended && !session.finished }
    }

    /// Call right before the view that shows the field reloads its cells; `nil` when nothing is being edited.
    static func suspend() -> Suspended? {
        guard let session = current, !session.finished, !session.suspended else { return nil }
        let editor = session.field.currentEditor() as? NSTextView
        let suspended = Suspended(
            session: session, text: editor?.string ?? session.field.stringValue, selection: editor?.selectedRange() ?? NSRange(location: 0, length: 0))
        session.suspended = true
        session.parkedText = suspended.text
        session.saved.restore(on: session.field)  // the old cell goes back to the reuse queue as the label it was
        return suspended
    }

    /// Call after the reload with the field that now shows the same entry (`nil` when the entry is gone: the rename is cancelled).
    static func resume(_ suspended: Suspended, on field: NSTextField?) {
        let session = suspended.session
        guard suspended.isWaiting else { return }
        guard let field, field.window != nil else {
            session.end(.cancel)
            return
        }
        session.suspended = false
        session.field = field
        session.window = field.window
        session.saved = Saved(of: field)
        session.configure(field, text: suspended.text)
        // the cell was not rebuilt (rows were inserted around it): its editor is still the first responder, and asking again would
        // make the window resign it — which ends the editing
        if field.currentEditor() == nil { field.window?.makeFirstResponder(field) }
        (field.currentEditor() as? NSTextView)?.setSelectedRange(suspended.selection)
    }

    /// `suspend()`, when the name is being edited somewhere in `view`.
    static func suspend(in view: NSView) -> Suspended? { isEditing(in: view) ? suspend() : nil }

    /// The view with the field was only put into another place (the panes of a tab were arranged anew): the same field goes on.
    static func resume(_ suspended: Suspended) {
        let field = suspended.session.field
        // it still holds its old editor: taking the keyboard back would end that one and save half a name. While the session is parked
        // nobody hears of its end
        field.abortEditing()
        resume(suspended, on: field)
    }

    static func isEditing(in view: NSView) -> Bool { current?.field.isDescendant(of: view) ?? false }

    /// Is `view` the field with the name, or a part of it?
    static func isField(_ view: NSView) -> Bool { current.map { !$0.suspended && view.isDescendant(of: $0.field) } ?? false }

    /// The user went on (to the terminal, into the search field) while the view reloaded: the rename is over and keeps what was typed, as a
    /// click elsewhere does, and the keyboard stays where they are.
    static func leave(_ suspended: Suspended) {
        guard suspended.isWaiting else { return }
        suspended.session.end(.commit(suspended.text))
    }

    /// The user goes elsewhere in `window` in the very turn in which a view has parked the name (a tile was scrolled away, a column reloads):
    /// nobody has the keyboard then, so there is no editing to end — and later the file is not shown any more. The name is kept, like one that
    /// is still being typed. `false` when nothing is parked there.
    static func leaveParked(in window: NSWindow) -> Bool {
        guard let session = current, session.suspended, session.window === window else { return false }
        session.end(.commit(session.parkedText))
        return true
    }

    // MARK: ending

    func end(_ outcome: Outcome) {
        guard !finished else { return }
        finished = true
        if Self.current === self { Self.current = nil }
        let typed = suspended ? parkedText : (field.currentEditor() as? NSTextView)?.string ?? field.stringValue
        field.delegate = nil
        if let window = field.window, window.firstResponder === field.currentEditor() || window.firstResponder === field {
            window.makeFirstResponder(restoreFocus)
        }
        // (a parked one was given back already, and may show another file's name by now)
        if !suspended { saved.restore(on: field) }
        switch outcome {
        case .commit: onEnd(.commit(typed))
        case .cancel: onEnd(.cancel)
        }
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)), #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            end(.commit(textView.string))
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            end(.cancel)
            return true
        case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)):
            // the name is kept and the files have the keyboard again, as after Return. AppKit would look for the next view that takes keys
            // and mostly finds none: nobody had the keyboard then, and the arrows moved nothing until a click (X28)
            end(.commit(textView.string))
            return true
        default:
            return false
        }
    }

    /// A click elsewhere ends editing too: Finder keeps what was typed.
    func controlTextDidEndEditing(_ notification: Notification) {
        guard !suspended else { return }
        end(.commit((notification.object as? NSTextField)?.stringValue ?? field.stringValue))
    }

    /// What the test driver reports while a rename is open.
    static var testState: [String: Any]? {
        guard let session = current, !session.suspended, let editor = session.field.currentEditor() as? NSTextView else { return nil }
        let range = editor.selectedRange()
        // where the field is in its window (origin top-left) and whether any of it is in sight: a tile of the icon view is ONE accessibility
        // element, so the driver's `elements` does not list the field in it
        let frame = session.field.convert(session.field.bounds, to: nil)
        return [
            "path": session.url.path, "text": editor.string, "selectionStart": range.location, "selectionLength": range.length,
            "frame": ["x": frame.minX, "y": (session.field.window?.frame.height ?? 0) - frame.maxY, "width": frame.width, "height": frame.height],
            "inSight": session.field.visibleRect.intersects(session.field.bounds),  // (`visibleRect` reaches past the bounds since macOS 14)
        ]
    }
}

extension InlineRename {
    /// What a view calls to rename `entry`: `field` shows its name. The result goes through Finder's rules (`FileOpsRunner.finishRename`).
    static func begin(field: NSTextField, entry: FileEntry, restoreFocus: NSView?, context: PaneContext) {
        guard context.mayEditName(of: entry.url) else { return }  // the view waited for the item to be listed, and the user went on meanwhile
        let draft = InlineRenameDraft.take(for: entry.url)
        let ctx = context.window.commandContext(paneID: context.paneID)
        begin(field: field, url: entry.url, isFolder: entry.isDirectory, text: draft, restoreFocus: restoreFocus) { outcome in
            FileOpsRunner.finishRename(outcome, url: entry.url, isFolder: entry.isDirectory, ctx: ctx)
        }
    }
}
