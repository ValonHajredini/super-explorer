import AppKit
import SuperExplorerCore
import SwiftUI

// The typed contribution points (Hap's "slots"). A feature adds files in `Features/<Name>/` and, from its
// `Feature.register(in:)`, calls `app.<point>.add(...)`. Nothing central is edited.

// MARK: sidebar

/// A small borderless button at the trailing edge of a sidebar row (Locations' eject button). Rows with one are no
/// button themselves: the row still navigates, the accessory runs `action`.
struct SidebarAccessory {
    /// SF Symbol.
    var symbol: String
    /// VoiceOver label and tooltip ("Eject Samsung T7").
    var label: String
    /// `sidebar.eject:<path>` — the test API for the button.
    var identifier: String
    var action: @MainActor (WindowContext) -> Void
}

/// One entry of a sidebar row's context menu (Remove from Sidebar, Eject…).
struct SidebarMenuItem: Identifiable {
    var id: String
    var title: String
    var run: @MainActor (WindowContext) -> Void
}

/// One row of a sidebar section.
struct SidebarItem: Identifiable {
    let id: String
    var title: String
    /// An SF Symbol name (preferred: it follows System Settings ▸ Appearance ▸ Sidebar icon size and the accent colour).
    var symbol: String?
    /// A bitmap icon, for rows whose picture is not a symbol (a volume, an app). Prefer `symbol`.
    var icon: NSImage?
    /// Clicking navigates the active pane here, and the row is highlighted while the pane is exactly here.
    /// **This is also the folder a drop on the row means** — see `SidebarDropSeam`.
    var url: URL?
    var trailingText: String?
    /// Runs instead of navigating (a tag, a group…).
    var activate: (@MainActor (WindowContext) -> Void)?
    /// `sidebar:<path>` for a folder row.
    var accessibilityID: String
    /// Dimmed: the folder is gone (a pin whose folder was deleted, a drive that is not plugged in).
    var isDimmed: Bool
    /// Tooltip.
    var help: String?
    var accessory: SidebarAccessory?
    /// The row's right-click menu (empty = none).
    var menu: [SidebarMenuItem]
    /// A colour for the row's symbol (Tags: the tag's colour) — a system colour; the system keeps it when the row is selected.
    /// `nil` = the sidebar's usual tint (follows the accent colour).
    var tint: NSColor?
    /// Highlighted as the current row although it names no folder the pane is in (S1: the "Results by folder" filter in use).
    /// Wins over the row whose `url` is the pane's folder.
    var isCurrent = false
    /// NB11: files dropped ON a row that names no folder (`url == nil`) are this delegate's. The row lights the way the system lights a
    /// drop target while the delegate accepts, and does nothing for a delegate that refuses. A row with a `url` keeps D1's folder drop
    /// (`SidebarDropSeam`): this field is never looked at for it.
    var fileDrop: (@MainActor (WindowContext) -> any DropDelegate)?
    /// NB11: read in the row's body (an `@Observable` keeps it live): the row wears the accent frame while a drag that `fileDrop` would take is over it.
    var isDropTarget: (@MainActor () -> Bool)?

    init(
        id: String, title: String, symbol: String? = nil, icon: NSImage? = nil, url: URL? = nil, trailingText: String? = nil,
        accessibilityID: String? = nil, activate: (@MainActor (WindowContext) -> Void)? = nil,
        isDimmed: Bool = false, help: String? = nil, accessory: SidebarAccessory? = nil, menu: [SidebarMenuItem] = [],
        tint: NSColor? = nil, isCurrent: Bool = false, fileDrop: (@MainActor (WindowContext) -> any DropDelegate)? = nil,
        isDropTarget: (@MainActor () -> Bool)? = nil
    ) {
        self.id = id
        self.title = title
        self.symbol = symbol
        self.icon = icon
        self.url = url
        self.trailingText = trailingText
        self.activate = activate
        self.accessibilityID = accessibilityID ?? (url.map { "sidebar:\($0.path)" } ?? "sidebar-item:\(id)")
        self.isDimmed = isDimmed
        self.help = help
        self.accessory = accessory
        self.menu = menu
        self.tint = tint
        self.isCurrent = isCurrent
        self.fileDrop = fileDrop
        self.isDropTarget = isDropTarget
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
    /// Section header ("Favorites"); `nil` = no header. A section with a header collapses (Finder's "Hide" / "Show" on
    /// hover) and remembers it.
    var title: String?
    var placement: Placement = .list
    var content: Content
    /// The user dragged rows to a new place (`List`'s `onMove`: the rows at these offsets go before the row that is at the
    /// destination now). nil = the rows cannot be reordered.
    var reorder: (@MainActor (IndexSet, Int) -> Void)?
    /// Files or folders were dropped BETWEEN the rows, at this index (0 = above the first row). nil = nothing can be
    /// dropped between the rows. A drop ON a row is `SidebarDropSeam`'s.
    var dropURLs: (@MainActor ([URL], Int, WindowContext) -> Void)?
    /// What an empty section says ("Drag folders here").
    var emptyHint: String?
    /// The whole section — header included — is left out while it has no rows (S1's "Results by folder", there only while a search
    /// has hits in subfolders). Ignored when `emptyHint` is set.
    var hidesWhenEmpty = false
    /// The user turned the section off (View ▸ Hide Drop Stack): it is left out altogether. Read inside the SwiftUI body, so an
    /// `@Observable` behind it keeps the sidebar current.
    var isOff: (@MainActor () -> Bool)?

    /// The section is in the sidebar right now (one that is off, or a `hidesWhenEmpty` section without rows, is not). Whoever maps
    /// sections to the outline's header rows must skip the ones that are not.
    func isShown(in context: WindowContext) -> Bool {
        if isOff?() == true { return false }
        guard hidesWhenEmpty, emptyHint == nil, case .items(let make) = content else { return true }
        return !make(context).isEmpty
    }
}

// MARK: toolbar

struct ToolbarItemContribution: Contribution {
    enum Placement {
        /// Leading, before the title (back / forward).
        case navigation
        /// Between the navigation items and the address bar, at the sidebar's edge (the sidebar button).
        case sidebar
        /// Taking the width left over (the address bar).
        case address
        /// After the title, flexible space then trailing items (view switch, search).
        case trailing
        /// At the far right, over the inspector (the preview pane's toggle); a tracking separator keeps these above the pane.
        case inspector
    }
    let id: String
    var order: Int
    var placement: Placement
    /// Text for the "customize toolbar" palette and accessibility.
    var label: String
    /// Which items a window too narrow for all of them moves into the overflow menu first (the lowest).
    var priority: NSToolbarItem.VisibilityPriority = .high
    /// Builds the item. Its `itemIdentifier` must be `id`. An item (or group sub-item) whose identifier is a command id
    /// is enabled / disabled from that command's `when`.
    var make: @MainActor (WindowContext) -> NSToolbarItem
    /// Called (inside an observation loop) after the item exists and whenever the model it reads changes: update
    /// selection / enabled state here. Command-id items are enabled from the command's `when` without this.
    var refresh: (@MainActor (NSToolbarItem, WindowContext) -> Void)?
}

// MARK: pane gestures (swipe between pages)

/// A trackpad gesture a pane's view did not use itself reaches the pane (`PaneViewController`), which offers it to these in
/// order until one takes it. The swipe-between-pages gesture is the one so far (Navigation).
struct PaneGestureContribution: Contribution {
    let id: String
    var order: Int = 100
    /// Does this want the scroll gestures on `axis` a scroll view could not use (it is already at the edge, or cannot scroll
    /// that way)? AppKit forwards them up the responder chain only when something above says yes.
    var wantsScrollEvents: @MainActor (NSEvent.GestureAxis) -> Bool = { _ in false }
    /// A scroll event nobody below took. Return whether it was taken.
    var scrollWheel: (@MainActor (PaneContext, NSEvent) -> Bool)?
    /// A `swipe(with:)` event (the three-finger swipe, when macOS is set to swipe between pages with three fingers).
    var swipe: (@MainActor (PaneContext, NSEvent) -> Bool)?
}

// MARK: bottom bars (the path bar)

/// A bar at the bottom of the window, just ABOVE the status bar (where Finder has its path bar): a bottom accessory of the content
/// area, so the system draws its glass / scroll-edge effect and insets the list above it. The controller manages its own
/// visibility with `isHidden`: a hidden bar takes no room.
struct BottomBarContribution: Contribution {
    let id: String
    var order: Int
    var make: @MainActor (WindowContext) -> BottomBarViewController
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
    /// A second way to match, for a condition that lives outside `PaneState` — it also sees the pane's window and so its
    /// `PaneEntries` (R1: an unreadable folder). It runs inside the pane's observation, so what it reads of an `@Observable` re-runs it.
    var matches: (@MainActor (PaneContext) -> Bool)? = nil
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

// MARK: inspector (the pane docked at the window's right edge)

/// A pane docked at the right edge of the window as a native **inspector** split item (`NSSplitViewItem(inspectorWithViewController:)`:
/// the system's glass and full-height look). The preview pane is the only one so far. The shell adds one item per contribution, in `order`;
/// the controller manages its own width, collapsing and persistence (`splitViewItem` tells it which item it sits in).
struct InspectorContribution: Contribution {
    let id: String
    var order: Int = 100
    var make: @MainActor (WindowContext) -> NSViewController
}

/// What an inspector's view controller adopts to manage its own split item: the shell calls `attached` right after
/// `addSplitViewItem` (before the window is shown), so the controller can collapse, size and watch the item.
@MainActor
protocol InspectorHosting: AnyObject {
    func attached(to item: NSSplitViewItem, in split: NSSplitViewController)
    /// The user is dragging the window's edge: it would be `width` wide (now `current`). Before AppKit holds the window at the least
    /// its content allows, an inspector that does not fit can step aside.
    func windowWillResize(toWidth width: CGFloat, from current: CGFloat)
}

extension InspectorHosting {
    func windowWillResize(toWidth width: CGFloat, from current: CGFloat) {}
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
    /// Items of the same group are adjacent; groups are separated by a divider (see CLAUDE.md for the group numbers, `ContextMenuGroup`).
    var group: Int
    var title: @MainActor (CommandContext) -> String
    /// Is the item in the menu at all?
    var when: (@MainActor (CommandContext) -> Bool)?
    var checked: (@MainActor (CommandContext) -> Bool)?
    var accelerator: KeyChord?
    var run: @MainActor (CommandContext) -> Void
    /// An SF Symbol for the line. Whether it shows is the system's call (macOS 27 hides menu item images by default).
    var symbol: String?
    /// In the menu but dimmed while this says no (default: enabled).
    var enabled: (@MainActor (CommandContext) -> Bool)?
    /// The id of the item this one replaces while ⌥ is held (Copy → Copy as Pathname): it sits right behind it, whatever its own
    /// group and order.
    var alternateOf: String?
    /// Instead of `title` / `run`: the lines (submenus, several flat lines, ready-made native items) — see `ContextMenuLine`.
    var lines: (@MainActor (CommandContext) -> [ContextMenuLine])?
}

/// Sheets, modals, Quick Look: a view controller added over the window's content. It manages its own visibility.
struct OverlayContribution: Contribution {
    let id: String
    var order: Int = 100
    var make: @MainActor (WindowContext) -> NSViewController
}

// MARK: folder actions

/// An action on a folder that is not the pane's folder or its selection: a path-bar crumb, later a sidebar row. Its menu
/// line shows wherever a folder's menu is built (`FolderMenuBuilder`). Orders below `openBlockEnd` are the open block (Open 10,
/// Open in New Tab 20, Open in New Window 30); a divider separates it from the rest (Copy Path 90).
struct FolderActionContribution: Contribution {
    static let openBlockEnd = 50

    let id: String
    var order: Int
    var title: @MainActor (URL) -> String
    var when: (@MainActor (URL, WindowContext) -> Bool)?
    var run: @MainActor (URL, WindowContext) -> Void
}

// MARK: title bar

/// A view at the right end of the title bar's tab row (the update capsule, X19). Every window's strip makes its own instance; the view
/// hides itself with `isHidden` when it has nothing to say (it then takes no room) and sets `superview?.needsLayout = true` when its
/// size changes. Tabs shrink to leave it room; the rest of the row still drags the window.
struct TitleBarItemContribution: Contribution {
    let id: String
    var order: Int = 100
    var make: @MainActor (WindowContext) -> NSView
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
    /// Runs each time the window is shown (a pane that reads the disk looks again).
    var willShow: (@MainActor () -> Void)?
}
