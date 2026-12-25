import Foundation

/// **Desktop and Finder folders → Super Explorer (X8).** Finder cannot be replaced as the folder opener, so the app watches while
/// Finder is in front: a Finder window that appears NEW on a real folder is closed and the folder opens in Super Explorer. Everything
/// that decides is here and pure; the feature (`Features/FinderTakeover`) only knows when to ask Finder and how.
///
/// The rules of safety (`TakeoverPlanner`): only a window made AFTER the watch began is ever taken (window numbers only grow), and only
/// one that Finder lists AND the window server shows on screen right now with that same number (so a mismatch of the two numberings
/// can only ever make the app leave a window alone). A window that was already open — behind others, minimised, on another Space — is
/// never touched; a failed list, or a watch whose first list has not come back yet, takes nothing.

/// One Finder window as Finder reports it: its id and the POSIX path of the folder it shows (`nil` for Recents, AirDrop, Network…).
public struct FinderWindowInfo: Equatable, Sendable {
    public var id: Int
    public var path: String?

    public init(id: Int, path: String?) {
        self.id = id
        self.path = path
    }
}

/// Why a new Finder window was left alone.
public enum TakeoverLeave: String, Sendable, Equatable {
    /// No real folder behind the window (Recents, AirDrop, Network, a search…).
    case noFolder
    /// The Trash stays Finder's (Super Explorer may not read it).
    case trash
    /// ⌥ was held when the window appeared: the escape hatch.
    case optionHeld
    /// Super Explorer itself asked Finder for this window (Show in Finder).
    case requestedByApp
    /// An installer disk image (X15): its Finder window is the one with the arrow to Applications.
    case installerDisk
}

/// What Finder's list looks like: `id<TAB>path` lines. STRICT: one line that does not parse makes the whole answer unusable (`nil`) —
/// a list with holes in it would shrink what is known, and an unknown window must never look new.
public enum FinderWindowList {
    public static func parse(_ text: String) -> [FinderWindowInfo]? {
        var windows: [FinderWindowInfo] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard let id = parts.first.flatMap({ Int($0) }), id > 0 else { return nil }
            let path = parts.count > 1 ? String(parts[1]) : ""
            windows.append(FinderWindowInfo(id: id, path: path.isEmpty ? nil : path))
        }
        return windows
    }
}

/// What Finder answers when asked about ONE window by its id (X9): the folder the window shows, or none (`path == nil`: Recents,
/// AirDrop, Network… — and also an id that is no Finder window at all, a Get Info panel or a window that has gone again: the script
/// swallows that error, so both read the same and both stay in Finder). The script answers `ok<TAB>l,t,r,b<TAB>path` (X10: the window's
/// `bounds` — empty when Finder gave none — then the path; the older `ok<TAB>path` still reads). STRICT as the list is: anything else
/// is no answer (`nil`), and no answer takes nothing.
public struct FinderWindowAnswer: Equatable, Sendable {
    public var path: String?
    /// Where Finder says the window is, in window-server coordinates (origin top-left of the primary display, y down) — its FINAL frame
    /// (X10). The window server's own rectangle is not: Finder's window opens with the system's zoom (98 % → a spring past 100 %), and
    /// the takeover looks at it ~40 ms into that animation (measured: 914 × 434 for a window that settles at 920 × 436).
    public var bounds: SessionFrame?

    public init(path: String?, bounds: SessionFrame? = nil) {
        self.path = path
        self.bounds = bounds
    }

    public static func parse(_ text: String?) -> FinderWindowAnswer? {
        guard let text else { return nil }
        let line = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        guard parts.first == "ok" else { return nil }
        // `ok<TAB>bounds<TAB>path`: a POSIX path starts with "/", so a field of numbers (or an empty one) before another field is bounds
        if parts.count == 3, parts[1].isEmpty || parseBounds(parts[1]) != nil {
            return FinderWindowAnswer(path: parts[2].isEmpty ? nil : parts[2], bounds: parseBounds(parts[1]))
        }
        let path = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first.map(String.init) ?? ""
        return FinderWindowAnswer(path: path.isEmpty ? nil : path)
    }

    /// AppleScript's `bounds` — `left,top,right,bottom` — as a frame; `nil` unless it is four finite numbers with a positive size.
    static func parseBounds(_ text: String) -> SessionFrame? {
        let numbers = text.split(separator: ",", omittingEmptySubsequences: false).map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard numbers.count == 4, let l = numbers[0], let t = numbers[1], let r = numbers[2], let b = numbers[3] else { return nil }
        let frame = SessionFrame(x: l, y: t, width: r - l, height: b - t)
        return frame.isUsable ? frame : nil
    }
}

public enum TakeoverVerdict: Equatable, Sendable {
    case take(path: String)
    case leave(TakeoverLeave)
}

/// The Finder windows Super Explorer itself asked for (Show in Finder, Reveal): they open the folder (or the folder above an item) and
/// are not taken. Each one is expected for a short time only, and a window consumes the one it matches.
public struct ExpectedFinderPaths: Sendable, Equatable {
    /// How long a request is expected to show up as a window.
    public static let timeout: TimeInterval = 10

    private struct Entry: Sendable, Equatable {
        var path: String
        var expires: Date
    }

    private var entries: [Entry] = []

    public init() {}

    public var count: Int { entries.count }
    public var paths: [String] { entries.map(\.path) }

    /// Finder will show a window on each of these folders (the caller names the folder: for an item, the one above it).
    public mutating func expect(_ folders: [String], now: Date) {
        prune(now: now)
        for folder in folders { entries.append(Entry(path: Self.key(folder), expires: now.addingTimeInterval(Self.timeout))) }
    }

    /// Is a window on `path` one that was asked for? A match is used up.
    public mutating func consume(_ path: String, now: Date) -> Bool {
        prune(now: now)
        guard let index = entries.firstIndex(where: { $0.path == Self.key(path) }) else { return false }
        entries.remove(at: index)
        return true
    }

    public mutating func prune(now: Date) { entries.removeAll { $0.expires <= now } }

    /// "/a/b/" and "/a/b" are the same folder.
    public static func key(_ path: String) -> String {
        var path = path
        while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

/// Was ⌥ held lately? The window shows 0.25 s or more after the double-click and the finger may be gone by then, so each tick of the
/// watch notes the key, and a window counts as "opened with ⌥" when it was down at any moment of the last `grace` seconds.
public struct OptionHistory: Sendable, Equatable {
    public static let grace: TimeInterval = 1.2

    private var lastHeld: Date?

    public init() {}

    public mutating func note(held: Bool, at now: Date) { if held { lastHeld = now } }

    public func wasHeld(at now: Date) -> Bool {
        guard let lastHeld else { return false }
        return now.timeIntervalSince(lastHeld) <= Self.grace
    }
}

/// Which new window is taken. Fed with the lists Finder gives.
///
/// **What "new" means.** Window numbers (the window server's, which Finder reports as its window `id`) only ever grow: a window made
/// after a moment has a higher number than every window that existed at that moment, wherever those are now — behind others, minimised
/// or on another Space, where no on-screen list would show them. So when a watch begins the planner is told the highest number of
/// the whole system (`begin(watermark:)`), and a window is new only if its id is above it.
///
/// That alone is not enough: the highest number of the *visible* world can be lower than that of a Finder window that is minimised
/// or on another Space (the newest window of all, hidden since). Two more rules close that gap, both failing safe:
/// - **on screen:** a listed window is taken only if the window server shows a window with that very number on screen right now
///   (`decide(_:onScreen:now:)`) — a minimised window is not on screen, and if Finder's `id` and the window number ever disagreed,
///   nothing would match and nothing would be taken;
/// - **baseline:** the first list of a watch (`applyBaseline`) marks every listed window above the watermark that has not been on
///   screen since the watch began as known — it was hidden when the watch began, so showing it later (un-minimising, a Space change)
///   does not make it new. Nothing is decided before the baseline is in.
public struct TakeoverPlanner: Sendable, Equatable {
    /// Windows with an id above this are new. `nil` until a watch begins: nothing is taken before that.
    public private(set) var watermark: Int?
    /// Ids already decided on during this watch (taken or left).
    public private(set) var decided: Set<Int> = []
    /// The highest Finder window number that is KNOWN to be old: seen on screen in any watch so far, or listed by Finder while no watch was
    /// running (`raiseFloor`). It only ever rises (until the setting is switched off). A watch's watermark is never below it, so a Finder
    /// window that was minimised after being seen — newer than every other window of the system — is still not new.
    public private(set) var floor = 0
    /// On-screen numbers above the watermark seen since the watch began.
    public private(set) var seen: Set<Int> = []
    /// The first list of the watch is in: only now may a window be decided.
    public private(set) var baselineApplied = false
    public var expected = ExpectedFinderPaths()
    public var option = OptionHistory()
    /// When each folder was last opened by a takeover (a double-click that makes Finder open two windows opens one tab).
    private var opened: [String: Date] = [:]

    /// A second window on the same folder inside this many seconds is closed like the first, but opens nothing more.
    public static let duplicateWindow: TimeInterval = 1.5

    public init() {}

    /// The window server's highest number, if it can be trusted as the watermark of a watch: it must exist, be positive and not be below
    /// a Finder window that is on screen right now (a listing that came back empty, partial or failed is none of those). `nil` = take
    /// NOTHING in this watch.
    public static func validWatermark(_ highest: Int?, finderOnScreen: Set<Int>) -> Int? {
        guard let highest, highest > 0 else { return nil }
        if let top = finderOnScreen.max(), top > highest { return nil }
        return highest
    }

    /// A watch begins (Finder came to the front): every window that exists now stays in Finder.
    public mutating func begin(watermark: Int) {
        self.watermark = max(watermark, floor)
        decided = []
        seen = []
        baselineApplied = false
    }

    /// A tick saw these window numbers on screen.
    public mutating func observe(onScreen numbers: Set<Int>) {
        if let top = numbers.max() { floor = max(floor, top) }
        guard let watermark else { return }
        seen.formUnion(numbers.filter { $0 > watermark })
    }

    /// Finder listed these windows while no watch was running: all of them are old for every later watch.
    public mutating func raiseFloor(listed windows: [FinderWindowInfo]) {
        if let top = windows.map(\.id).max() { floor = max(floor, top) }
    }

    /// The first list Finder gave in this watch. Whatever it lists above the watermark that has not been on screen since the watch began
    /// (`onScreen` is the window server's view right now) was hidden: minimised, on another Space. It is known and never taken.
    public mutating func applyBaseline(_ windows: [FinderWindowInfo], onScreen: Set<Int>) {
        guard let watermark, !baselineApplied else { return }
        observe(onScreen: onScreen)
        decided.formUnion(windows.map(\.id).filter { $0 > watermark && !seen.contains($0) })
        baselineApplied = true
    }

    /// Is any of these on-screen window numbers one a list is worth asking for? (Not decided yet and above the watermark.)
    public func hasNewWindow(among numbers: Set<Int>) -> Bool { !newNumbers(among: numbers).isEmpty }

    /// …and which ones, oldest first (X9: Finder is asked about each of them by its id, not for its whole list).
    public func newNumbers(among numbers: Set<Int>) -> [Int] {
        guard let watermark else { return [] }
        return numbers.filter { $0 > watermark && !decided.contains($0) }.sorted()
    }

    /// These on-screen numbers have been looked at: whatever Finder did not list among them is no folder window (a Get Info panel, a
    /// progress window) and is not asked about again.
    public mutating func markChecked(_ numbers: Set<Int>) { decided.formUnion(numbers) }

    /// Should the folder of a taken window be opened now? `false` when it was opened a moment ago.
    public mutating func shouldOpen(_ path: String, now: Date) -> Bool {
        opened = opened.filter { now.timeIntervalSince($0.value) <= Self.duplicateWindow }
        let key = ExpectedFinderPaths.key(path)
        if opened[key] != nil { return false }
        opened[key] = now
        return true
    }

    /// A fresh list of Finder's windows: what to do with the ones that are new — above the watermark, not known, and on screen now
    /// under that same number (`onScreen`: the window server's numbers of Finder's windows).
    public mutating func decide(
        _ windows: [FinderWindowInfo], onScreen: Set<Int>, now: Date, isInstallerDisk: (String) -> Bool = { _ in false }
    ) -> [(id: Int, verdict: TakeoverVerdict)] {
        guard let watermark, baselineApplied else { return [] }
        observe(onScreen: onScreen)
        var decisions: [(id: Int, verdict: TakeoverVerdict)] = []
        for window in windows where window.id > watermark && !decided.contains(window.id) && onScreen.contains(window.id) {
            decided.insert(window.id)
            var verdict = verdict(for: window, now: now)
            if case .take(let path) = verdict, isInstallerDisk(path) { verdict = .leave(.installerDisk) }
            decisions.append((window.id, verdict))
        }
        return decisions
    }

    private mutating func verdict(for window: FinderWindowInfo, now: Date) -> TakeoverVerdict {
        guard let path = window.path, path.hasPrefix("/") else { return .leave(.noFolder) }
        if Self.isTrash(path) { return .leave(.trash) }
        if expected.consume(path, now: now) { return .leave(.requestedByApp) }
        if option.wasHeld(at: now) { return .leave(.optionHeld) }
        return .take(path: path)
    }

    /// `~/.Trash`, a volume's `.Trashes/<uid>`.
    public static func isTrash(_ path: String) -> Bool {
        path.split(separator: "/").contains { $0 == ".Trash" || $0 == ".Trashes" }
    }

    /// The folders Finder opens a window on when asked to reveal these items: the folder above each one (a revealed folder is shown
    /// selected inside its parent, never opened itself), each once.
    public static func windowFolders(revealing items: [String]) -> [String] {
        var seen = Set<String>(), folders: [String] = []
        for item in items {
            let parent = (ExpectedFinderPaths.key(item) as NSString).deletingLastPathComponent
            guard !parent.isEmpty, seen.insert(parent).inserted else { continue }
            folders.append(parent)
        }
        return folders
    }
}

/// How the tick-by-tick watch behaves: Finder in front starts it, losing the front ends it after a short grace (a double-click on the
/// Desktop activates Finder first, and the window can show a moment after Finder has given the front away again).
public struct TakeoverWatchRules: Sendable {
    /// The watch goes on this long after Finder stops being the frontmost app.
    public static let graceAfterLosingFront: TimeInterval = 3
    /// A Finder that started less than this long ago takes nothing: it restores its old windows, with new numbers, after it launches
    /// (a crash, `killall Finder`, login).
    public static let finderSettle: TimeInterval = 10
    /// One tick: look at Finder's on-screen windows (cheap, no Apple event: ~0.3 ms) and note ⌥. A window is found on average half a
    /// tick after it shows (X9: 1/60 s instead of 0.1 s).
    public static let tick: TimeInterval = 1.0 / 60

    public init() {}
}

/// The window that took Finder's place keeps the focus (X10b) — unless it was the user who gave it to another window.
public enum FocusGuardRules {
    /// How long ago the user's click or key press may be for what happens now to be its doing, in seconds.
    public static let moment = 0.5

    /// `madeAt`: when the button or key went down; `handledAt`: when the app got to it (`nil` = it does not know). An app that is busy — it has
    /// just made a window — gets to a click later than a moment after it was made, and it is the user's all the same (X28).
    public static func isUsersDoing(madeAt: Double, handledAt: Double?, now: Double) -> Bool {
        now - max(madeAt, handledAt ?? madeAt) < moment
    }
}
