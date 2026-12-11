import AppKit
import Observation
import SuperExplorerCore
import SwiftUI

extension GroupColor {
    /// The system's tag colours (what Finder's tags use): they follow light / dark, Increase Contrast and the accessibility display
    /// options with no code of ours.
    var nsColor: NSColor {
        switch self {
        case .red: .systemRed
        case .orange: .systemOrange
        case .yellow: .systemYellow
        case .green: .systemGreen
        case .blue: .systemBlue
        case .purple: .systemPurple
        case .gray: .systemGray
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    /// A round dot in the group's colour for the sidebar: a symbol drawn with a palette, so it is not a template and keeps its colour.
    var dotImage: NSImage {
        let image = NSImage(systemSymbolName: "circle.fill", accessibilityDescription: title)
        let configured = image?.withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [nsColor]))
        return configured ?? NSImage()
    }
}

/// Which group a window has open, and in which of its panes. The popover's own state (the name being edited…) lives in its view; this
/// is only "open the group of this tile", so the sidebar, a menu or a test can open one without touching a view.
@Observable
final class GroupsWindowState {
    private(set) var openGroupID: String?
    private(set) var openPaneID: PaneID?
    /// The popover opens with the name ready to be typed over (a group that was just made).
    private(set) var renameOnOpen = false

    private static let states = NSMapTable<WindowContext, GroupsWindowState>.weakToStrongObjects()

    static func state(for context: WindowContext) -> GroupsWindowState {
        if let known = states.object(forKey: context) { return known }
        let made = GroupsWindowState()
        states.setObject(made, forKey: context)
        return made
    }

    private static var all: [GroupsWindowState] { states.objectEnumerator()?.allObjects.compactMap { $0 as? GroupsWindowState } ?? [] }

    /// Show this group's popover on its tile in `pane`.
    func open(_ id: String, in pane: PaneID, rename: Bool = false) {
        openGroupID = id
        openPaneID = pane
        renameOnOpen = rename
    }

    func close() {
        openGroupID = nil
        openPaneID = nil
        renameOnOpen = false
    }

    func isOpen(_ id: String, in pane: PaneID) -> Bool { openGroupID == id && openPaneID == pane }

    /// The popover took the "rename" request (it is only asked for once).
    func consumeRenameRequest() -> Bool {
        defer { renameOnOpen = false }
        return renameOnOpen
    }

    /// A group was ungrouped: no window keeps it open.
    static func groupGone(_ id: String) {
        for state in all where state.openGroupID == id { state.close() }
    }

    /// Groups went away (their folders were trashed): close any popover that showed one of them.
    static func pruneOpen(keeping ids: Set<String>) {
        for state in all { if let open = state.openGroupID, !ids.contains(open) { state.close() } }
    }
}
