import Foundation

/// The six things the Getting Started checklist (ON2) asks the user to do, in the order it lists them.
public enum GettingStartedItem: String, CaseIterable, Codable, Sendable {
    case typePath = "type-path"
    case search
    case quickLook = "quick-look"
    case twoPanes = "two-panes"
    case dropStack = "drop-stack"
    case palette
}

/// What the checklist is doing. It starts with **Start Exploring** (never with Skip), and the user can hide it at any time.
public enum GettingStartedPhase: String, Codable, Sendable {
    /// Welcome was skipped, closed or never shown: no capsule, no ticking.
    case notStarted = "not-started"
    /// The capsule shows and lines tick when the user does the thing.
    case active
    /// "Hide Getting Started": no capsule, no ticking; Help ▸ Getting Started brings it back with what is ticked.
    case hidden
    /// All six were done and the user said "Done": the capsule is gone for good.
    case finished
}

/// The checklist's state, remembered over a relaunch (inside the `welcome` settings record). Pure: the app side only reads and changes it.
public struct GettingStartedState: Codable, Equatable, Sendable {
    public var phase: GettingStartedPhase = .notStarted
    public var ticked: Set<GettingStartedItem> = []
    /// The list opened once by itself (so the user knows where it is). It never does that again.
    public var introduced = false

    public init() {}

    private enum CodingKeys: String, CodingKey { case phase, ticked, introduced }

    /// A record from another version, or edited by hand: whatever cannot be read is its default.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        phase = (try? c.decodeIfPresent(GettingStartedPhase.self, forKey: .phase)) ?? .notStarted
        // one unknown id (a later version's line) must not lose the others
        let raw = (try? c.decodeIfPresent([String].self, forKey: .ticked)) ?? []
        ticked = Set(raw.compactMap(GettingStartedItem.init(rawValue:)))
        introduced = (try? c.decodeIfPresent(Bool.self, forKey: .introduced)) ?? false
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(phase, forKey: .phase)
        try c.encode(GettingStartedItem.allCases.filter(ticked.contains).map(\.rawValue), forKey: .ticked)
        try c.encode(introduced, forKey: .introduced)
    }

    public var doneCount: Int { ticked.count }
    public var totalCount: Int { GettingStartedItem.allCases.count }
    public var isAllDone: Bool { ticked.count == GettingStartedItem.allCases.count }
    /// Lines tick only while the checklist is in use.
    public var isTicking: Bool { phase == .active }
    /// The capsule shows while the checklist is in use.
    public var showsCapsule: Bool { phase == .active }

    /// "2 of 6 done" in the list's title line.
    public var progressText: String { String(localized: "\(doneCount) of \(totalCount) done") }
    /// "2 of 6" in the capsule.
    public var capsuleCount: String { String(localized: "\(doneCount) of \(totalCount)") }

    public func isDone(_ item: GettingStartedItem) -> Bool { ticked.contains(item) }

    /// **Start Exploring** was pressed: the capsule appears. A checklist the user hid or finished stays as they left it (Help ▸ Welcome
    /// then Start Exploring again must not bring it back; Help ▸ Getting Started does).
    public mutating func start() {
        if phase == .notStarted { phase = .active }
    }

    /// A line was done. Returns whether anything changed (a line that is ticked stays ticked; nothing ticks while the list is hidden).
    @discardableResult
    public mutating func tick(_ item: GettingStartedItem) -> Bool {
        guard isTicking, !ticked.contains(item) else { return false }
        ticked.insert(item)
        return true
    }

    /// "Hide Getting Started".
    public mutating func hide() { if phase == .active { phase = .hidden } }

    /// "Done" after the last line: the capsule goes away for good.
    public mutating func finish() { if isAllDone, phase != .notStarted { phase = .finished } }

    /// Help ▸ Getting Started: back, with what is already ticked.
    public mutating func bringBack() { phase = .active }

    /// The list opened by itself once.
    public mutating func markIntroduced() { introduced = true }
}

/// What the app looked like to the watcher at one moment: only the facts the six lines are about.
public struct GettingStartedSignals: Equatable, Sendable {
    public var isEditingPath = false
    public var isSearching = false
    public var isQuickLookOpen = false
    public var paneCount = 1
    public var dropStackCount = 0
    public var isPaletteOpen = false

    public init(
        isEditingPath: Bool = false, isSearching: Bool = false, isQuickLookOpen: Bool = false, paneCount: Int = 1, dropStackCount: Int = 0,
        isPaletteOpen: Bool = false
    ) {
        self.isEditingPath = isEditingPath
        self.isSearching = isSearching
        self.isQuickLookOpen = isQuickLookOpen
        self.paneCount = paneCount
        self.dropStackCount = dropStackCount
        self.isPaletteOpen = isPaletteOpen
    }
}

public enum GettingStartedWatch {
    /// The lines that were done between two looks. A line ticks on a **change** — editing began, a search started, the panel opened, a second
    /// pane appeared, the Drop Stack grew, the palette opened — so something that was already so when the checklist began (a window restored
    /// with two panes, a Quick Look panel left open) never ticks by itself; the user has to do it.
    public static func done(from before: GettingStartedSignals, to now: GettingStartedSignals) -> [GettingStartedItem] {
        var items: [GettingStartedItem] = []
        if !before.isEditingPath && now.isEditingPath { items.append(.typePath) }
        if !before.isSearching && now.isSearching { items.append(.search) }
        if !before.isQuickLookOpen && now.isQuickLookOpen { items.append(.quickLook) }
        if before.paneCount < 2 && now.paneCount >= 2 { items.append(.twoPanes) }
        if now.dropStackCount > before.dropStackCount { items.append(.dropStack) }
        if !before.isPaletteOpen && now.isPaletteOpen { items.append(.palette) }
        return items
    }
}
