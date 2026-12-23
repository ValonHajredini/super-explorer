import Foundation

/// Rewrites a saved toolbar item list when a toolbar item was replaced by another (X25: the view switch and the layout switch became
/// the one View and layout pull-down). AppKit restores the user's customised item list from the defaults and asks the delegate for
/// each identifier; one the delegate no longer knows is dropped, so a user who customised the toolbar would end up with neither the old
/// control nor the new one. The list is kept as the user arranged it; only the old items are swapped for the new one.
public enum ToolbarConfigMigration {
    /// The identifiers of the items X25 replaced, and the identifier of the item that replaces them.
    public static let viewAndLayoutOld = ["view-switch", "split-switch"]
    public static let viewAndLayoutNew = "view-layout"

    /// The list with the first of `old` replaced by `new` and the others dropped; `nil` when the list holds none of `old` (nothing to do).
    /// A list that already holds `new` just loses the old ones (an app that went back and forth between versions).
    public static func replacing(_ identifiers: [String], old: [String], with new: String) -> [String]? {
        guard identifiers.contains(where: old.contains) else { return nil }
        var result: [String] = []
        var placed = identifiers.contains(new)
        for id in identifiers {
            if old.contains(id) {
                if !placed {
                    result.append(new)
                    placed = true
                }
            } else {
                result.append(id)
            }
        }
        return result
    }

    /// The X25 rewrite.
    public static func viewAndLayout(_ identifiers: [String]) -> [String]? {
        replacing(identifiers, old: viewAndLayoutOld, with: viewAndLayoutNew)
    }

    /// The system's sidebar item, and the app's own that replaced it (TB5: it stands right in front of the address bar).
    public static let systemSidebarToggle = "NSToolbarToggleSidebarItem"
    public static let sidebarToggle = "sidebar.toggle"

    /// The TB5 rewrite: the same place in the list (navigational items are drawn before it wherever they are).
    public static func sidebarButton(_ identifiers: [String]) -> [String]? {
        replacing(identifiers, old: [systemSidebarToggle], with: sidebarToggle)
    }

    /// AppKit's saved configuration (`NSToolbar Configuration <identifier>` in the defaults) with the item lists rewritten. `nil` = unchanged.
    /// `TB Item Identifiers` is the list the user sees; `TB Default Item Identifiers` is the delegate's default list AppKit saved beside it.
    public static func migrate(configuration: [String: Any]) -> [String: Any]? {
        var changed = false
        var result = configuration
        for key in ["TB Item Identifiers", "TB Default Item Identifiers"] {
            guard let list = configuration[key] as? [String] else { continue }
            let views = viewAndLayout(list) ?? list
            let rewritten = sidebarButton(views) ?? views
            guard rewritten != list else { continue }
            result[key] = rewritten
            changed = true
        }
        return changed ? result : nil
    }
}
