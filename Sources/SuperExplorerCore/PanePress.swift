/// Where the keyboard goes after a mouse press in a pane (X28; the app's side is `PaneActivation` and `PaneViewController.takeKeyboard`).
///
/// A press makes its pane the active one, and the active pane and the keyboard never part (SP1) — also when the pane was already the
/// active one and the keyboard had gone somewhere else: into the search field, the address bar, a PDF in the preview pane, another shell
/// of the same terminal, or to nobody (the view that had it left the window). AppKit moves the keyboard only when the very view that was
/// pressed takes it. The strip on top of a pane, the launcher bar, the rim of a shell or an empty folder's message do not, so a press there
/// did nothing at all.
public enum PanePress {
    /// Who has the keyboard once the press was handled.
    public enum Keyboard: Sendable, Equatable {
        /// The part of the pane that was pressed, or something in it (the list, a name being edited, the very shell).
        case here
        /// A text that is being typed outside that part: the search field, the address bar.
        case typingElsewhere
        /// Anything else, or nobody.
        case elsewhere
    }

    /// Does the pressed part get the keyboard? A press on a control of the pane that was the active one anyway (a scope of the search, a
    /// scroll bar, a chip of the launcher bar) leaves a text that is being typed alone, as everywhere in macOS; every other press takes it.
    public static func takesKeyboard(from keyboard: Keyboard, paneWasActive: Bool, onControl: Bool) -> Bool {
        switch keyboard {
        case .here: false
        case .typingElsewhere: !(paneWasActive && onControl)
        case .elsewhere: true
        }
    }
}
