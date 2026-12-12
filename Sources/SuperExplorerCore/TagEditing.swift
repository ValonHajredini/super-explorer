import Foundation

/// Pure edits of a file's tag strings (`"Red\n6"`). Every entry the edit does not concern stays verbatim — colour index
/// and all — so tagging one thing never rewrites another tag.
public enum TagEdit {
    /// `raws` with `tag` added (nothing happens when a tag of that name is already there; the new entry carries `tag`'s colour).
    public static func adding(_ tag: FinderTag, to raws: [String]) -> [String] {
        guard !contains(tag.name, in: raws) else { return raws }
        return raws + [TagCodec.raw(tag)]
    }

    /// `raws` without the tags called `name` (every spelling of it).
    public static func removing(_ name: String, from raws: [String]) -> [String] {
        raws.filter { !TagNames.same(TagCodec.name(ofRaw: $0), name) }
    }

    public static func contains(_ name: String, in raws: [String]) -> Bool {
        raws.contains { TagNames.same(TagCodec.name(ofRaw: $0), name) }
    }

    /// `raws` made to hold exactly the tags `wanted` (a set of names, in this order): the entries already there keep their
    /// strings and their place, the ones that are not wanted go, the new ones are appended with the colour `color(name)` says.
    public static func making(_ raws: [String], hold wanted: [String], color: (String) -> TagColor) -> [String] {
        var out = raws.filter { raw in wanted.contains { TagNames.same($0, TagCodec.name(ofRaw: raw)) } }
        for name in wanted where !contains(name, in: out) { out.append(TagCodec.raw(FinderTag(name: name, color: color(name)))) }
        return out
    }
}

/// How many of the selected items wear a tag: what decides a menu line's checkmark (all), its dash (some) or nothing.
public enum TagCoverage: Sendable, Equatable {
    case none, some, all

    /// Does every / some / none of `selection` (one tag list per item) hold a tag called `name`? An empty selection is `.none`.
    public static func of(_ name: String, in selection: [[FinderTag]]) -> TagCoverage {
        guard !selection.isEmpty else { return .none }
        let has = selection.filter { tags in tags.contains { TagNames.same($0.name, name) } }.count
        if has == 0 { return .none }
        return has == selection.count ? .all : .some
    }

    /// The same when the tags of some items are not known (`nil`: a huge selection whose tags were not all read): never `.all`
    /// then — the line that takes a tag off every item is offered only while every item is KNOWN to wear it; with unknowns
    /// choosing it adds the tag (harmless to the items that have it). Known items that have it make it `.some`.
    public static func of(_ name: String, inPartlyKnown selection: [[FinderTag]?]) -> TagCoverage {
        let known = selection.compactMap { $0 }
        if known.count == selection.count { return of(name, in: known) }
        return of(name, in: known) == .none ? .none : .some
    }

    /// What choosing the line does: add the tag unless every item has it already, in which case take it off ("some" adds, as Finder).
    public var choosing: Bool { self != .all }
}

/// What the "Tags…" field offers while the user types.
public enum TagSuggestions {
    /// The tags whose name contains what was typed, names that start with it first; everything when nothing was typed.
    public static func matching(_ typed: String, in list: [FinderTag]) -> [FinderTag] {
        let needle = TagNames.fold(TagNames.clean(typed) ?? "")
        guard !needle.isEmpty else { return list }
        var starts: [FinderTag] = []
        var contains: [FinderTag] = []
        for tag in list {
            let name = TagNames.fold(tag.name)
            if name.hasPrefix(needle) { starts.append(tag) } else if name.contains(needle) { contains.append(tag) }
        }
        return starts + contains
    }

    /// The tag Return adds for `typed`: the listed tag of that name (it keeps its colour) or a new one with no colour.
    public static func tagToAdd(_ typed: String, in list: [FinderTag]) -> FinderTag? {
        guard let name = TagNames.clean(typed) else { return nil }
        if let known = list.first(where: { TagNames.same($0.name, name) }) { return known }
        return FinderTag(name: name, color: .none)
    }
}

/// The rows of the sidebar's Tags section.
public enum TagSidebar {
    /// Finder lists at most this many tags by name besides the colours.
    public static let maxNamed = 12

    /// The seven standard colours first — in the order of Finder's own favourite list when it names them, else Finder's default order —,
    /// then the other tags of Finder's favourites, then the named tags in use (most files first, then by name), no name twice.
    public static func rows(
        standard: StandardTags, favouriteNames: [String], inUse: [(name: String, count: Int)], color: (String) -> TagColor
    ) -> [FinderTag] {
        var rows: [FinderTag] = []
        func has(_ name: String) -> Bool { rows.contains { TagNames.same($0.name, name) } }

        // the standard colours, in the favourites' order where they appear there
        var ordered: [FinderTag] = []
        for name in favouriteNames {
            let std = standard.color(named: name)
            if std != .none, !ordered.contains(where: { $0.color == std }) { ordered.append(FinderTag(name: standard.names[std.rawValue], color: std)) }
        }
        for tag in standard.tags where !ordered.contains(where: { $0.color == tag.color }) { ordered.append(tag) }
        rows = ordered

        var named = 0
        for name in favouriteNames where !name.isEmpty && !has(name) && named < maxNamed {
            rows.append(FinderTag(name: name, color: color(name)))
            named += 1
        }
        let rest = inUse.filter { !$0.name.isEmpty }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        for entry in rest where !has(entry.name) && named < maxNamed {
            rows.append(FinderTag(name: entry.name, color: color(entry.name)))
            named += 1
        }
        return rows
    }
}

/// Why the tags of an item could not be written, in the words the sheet uses (`TagAlerts`). The app finds the reason after the write
/// failed (`volumeIsReadOnly`, `isUserImmutable`), so it costs nothing while writes succeed.
public enum TagWriteFailure: Sendable, Equatable {
    /// The item is on a disk that cannot be written to (a read-only volume, a disk image mounted read-only, a locked SD card).
    case readOnlyVolume(volume: String)
    /// The item is locked (Get Info ▸ Locked).
    case locked
    /// Anything else: no permission, a disk that keeps no extended attributes, an item that went away.
    case other

    /// The sheet's title and detail for these failed items (`names` and `reasons` in the same order, at least one).
    public static func message(names: [String], reasons: [TagWriteFailure]) -> (title: String, detail: String) {
        let title =
            names.count == 1
            ? String(localized: "The tags of “\(names[0])” can’t be changed.")
            : String(localized: "The tags of \(names.count) items can’t be changed.")
        let detail: String
        let same = reasons.allSatisfy { $0 == reasons.first }
        switch (same ? reasons.first : nil) ?? .other {
        case .readOnlyVolume(let volume) where same:
            detail =
                names.count == 1
                ? String(localized: "“\(names[0])” is on “\(volume)”, a disk that can’t be written to.")
                : String(localized: "They are on “\(volume)”, a disk that can’t be written to.")
        case .locked where same:
            detail =
                names.count == 1
                ? String(localized: "“\(names[0])” is locked. Unlock it in Get Info to change its tags.")
                : String(localized: "They are locked. Unlock them in Get Info to change their tags.")
        default:
            detail = String(localized: "You may not have permission to change them, or their disk can’t keep tags.")
        }
        return (title, detail)
    }
}
