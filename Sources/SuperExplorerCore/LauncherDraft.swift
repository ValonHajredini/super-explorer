import Foundation

// What the setup sheet edits before Save (LB1; Hap's E6.2) — pure, so the rules of "same as the parent", "custom", override and reset
// are unit-tested and the sheet only shows them.

public struct LauncherDraft: Sendable, Equatable {
    /// `inherit` = "Same as <ancestor>" (the folder has no set of its own); `custom` = its own items.
    public enum Source: Sendable, Equatable { case inherit, custom }

    public var source: Source
    public var items: [LauncherItem]
    /// "Use in all subfolders of <folder>".
    public var inherit: Bool

    public init(source: Source, items: [LauncherItem], inherit: Bool = true) {
        self.source = source
        self.items = items
        self.inherit = inherit
    }

    /// The sheet's starting point for `folder`. A folder with its own set opens on "Custom" with that set; any other opens on
    /// "Same as <ancestor>", and the items it starts from if the user switches to "Custom" are a copy of what the ancestor (or the
    /// default) provides. `inherited` is what the "Same as …" line names.
    public static func initial(
        for folder: String, saved: [String: LauncherSet], defaultItems: [LauncherItem], home: String
    ) -> (draft: LauncherDraft, inherited: LauncherResolved) {
        let inherited = LauncherRules.inherited(for: folder, saved: saved, defaultItems: defaultItems, home: home)
        if let own = saved[LauncherKey.normalize(folder)] {
            return (LauncherDraft(source: .custom, items: own.items.map { $0.cloned() }, inherit: own.inherit), inherited)
        }
        return (LauncherDraft(source: .inherit, items: inherited.items.map { $0.cloned() }, inherit: true), inherited)
    }

    /// The saved sets after Save: "Same as …" removes the folder's own set (the reset), "Custom" writes it.
    public func applied(to saved: [String: LauncherSet], folder: String) -> [String: LauncherSet] {
        var out = saved
        let key = LauncherKey.normalize(folder)
        switch source {
        case .inherit: out[key] = nil
        case .custom: out[key] = LauncherSet(items: items, inherit: inherit)
        }
        return out
    }

    /// The first conditional item whose pattern is blank (it would never show), else nil: Save refuses it.
    public var blankPatternItem: LauncherItem? {
        source == .custom ? items.first { $0.showWhen.isBlankPattern } : nil
    }

    // MARK: editing the list

    /// The item `id` moved to where `target` is (a drag onto a row). The same array when nothing moves.
    public static func moved(_ items: [LauncherItem], id: String, to target: String) -> [LauncherItem] {
        guard let from = items.firstIndex(where: { $0.id == id }), let to = items.firstIndex(where: { $0.id == target }), from != to else { return items }
        var out = items
        let item = out.remove(at: from)
        out.insert(item, at: to)
        return out
    }

    /// The item `id` moved to `slot` of the list as it is now (a drop BETWEEN rows: 0 = above the first, `count` = below the
    /// last). `slot` counts the row that is being moved, as `NSTableView` does.
    public static func moved(_ items: [LauncherItem], id: String, toSlot slot: Int) -> [LauncherItem] {
        guard let from = items.firstIndex(where: { $0.id == id }) else { return items }
        var out = items
        let item = out.remove(at: from)
        let adjusted = slot > from ? slot - 1 : slot
        let to = max(0, min(out.count, adjusted))
        out.insert(item, at: to)
        return out.map(\.id) == items.map(\.id) ? items : out
    }

    /// The item `id` one place up (-1) or down (+1); the same array at either end.
    public static func moved(_ items: [LauncherItem], id: String, by delta: Int) -> [LauncherItem] {
        guard let from = items.firstIndex(where: { $0.id == id }) else { return items }
        let to = from + delta
        guard items.indices.contains(to) else { return items }
        return moved(items, id: id, to: items[to].id)
    }
}
