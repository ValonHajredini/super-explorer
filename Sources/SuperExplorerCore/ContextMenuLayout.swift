import Foundation

/// The order and grouping of the right-click menu, as pure data: items sorted by group then order (ties keep registration order),
/// a divider between two groups, never one at the top or bottom, and an ⌥ alternate glued right behind the item it replaces.
///
/// The group numbers are Finder's blocks (what a feature puts its item in — see `ContextMenuGroup`).
public enum ContextMenuLayout {
    public struct Item: Equatable, Sendable {
        public var id: String
        public var group: Int
        public var order: Int
        /// The id of the item this one stands in for while ⌥ is held: it sits directly behind it, whatever its own group / order,
        /// and is dropped when that item is not in the menu.
        public var alternateOf: String?

        public init(id: String, group: Int, order: Int, alternateOf: String? = nil) {
            self.id = id
            self.group = group
            self.order = order
            self.alternateOf = alternateOf
        }
    }

    public enum Slot: Equatable, Sendable {
        case item(String)
        case separator
    }

    /// `items` in registration order → the menu's slots, top to bottom.
    public static func arrange(_ items: [Item]) -> [Slot] {
        let indexed = items.enumerated()
        let primaries = indexed.filter { $0.element.alternateOf == nil }
            .sorted { a, b in
                if a.element.group != b.element.group { return a.element.group < b.element.group }
                if a.element.order != b.element.order { return a.element.order < b.element.order }
                return a.offset < b.offset
            }
        var slots: [Slot] = []
        var lastGroup: Int?
        for (_, primary) in primaries {
            if let last = lastGroup, last != primary.group { slots.append(.separator) }
            lastGroup = primary.group
            slots.append(.item(primary.id))
            for alternate in items where alternate.alternateOf == primary.id { slots.append(.item(alternate.id)) }
        }
        return slots
    }
}

/// Finder's blocks of the right-click menu, top to bottom. A feature picks the block its item belongs to rather than inventing
/// one; the numbers leave room between the blocks.
public enum ContextMenuGroup {
    /// Open, Open With ▸, Open in New Tab / Window, Show Package Contents, Show Original.
    public static let open = 1
    /// Move to Trash — Finder keeps it in the top block, right under Open.
    public static let trash = 6
    /// New Folder / New Text File / New Markdown File — the background menu only.
    public static let new = 10
    /// Get Info, Rename, Compress, Duplicate, Make Alias, Quick Look (`order` 1…6 in that order).
    public static let file = 20
    /// Copy, Copy as Pathname (⌥), Cut, Paste, Share ▸.
    public static let clipboard = 30
    /// Hap's own extras: Add to Drop Stack / Favorites, New group, Set apps…, Open Terminal Here.
    public static let extras = 40
    /// The background menu's view options: as Icons / List / Columns, Sort By ▸, Show View Options.
    public static let view = 50
    /// Tags ▸ — the colours and "Tags…" (T1's).
    public static let tags = 60
    // (The Services that apply come after the last block: AppKit appends them itself when the menu opens — no group, no contribution.)
}
