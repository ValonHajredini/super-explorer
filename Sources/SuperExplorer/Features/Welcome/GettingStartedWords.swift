import Foundation
import SuperExplorerCore

/// What the checklist and its tips say for each line. Shortcuts are read from the registered commands (`WelcomeShortcuts`), never typed twice.
@MainActor
enum GettingStartedWords {
    static func title(_ item: GettingStartedItem) -> String {
        switch item {
        case .typePath: String(localized: "Type a path")
        case .search: String(localized: "Search this folder")
        case .quickLook: String(localized: "Look at a file with Quick Look")
        case .twoPanes: String(localized: "Open two folders side by side")
        case .dropStack: String(localized: "Collect a file in the Drop Stack")
        case .palette: String(localized: "Open the command palette")
        }
    }

    /// The key cap at the right of the line (the Drop Stack has no key).
    static func shortcut(_ item: GettingStartedItem) -> String? {
        switch item {
        case .typePath: WelcomeShortcuts.addressBar
        case .search: WelcomeShortcuts.search
        case .quickLook: WelcomeShortcuts.quickLook
        case .twoPanes: WelcomeShortcuts.twoPanes
        case .dropStack: nil
        case .palette: WelcomeShortcuts.palette
        }
    }

    /// The tip's heading: the control it points at.
    static func tipTitle(_ item: GettingStartedItem) -> String {
        switch item {
        case .typePath: String(localized: "Address bar")
        case .search: String(localized: "Search")
        case .quickLook: String(localized: "Quick Look")
        case .twoPanes: String(localized: "Panes")
        case .dropStack: String(localized: "Drop Stack")
        case .palette: String(localized: "Command palette")
        }
    }

    /// One sentence, with the real shortcut in it (and a sentence without it when the command has none).
    static func tipText(_ item: GettingStartedItem) -> String {
        switch item {
        case .typePath:
            if let key = shortcut(.typePath) { return String(localized: "Click its empty part, or press \(key), and type a path.") }
            return String(localized: "Click its empty part and type a path.")
        case .search:
            if let key = shortcut(.search) { return String(localized: "Click here or press \(key). It looks in this folder and below.") }
            return String(localized: "Click here. It looks in this folder and below.")
        case .quickLook:
            return String(localized: "Select a file and press Space. Press Space again to close it.")
        case .twoPanes:
            if let key = shortcut(.twoPanes) { return String(localized: "Choose two panes here, or press \(key).") }
            return String(localized: "Choose two panes here.")
        case .dropStack:
            return String(localized: "Drag a file onto this card. Then go to another folder and drag more.")
        case .palette:
            return String(localized: "Type a few letters to run any command.")
        }
    }

    static var allDone: String { String(localized: "You know your way around.") }
}
