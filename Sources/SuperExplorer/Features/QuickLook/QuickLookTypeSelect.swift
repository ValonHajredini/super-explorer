import AppKit
import SuperExplorerCore

/// **Space and type-to-select.** Space is Quick Look's key — except in the middle of a name being typed: "my f…" jumps to
/// "my file.txt" in Finder, and that space must not open the panel. Only the view knows whether a type-to-select is under way,
/// so the view decides, in one of two ways:
///
/// - **A list that uses `NSTableView`'s own type-to-select** (the list view — a table view has it without a line of code): AppKit
///   keeps the typed string and asks the delegate before every key — `tableView(_:shouldTypeSelectFor:withCurrentSearch:)`, with
///   `nil` for "nothing typed yet / the pause was too long" (measured on macOS 27: about one second). The delegate answers with
///   `shouldTypeSelect(for:searchString:in:)`:
///   a Space with no search under way opens / closes Quick Look and is not typed; every other key is the search's. For such a
///   table the key router leaves Space alone (`viewDecidesSpace`), so the table gets to ask.
///   `ListViewController` answers below; a table view of another feature adds the same three lines.
/// - **A view with its own type-to-select** (a grid that keeps its own typed string) makes its first responder conform to
///   `TypeSelectsWithSpaces`; while `typeSelectInProgress` is true the key router leaves Space to it.
///
/// A view with no type-to-select needs nothing: Space is the key router's (`quicklook.space`).
enum QuickLookTypeSelect {
    /// Space must reach the view that has the keyboard, which decides whether it is typed or Quick Look's.
    static func viewDecidesSpace(in window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        // a view with a type-to-select of its own (X14: all four views have one) — or a view inside it (the column browser's
        // tables have the keyboard, the browser owns the typing)
        if responder is NSText { return false }  // a name being edited: a field editor has its own Space
        var view = responder as? NSView
        if view == nil, let typing = responder as? any TypeSelectsWithSpaces { return typing.typeSelectInProgress }
        while let candidate = view {
            if let typing = candidate as? any TypeSelectsWithSpaces { return typing.typeSelectInProgress }
            view = candidate.superview
        }
        // a table view type-selects by itself (a view-based one reads its cells' text): it decides when its delegate asks us.
        // An empty table has no name to type — Space is plainly Quick Look's there (the folder itself)
        guard let table = responder as? NSTableView, !(table is NSOutlineView), table.allowsTypeSelect, table.numberOfRows > 0,
            let delegate = table.delegate
        else { return false }
        return delegate.responds(to: #selector(NSTableViewDelegate.tableView(_:shouldTypeSelectFor:withCurrentSearch:)))
    }

    /// The answer to `tableView(_:shouldTypeSelectFor:withCurrentSearch:)`: false for the Space that is Quick Look's (which it
    /// then toggles for the view's window), true for every key that belongs to the search.
    static func shouldTypeSelect(for event: NSEvent, searchString: String?, in view: NSView) -> Bool {
        let modifiers = event.modifierFlags.intersection(KeyChord.relevantModifiers)
        guard QuickLookRules.spaceIsQuickLook(characters: event.charactersIgnoringModifiers, hasModifiers: !modifiers.isEmpty, typed: searchString)
        else { return true }
        if let context = (view.window?.windowController as? BrowserWindowController)?.context.commandContext() {
            CommandDispatcher.shared.run(commandID: "quicklook.toggle", in: context)
        }
        return false
    }
}

/// A first responder with a type-to-select of its own (not `NSTableView`'s): while a name is being typed, Space is part of it.
protocol TypeSelectsWithSpaces {
    var typeSelectInProgress: Bool { get }
}

extension ListViewController {
    func tableView(_ tableView: NSTableView, shouldTypeSelectFor event: NSEvent, withCurrentSearch searchString: String?) -> Bool {
        QuickLookTypeSelect.shouldTypeSelect(for: event, searchString: searchString, in: tableView)
    }
}
