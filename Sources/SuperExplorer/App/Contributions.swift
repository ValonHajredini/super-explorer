import AppKit
import SuperExplorerCore
import SwiftUI

// The typed contribution points (Hap's "slots"). A feature adds files in `Features/<Name>/` and, from its
// `Feature.register(in:)`, calls `app.<point>.add(...)`. Nothing central is edited.

// MARK: sidebar

/// One row of a sidebar section.
struct SidebarItem: Identifiable {
    let id: String
    var title: String
    /// An SF Symbol name (preferred: it follows System Settings ▸ Appearance ▸ Sidebar icon size and the accent colour).
    var symbol: String?
    /// A bitmap icon, for rows whose picture is not a symbol (a volume, an app). Prefer `symbol`.
    var icon: NSImage?
    /// Clicking navigates the active pane here, and the row is highlighted while the pane is exactly here.
    var url: URL?
    var trailingText: String?
    /// Runs instead of navigating (a tag, a group…).
    var activate: (@MainActor (WindowContext) -> Void)?
    /// `sidebar:<path>` for a folder row.
    var accessibilityID: String

    init(
        id: String, title: String, symbol: String? = nil, icon: NSImage? = nil, url: URL? = nil, trailingText: String? = nil,
        accessibilityID: String? = nil, activate: (@MainActor (WindowContext) -> Void)? = nil
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.icon = icon
        self.url = url
        self.trailingText = trailingText
        self.activate = activate
        self.accessibilityID = accessibilityID ?? (url.map { "sidebar:\($0.path)" } ?? "sidebar-item:\(id)")
    }
}

struct SidebarSectionContribution: Contribution, Identifiable {
    enum Placement { case list, bottom }
    enum Content {
        /// Rows. Evaluated inside the SwiftUI body, so reading an `@Observable` here keeps the sidebar current.
        case items(@MainActor (WindowContext) -> [SidebarItem])
        /// A free-form SwiftUI view (the disk card, the Drop Stack).
        case view(@MainActor (WindowContext) -> AnyView)
    }
    let id: String
    var order: Int
    /// Section header ("Favorites"); `nil` = no header.
    var title: String?
    var placement: Placement = .list
    var content: Content
}

// MARK: toolbar

struct ToolbarItemContribution: Contribution {
    enum Placement {
        /// Leading, before the title (back / forward).
        case navigation
        /// After the title, flexible space then trailing items (view switch, search).
        case trailing
    }
    let id: String
    var order: Int
    var placement: Placement
    /// Text for the "customize toolbar" palette and accessibility.
    var label: String
    /// Builds the item. Its `itemIdentifier` must be `id`. An item (or group sub-item) whose identifier is a command id
    /// is enabled / disabled from that command's `when`.
    var make: @MainActor (WindowContext) -> NSToolbarItem
    /// Called (inside an observation loop) after the item exists and whenever the model it reads changes: update
    /// selection / enabled state here. Command-id items are enabled from the command's `when` without this.
    var refresh: (@MainActor (NSToolbarItem, WindowContext) -> Void)?
}

// MARK: status bar

struct StatusItemContribution: Contribution, Identifiable {
    enum Region { case left, center, right }
    let id: String
    var order: Int
    var region: Region
    var view: @MainActor (WindowContext) -> AnyView
}

// MARK: views (list / icon / column…)

struct ViewContribution: Contribution {
    /// The `PaneState.viewMode` this view draws: `"list"`, `"icon"`, `"column"`.
    let id: String
    var order: Int
    var label: String
    var symbol: String
    /// `nil` = a placeholder (the toolbar's view switch shows it dimmed). A real contribution with the same id replaces it.
    var factory: (@MainActor (PaneContext) -> NSViewController)?
    /// The view previews the selection itself (column view), so the preview pane steps aside (Hap's `hidesPreviewPane`).
    var hidesPreviewPane = false
    /// Not offered by the view switch (the terminal pane).
    var isHidden = false

    var isPlaceholder: Bool { factory == nil }
}

/// Replaces a pane's view when `when` matches (search results). First match wins.
struct PaneOverrideContribution: Contribution {
    let id: String
    var order: Int
    var when: @MainActor (PaneState) -> Bool
    var make: @MainActor (PaneContext) -> NSViewController
}

/// A strip above the view inside a pane (the groups strip).
struct PaneTopContribution: Contribution {
    let id: String
    var order: Int
    var make: @MainActor (PaneContext) -> NSView
}

/// Narrows what list views show (groups hide the folders they hold). The returned function runs on every listing
/// change; `nil` = no filter for this pane.
struct EntryFilterContribution: Contribution {
    let id: String
    var order: Int
    var filter: @MainActor (PaneState) -> (@MainActor ([FileEntry]) -> [FileEntry])?
}

// MARK: preview, context menu, overlays

/// Renders the preview of a single selection; the highest `match` score wins, 0 = no.
struct PreviewRendererContribution: Contribution {
    let id: String
    var order: Int = 100
    var match: @MainActor (FileEntry) -> Int
    var make: @MainActor (FileEntry) -> NSViewController
}

struct ContextMenuContribution: Contribution {
    let id: String
    var order: Int
    /// Items of the same group are adjacent; groups are separated by a divider (see CLAUDE.md for the group numbers).
    var group: Int
    var title: @MainActor (CommandContext) -> String
    var when: (@MainActor (CommandContext) -> Bool)?
    var checked: (@MainActor (CommandContext) -> Bool)?
    var accelerator: KeyChord?
    var run: @MainActor (CommandContext) -> Void
}

/// Sheets, modals, Quick Look: a view controller added over the window's content. It manages its own visibility.
struct OverlayContribution: Contribution {
    let id: String
    var order: Int = 100
    var make: @MainActor (WindowContext) -> NSViewController
}

// MARK: test driver

/// What a feature adds to the test driver's `state` answer (`features.<id>`). Return JSON-compatible values only:
/// `[String: Any]`, `[Any]`, `String`, `Int`, `Double`, `Bool`.
struct TestStateContribution: Contribution {
    let id: String
    var order: Int = 100
    var provide: @MainActor () -> Any
}

// MARK: settings

/// One tab of the Settings window (⌘,). Each feature that has preferences adds its own; with none registered the window says so.
struct SettingsPaneContribution: Contribution {
    let id: String
    var order: Int = 100
    /// The tab's title.
    var title: String
    /// SF Symbol of the tab.
    var symbol: String
    var view: @MainActor () -> AnyView
}
