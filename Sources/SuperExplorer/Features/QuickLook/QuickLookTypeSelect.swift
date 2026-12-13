import AppKit
import SuperExplorerCore

/// **Space and type-to-select.** Space is Quick Look's key — except in the middle of a name being typed: "my f…" jumps to
/// "my file.txt" in Finder, and that space must not open the panel. Only the view knows whether a type-to-select is under way:
/// since X14 every view has its own (`GridTypeSelect`: the list, the columns, the icon grid, the gallery strip), and makes the
/// view that gets the key conform to `TypeSelectsWithSpaces`; while `typeSelectInProgress` is true the key router leaves Space to it.
///
/// A view with no type-to-select needs nothing: Space is the key router's (`quicklook.space`).
enum QuickLookTypeSelect {
    /// Space must reach the view that has the keyboard, which decides whether it is typed or Quick Look's.
    static func viewDecidesSpace(in window: NSWindow?) -> Bool {
        guard let responder = window?.firstResponder else { return false }
        if responder is NSText { return false }  // a name being edited: a field editor has its own Space
        // the view that types is the first responder or one around it (the column browser's tables have the keyboard, the
        // browser owns the typing)
        var view = responder as? NSView
        if view == nil, let typing = responder as? any TypeSelectsWithSpaces { return typing.typeSelectInProgress }
        while let candidate = view {
            if let typing = candidate as? any TypeSelectsWithSpaces { return typing.typeSelectInProgress }
            view = candidate.superview
        }
        return false
    }
}

/// A view with a type-to-select of its own (`GridTypeSelect`): while a name is being typed, Space is part of it.
protocol TypeSelectsWithSpaces {
    var typeSelectInProgress: Bool { get }
}
