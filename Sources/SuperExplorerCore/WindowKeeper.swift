import Foundation

/// TM9 — a running terminal program survives closing its window. The rules are pure: what closing a window does, which of the
/// put-away windows come back first, what the Dock icon does. The app side (`Features/WindowKeeper`) only orders windows in and out.
public enum WindowKeeperRules {
    /// What the red button, ⇧⌘W and ⌘W on a window's only tab do.
    public enum CloseDecision: Equatable, Sendable {
        /// The window closes: its shells end with it (nothing runs in any of them).
        case close
        /// The window is put away — ordered out, not closed — so the programs in its terminals keep running and printing.
        case putAway
    }

    /// `runningPrograms` = the shells, over every tab of the window, that have a program in the foreground (a shell resting at its
    /// prompt does not count).
    public static func closeDecision(runningPrograms: Int) -> CloseDecision {
        runningPrograms > 0 ? .putAway : .close
    }

    /// What a click on the Dock icon does.
    public enum ReopenAction: Equatable, Sendable {
        case nothing
        /// Order the put-away windows back in, in their old stacking order.
        case bringBack
        case newWindow
    }

    /// `hasVisibleWindows`: AppKit's flag; `openWindows`: browser windows that are not put away (visible or not — a minimised window
    /// counts); `putAway`: how many windows are put away. A put-away window is what the user wants back before a new, empty one.
    public static func reopenAction(hasVisibleWindows: Bool, openWindows: Int, putAway: Int) -> ReopenAction {
        guard !hasVisibleWindows || openWindows == 0 else { return .nothing }
        return putAway > 0 ? .bringBack : .newWindow
    }
}

/// The windows that are put away, each a number the app side chose (an identity it can find the window by) with how recently it was
/// in front (the registry's focus stamp: higher = more recent).
public struct PutAwayList: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var id: Int
        public var recency: Int
        public init(id: Int, recency: Int) { self.id = id; self.recency = recency }
    }

    public private(set) var entries: [Entry] = []

    public init() {}

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }
    public func contains(_ id: Int) -> Bool { entries.contains { $0.id == id } }

    /// Put `id` away (once: a window put away twice keeps its first place, the newer recency wins).
    public mutating func put(_ id: Int, recency: Int) {
        if let index = entries.firstIndex(where: { $0.id == id }) {
            entries[index].recency = max(entries[index].recency, recency)
        } else {
            entries.append(Entry(id: id, recency: recency))
        }
    }

    public mutating func remove(_ id: Int) { entries.removeAll { $0.id == id } }

    /// The order to put them back in: the one that was furthest back first, so the window that was in front ends up in front. Equal
    /// recency keeps the order they were put away in.
    public var backToFront: [Int] {
        entries.enumerated().sorted { a, b in
            a.element.recency != b.element.recency ? a.element.recency < b.element.recency : a.offset < b.offset
        }.map(\.element.id)
    }

    /// The one that was in front last: it is the key window when they come back.
    public var frontmost: Int? { backToFront.last }

    /// The Dock menu's order: the most recent first (the one the user probably wants).
    public var menuOrder: [Int] { Array(backToFront.reversed()) }
}
