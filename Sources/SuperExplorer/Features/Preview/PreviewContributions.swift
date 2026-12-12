import AppKit
import SuperExplorerCore
import SwiftUI

// The contribution points the preview pane adds on top of `previewRenderers` (declared in `App/Contributions.swift`). They live
// with the feature that renders them; features that add to the pane register them from `Feature.register(in:)` like any other.

/// A line of a menu the pane pops up (Open With's applications).
struct PreviewMenuEntry {
    var title: String
    var icon: NSImage?
    var enabled = true
    /// A divider (title, icon and `run` are ignored).
    var isSeparator = false
    var run: @MainActor () -> Void

    static var separator: PreviewMenuEntry { PreviewMenuEntry(title: "", isSeparator: true, run: {}) }
}

/// A button of the preview pane. Like Finder's preview, the pane has an action area under the information; a renderer or another
/// feature adds to it here (the Drop Stack's "Add to Drop Stack", "Open With", "Copy Path"…). The bar reads in `order`:
/// Open 10 · Open With 20 · Add to Drop Stack 30 (DS1) · Copy Path 40 · Show in Finder 50 — the first ones are buttons, the
/// rest are the lines of the **More…** menu, because a 300-point pane holds three buttons.
struct PreviewActionContribution: Contribution {
    enum Placement {
        /// A button in the action area (the pane's own "Open"). Keep these few: the pane is narrow.
        case button
        /// A line of the **More…** menu next to the buttons (hidden while no action applies).
        case more
        /// A small icon button at the right of the pane's title (Open Full Size, Share) — beside the name, never over the content.
        case header
    }
    let id: String
    var order: Int = 100
    var placement: Placement = .button
    var title: String
    /// SF Symbol name (used by `.header`; shown beside the title of the others).
    var symbol: String?
    /// Applies to this selection? Evaluated inside the pane's SwiftUI body, so reading an `@Observable` keeps it live.
    /// With nothing selected (the pane shows the current folder) `ctx.selection` is empty.
    var when: (@MainActor (CommandContext) -> Bool)?
    /// A `.button` with a menu drops it under itself instead of running `run` ("Open With"); the lines are made when it is clicked.
    var menu: (@MainActor (CommandContext) -> [PreviewMenuEntry])?
    var run: @MainActor (CommandContext) -> Void = { _ in }
}

/// One Finder tag as the info row shows it: a coloured dot and its name (`color` nil = a tag without a colour).
struct PreviewTagDot: Equatable {
    var name: String
    var color: NSColor?
}

/// One row of the information list under the preview ("Created", "Where"…).
struct PreviewInfoRowContribution: Contribution {
    enum Value: Equatable {
        case text(String)
        /// A folder: shown as a link that takes the active pane there with the entry selected ("Where").
        case folder(URL)
        /// Finder tags: a dot in the tag's colour and its name, side by side ("● Red, ● Work").
        case tags([PreviewTagDot])
    }
    let id: String
    var order: Int = 100
    var label: String
    /// Rows with the same `label` collapse into the one with the highest priority that has a value for the entry: a feature
    /// replaces the pane's placeholder row (FS1's real folder size over the "--") without caring about registration order.
    var priority: Int = 0
    /// `nil` = no row for this entry. Evaluated inside the pane's SwiftUI body, so an `@Observable` it reads keeps the row live.
    var value: @MainActor (FileEntry) -> Value?
}

/// A block under the information rows and above the buttons, for what is not a label / value pair: LB1's "Apps for this folder —
/// Uses the launcher from …: Terminal, Xcode… · Set apps for a folder…". Shown for the entry the pane describes (a selected item
/// or the folder you are in), when `when` says so.
struct PreviewSectionContribution: Contribution {
    let id: String
    var order: Int = 100
    var when: (@MainActor (FileEntry) -> Bool)?
    var view: @MainActor (WindowContext, FileEntry) -> AnyView
}

extension AppRegistry {
    /// The renderer that claims `entry` with the highest score (the earlier one on a tie), or `nil` — the pane then shows its own
    /// info card. The column view's preview column and Quick Look can use the same answer.
    func bestPreviewRenderer(for entry: FileEntry) -> PreviewRendererContribution? {
        let items = previewRenderers.items
        guard let index = PreviewMatch.best(items.map { $0.match(entry) }) else { return nil }
        return items[index]
    }
}
