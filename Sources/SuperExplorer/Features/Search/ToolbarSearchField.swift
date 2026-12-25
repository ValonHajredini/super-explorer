import AppKit

/// The toolbar's search field: once the user has left it, it does not take the keyboard back by itself (X28).
///
/// `NSSearchToolbarItem.beginSearchInteraction()` means to hand its field the keyboard at the end of the animation that opens it. We hand it
/// over at once (⌘F, and typing goes on), so AppKit finds the field in use at that moment, does nothing and keeps the plan — for the end of
/// its next animation, the one that folds the field up again: a fifth of a second after Esc, or after a click on the files or on the
/// terminal, the keyboard was in the search field again (`-[NSSearchToolbarItemView _postProcessForBeginningSearchInteraction]` sends it
/// `selectText:`; once after every ⌘F, macOS 27.2.1). So for a moment after the user has left, `selectText` does nothing unless somebody
/// has asked for the field since: whoever makes it the first responder (⌘F, a click into it, Tab) or opens it (its magnifier).
final class ToolbarSearchField: NSSearchField {
    /// When the user went somewhere else (nil = the field was asked for since). AppKit's plan comes with the end of the folding animation;
    /// what comes later than this is somebody's wish, however the system made it.
    private var leftAt: TimeInterval?
    private static let moment: TimeInterval = 3
    /// …before the field had even opened: it opens all the same, which is no new request.
    private var opensLate = false

    override func becomeFirstResponder() -> Bool {
        leftAt = nil
        return super.becomeFirstResponder()
    }

    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        // (Return ends the editing, too, and the field goes on with it)
        leftAt = currentEditor() == nil ? ProcessInfo.processInfo.systemUptime : nil
        opensLate = leftAt != nil && isHiddenOrHasHiddenAncestor
    }

    /// The magnifier was pressed: the field shows, and gets the keyboard a moment later.
    override func viewDidUnhide() {
        super.viewDidUnhide()
        if opensLate { opensLate = false } else { leftAt = nil }
    }

    override func selectText(_ sender: Any?) {
        if let leftAt, ProcessInfo.processInfo.systemUptime - leftAt < Self.moment { return }
        super.selectText(sender)
    }
}
