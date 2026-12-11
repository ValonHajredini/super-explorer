import Foundation

/// The columns the details list can show — Finder's list-view columns that a listing can fill (Version and Comments need
/// Spotlight; Tags waits for the tags story and is an empty column until then).
public enum ListColumnID: String, CaseIterable, Codable, Sendable {
    case name
    /// `date` (not `dateModified`) keeps the identifier the first version of the list gave the column.
    case date
    case created, opened, added, kind, size, tags

    /// Finder's own wording ("Date Modified", "Date Last Opened"…).
    public var title: String {
        switch self {
        case .name: return String(localized: "Name")
        case .date: return String(localized: "Date Modified")
        case .created: return String(localized: "Date Created")
        case .opened: return String(localized: "Date Last Opened")
        case .added: return String(localized: "Date Added")
        case .kind: return String(localized: "Kind")
        case .size: return String(localized: "Size")
        case .tags: return String(localized: "Tags")
        }
    }

    /// What clicking the header sorts by (`nil`: tags cannot be sorted yet).
    public var sortKey: SortKey? {
        switch self {
        case .name: return .name
        case .date: return .dateModified
        case .created: return .dateCreated
        case .opened: return .dateLastOpened
        case .added: return .dateAdded
        case .kind: return .kind
        case .size: return .size
        case .tags: return nil
        }
    }

    public init?(sortKey: SortKey) {
        guard let column = Self.allCases.first(where: { $0.sortKey == sortKey }) else { return nil }
        self = column
    }

    /// Numbers read best against the right edge.
    public var isRightAligned: Bool { self == .size }
    /// The name is the one column that is always there.
    public var canHide: Bool { self != .name }

    /// The lines of the header's right-click menu, in the order Finder lists them (Size before Kind, whatever order the columns
    /// stand in). Name is not in it: Finder offers no way to hide the name, so it offers no line for it either.
    public static let headerMenu: [ListColumnID] = [.date, .created, .opened, .added, .size, .kind, .tags]

    public var defaultWidth: Double {
        switch self {
        case .name: return 360
        case .date, .created, .opened, .added: return 170
        case .kind: return 120
        case .size: return 90
        case .tags: return 110
        }
    }

    public var minWidth: Double {
        switch self {
        case .name: return 200
        case .date, .created, .opened, .added: return 100
        case .kind: return 80
        case .size: return 60
        case .tags: return 60
        }
    }

    /// Shown the first time anyone opens a folder: the Main artboard's four columns.
    public static let defaultVisible: Set<ListColumnID> = [.name, .date, .kind, .size]
}

/// Which columns a list shows, in which order and how wide. A pure value so the rules — the name stays first and visible, an
/// unknown column in a settings file is dropped, a new column shows up at the end — are unit-tested.
public struct ListColumnLayout: Sendable {
    /// Every column, in display order (hidden ones keep their place, so showing one again puts it back).
    public var order: [ListColumnID]
    public var hidden: Set<ListColumnID>
    public var widths: [ListColumnID: Double]

    public init(order: [ListColumnID]? = nil, hidden: Set<ListColumnID>? = nil, widths: [ListColumnID: Double] = [:]) {
        self.order = order ?? ListColumnID.allCases
        self.hidden = hidden ?? Set(ListColumnID.allCases).subtracting(ListColumnID.defaultVisible)
        self.widths = widths
        normalize()
    }

    public static let `default` = ListColumnLayout()

    /// Two layouts are the same when they show the same columns in the same order at the same widths — a width nobody set and
    /// the column's default width are the same width.
    public static func == (a: ListColumnLayout, b: ListColumnLayout) -> Bool {
        a.order == b.order && a.hidden == b.hidden && ListColumnID.allCases.allSatisfy { a.width(of: $0) == b.width(of: $0) }
    }

    public func isVisible(_ column: ListColumnID) -> Bool { !hidden.contains(column) }
    public var visibleColumns: [ListColumnID] { order.filter(isVisible) }
    public func width(of column: ListColumnID) -> Double { max(column.minWidth, widths[column] ?? column.defaultWidth) }

    /// Show or hide a column; the name cannot be hidden.
    public mutating func setVisible(_ visible: Bool, _ column: ListColumnID) {
        guard column.canHide else { return }
        if visible { hidden.remove(column) } else { hidden.insert(column) }
    }

    public mutating func setWidth(_ width: Double, of column: ListColumnID) {
        widths[column] = max(column.minWidth, width.rounded())
    }

    /// Put `column` at position `index` of the whole order (the name stays first).
    public mutating func move(_ column: ListColumnID, to index: Int) {
        guard column != .name, let from = order.firstIndex(of: column) else { return }
        order.remove(at: from)
        order.insert(column, at: max(1, min(order.count, index)))
    }

    /// The same layout once the visible columns were rearranged to `visibleOrder` (what the user sees after a drag): hidden
    /// columns keep their slot between the visible ones.
    public mutating func reorderVisible(_ visibleOrder: [ListColumnID]) {
        var queue = visibleOrder.filter { order.contains($0) && !hidden.contains($0) }[...]
        order = order.map { hidden.contains($0) ? $0 : (queue.popFirst() ?? $0) }
        normalize()
    }

    /// May the user drag the column at table position `from` to position `to`? The table holds every column (hidden ones too)
    /// followed by one blank filler: the name never moves and nothing goes in front of it or behind the filler.
    public static func allowsMove(from: Int, to: Int, columnCount: Int) -> Bool {
        let filler = columnCount - 1
        return from > 0 && to > 0 && from < filler && to < filler
    }

    /// The name first, every column exactly once, the name never hidden, no width below a column's minimum.
    public mutating func normalize() {
        var seen = Set<ListColumnID>()
        order = order.filter { seen.insert($0).inserted }
        for column in ListColumnID.allCases where !seen.contains(column) { order.append(column) }
        order.removeAll { $0 == .name }
        order.insert(.name, at: 0)
        hidden.remove(.name)
        widths = widths.filter { $0.value.isFinite }.mapValues { $0 }
        for (column, width) in widths { widths[column] = max(column.minWidth, min(width, 4000)) }
    }
}

extension ListColumnLayout: Equatable {}

extension ListColumnLayout: Codable {
    private enum CodingKeys: String, CodingKey { case order, hidden, widths }

    /// Stored with plain strings, and read leniently: a column this version does not know is ignored, a missing one is added.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let order = try c.decodeIfPresent([String].self, forKey: .order)?.compactMap(ListColumnID.init(rawValue:))
        let hidden = try c.decodeIfPresent([String].self, forKey: .hidden)?.compactMap(ListColumnID.init(rawValue:))
        let widths = try c.decodeIfPresent([String: Double].self, forKey: .widths) ?? [:]
        var known: [ListColumnID: Double] = [:]
        for (key, value) in widths { if let column = ListColumnID(rawValue: key) { known[column] = value } }
        self.init(order: order, hidden: hidden.map(Set.init), widths: known)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(order.map(\.rawValue), forKey: .order)
        try c.encode(hidden.map(\.rawValue).sorted(), forKey: .hidden)
        try c.encode(Dictionary(uniqueKeysWithValues: widths.map { ($0.key.rawValue, $0.value) }), forKey: .widths)
    }
}
