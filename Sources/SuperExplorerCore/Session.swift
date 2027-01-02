import Foundation

// The session: every window and tab as it was when the app quit, so the next launch can put them back (N2).
//
// Plain values, JSON-encoded into the settings namespace `session` (`<userData>/settings/session.json`). Pure: no AppKit,
// so the shape, the capping and the "folder that vanished" rules are unit-tested (`SessionTests`). The app side
// (`Features/Windows/SessionRecorder`) fills a snapshot from the live windows and rebuilds windows from one.
//
// Why our own file and not AppKit's window restoration (`NSWindowRestoration` / `encodeRestorableState`): see
// "Windows, tabs and the session" in CLAUDE.md. Short version: macOS skips restoration when the system setting "Close
// windows when quitting an application" is on, and Finder always reopens its windows; restoration also lives outside
// `SE_USER_DATA`, so a test cannot isolate or inspect it.

/// Everything the next launch needs to bring the windows back.
public struct SessionSnapshot: Codable, Equatable, Sendable {
    public static let currentVersion = 1
    /// The file's own version: a file written by a newer app that this app cannot read is ignored, not half-applied.
    public var version: Int
    /// Back to front: the last window was the frontmost one, so restoring in this order puts them in the same stacking.
    public var windows: [SessionWindow]

    public init(windows: [SessionWindow] = [], version: Int = SessionSnapshot.currentVersion) {
        self.version = version
        self.windows = windows
    }

    /// A damaged or hand-edited file must not open a thousand windows: the frontmost windows and the first tabs of each are kept.
    public static let maxWindows = 32
    public static let maxTabsPerWindow = 128

    /// Windows that can be restored: a snapshot of a newer format, or a window without tabs, yields nothing.
    public var restorableWindows: [SessionWindow] {
        guard version == SessionSnapshot.currentVersion else { return [] }
        return windows.filter { !$0.tabs.isEmpty }.suffix(Self.maxWindows).map { window in
            var kept = window
            if kept.tabs.count > Self.maxTabsPerWindow {
                kept.tabs = Array(kept.tabs.prefix(Self.maxTabsPerWindow))
                kept.selectedTab = min(kept.selectedTab, kept.tabs.count - 1)
            }
            return kept
        }
    }
}

/// One window = one native tab group: its frame, full-screen state and its tabs in tab-bar order.
public struct SessionWindow: Codable, Equatable, Sendable {
    /// The frame the window has outside full screen (the one it comes back to when full screen ends).
    public var frame: SessionFrame
    public var isFullScreen: Bool
    /// Which tab was showing.
    public var selectedTab: Int
    public var tabs: [SessionTab]

    public init(frame: SessionFrame, isFullScreen: Bool = false, selectedTab: Int = 0, tabs: [SessionTab]) {
        self.frame = frame
        self.isFullScreen = isFullScreen
        self.selectedTab = selectedTab
        self.tabs = tabs
    }

    /// The selected tab's index, always valid for `tabs`.
    public var validSelectedTab: Int { tabs.isEmpty ? 0 : min(max(selectedTab, 0), tabs.count - 1) }

    /// Only `frame` and `tabs` are needed to bring a window back (see "A file from another version" below).
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        frame = try c.decode(SessionFrame.self, forKey: .frame)
        tabs = try c.decode([SessionTab].self, forKey: .tabs)
        isFullScreen = (try? c.decodeIfPresent(Bool.self, forKey: .isFullScreen)) ?? false
        selectedTab = (try? c.decodeIfPresent(Int.self, forKey: .selectedTab)) ?? 0
    }
}

// A file from another version. The session is written by one build and read by the next, and other stories add what
// they need to remember to these values. So decoding asks only for what a window cannot come back without (a window's
// frame and tabs, a tab's panes, a pane's path): **anything else that is missing, or has a shape this build does not
// know, takes its default** — a new field never costs the user the windows an older build saved. Add a field as
// `decodeIfPresent` + a default in the `init(from:)` of its struct (and to the memberwise `init` with a default value).

/// One tab = one window controller with its own `BrowserModel`: its panes (split layouts live here, later).
public struct SessionTab: Codable, Equatable, Sendable {
    public var layout: String
    public var activePane: Int
    public var panes: [SessionPane]
    /// Where the dividers of a split tab sit (SP1).
    public var split: SplitSizes
    /// The terminal setup this tab was saved as or opened from (TM5). Absent = none, which is how every older file reads.
    public var setupID: String?

    public init(
        layout: String = TabLayout.single.rawValue, activePane: Int = 0, panes: [SessionPane], split: SplitSizes = .equal,
        setupID: String? = nil
    ) {
        self.layout = layout
        self.activePane = activePane
        self.panes = panes
        self.split = split
        self.setupID = setupID
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        panes = try c.decode([SessionPane].self, forKey: .panes)
        layout = (try? c.decodeIfPresent(String.self, forKey: .layout)) ?? TabLayout.single.rawValue
        activePane = (try? c.decodeIfPresent(Int.self, forKey: .activePane)) ?? 0
        split = (try? c.decodeIfPresent(SplitSizes.self, forKey: .split)) ?? .equal
        setupID = (try? c.decodeIfPresent(String.self, forKey: .setupID)).flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// One pane: where it is, how it got there and how it looks. Paths are plain strings so the file reads well and survives
/// a change in how `URL` encodes itself.
public struct SessionPane: Codable, Equatable, Sendable {
    public var path: String
    public var history: [String]
    public var historyIndex: Int
    public var selection: [String]
    public var anchor: String?
    public var viewMode: String
    public var sort: SortSpec
    public var showHidden: Bool
    /// A terminal's file pane, by its place in the tab (TM2).
    public var partner: Int?
    /// A terminal pane's split shells (TM3): the tree, each shell's folder and which one has the keyboard. Absent = one shell, which is
    /// how every older file reads. The shells' ids in it are labels: restoring gives every shell an id of its own again.
    public var terminalSplit: TerminalSplit?
    /// What each shell of the terminal was running and starts again (TM12; outside a saved setup only an agent, TM13), in reading order; `nil` = nothing.
    public var programs: [ShellProgram?]?

    public init(
        path: String, history: [String]? = nil, historyIndex: Int = 0, selection: [String] = [], anchor: String? = nil,
        viewMode: String = "list", sort: SortSpec = .default, showHidden: Bool = false, partner: Int? = nil,
        terminalSplit: TerminalSplit? = nil
    ) {
        self.path = path
        self.history = history ?? [path]
        self.historyIndex = history == nil ? 0 : historyIndex
        self.selection = selection
        self.anchor = anchor
        self.viewMode = viewMode
        self.sort = sort
        self.showHidden = showHidden
        self.partner = partner
        self.terminalSplit = terminalSplit
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let path = try c.decode(String.self, forKey: .path)
        self.init(
            path: path, history: try? c.decodeIfPresent([String].self, forKey: .history),
            historyIndex: (try? c.decodeIfPresent(Int.self, forKey: .historyIndex)) ?? 0,
            selection: (try? c.decodeIfPresent([String].self, forKey: .selection)) ?? [],
            anchor: try? c.decodeIfPresent(String.self, forKey: .anchor),
            viewMode: (try? c.decodeIfPresent(String.self, forKey: .viewMode)) ?? "list",
            sort: (try? c.decodeIfPresent(SortSpec.self, forKey: .sort)) ?? .default,
            showHidden: (try? c.decodeIfPresent(Bool.self, forKey: .showHidden)) ?? false,
            partner: try? c.decodeIfPresent(Int.self, forKey: .partner),
            terminalSplit: try? c.decodeIfPresent(TerminalSplit.self, forKey: .terminalSplit))
        // one that is not allowed (any more) costs only itself
        if let saved = try? c.decodeIfPresent([Lenient<ShellProgram>].self, forKey: .programs) { programs = saved.map(\.value) }
    }
}

private struct Lenient<Value: Decodable>: Decodable {
    var value: Value?
    init(from decoder: any Decoder) throws { value = try? Value(from: decoder) }
}

/// A window frame in AppKit screen coordinates (origin bottom-left of the primary display), points.
public struct SessionFrame: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }

    /// Both the origin and the size are real numbers (a hand-edited or damaged file must never make a window of NaN × NaN).
    public var isUsable: Bool {
        [x, y, width, height].allSatisfy(\.isFinite) && width > 0 && height > 0
    }
}

// MARK: building snapshots from the model

extension PaneState {
    /// How many history entries a snapshot keeps in each direction from the current one (a long session must not make the
    /// file — written on every change — grow without bound).
    public static let sessionHistoryReach = 50
    /// A selection larger than this is not stored: restoring part of a huge ⌘A would be misleading, and every selection
    /// change rewrites the file.
    public static let sessionSelectionLimit = 500

    public var sessionSnapshot: SessionPane {
        let lower = max(0, historyIndex - Self.sessionHistoryReach)
        let upper = min(history.count, historyIndex + Self.sessionHistoryReach + 1)
        let kept = Array(history[lower..<upper])
        // a searching pane selects hits from all over its folder's tree (S1), a tag's list (T1) files from anywhere: only those
        // directly in the folder are the folder's (the overlay itself is never saved)
        let selection = hasOverlay ? self.selection.filter { $0.parentFolder == path } : self.selection
        let anchor = hasOverlay ? self.anchor.flatMap { selection.contains($0) ? $0 : nil } : self.anchor
        let storeSelection = selection.count <= Self.sessionSelectionLimit
        return SessionPane(
            path: path.path, history: kept.map(\.path), historyIndex: historyIndex - lower,
            selection: storeSelection ? selection.map(\.path) : [], anchor: storeSelection ? anchor?.path : nil,
            viewMode: viewMode, sort: sort, showHidden: showHidden, terminalSplit: isTerminal ? terminalSplit : nil)
    }

    /// A pane as the session left it. A history that does not make sense (empty, an index off the end, a current entry
    /// that is not the path) is replaced by just the folder — never a pane that cannot go back to where it says it is.
    public init(restoring saved: SessionPane, id: PaneID = PaneID()) {
        self.init(id: id, path: PathUtil.url(saved.path), viewMode: saved.viewMode, sort: saved.sort, showHidden: saved.showHidden)
        let restoredHistory = saved.history.map(PathUtil.url)
        if restoredHistory.indices.contains(saved.historyIndex), restoredHistory[saved.historyIndex] == path {
            history = restoredHistory
            historyIndex = saved.historyIndex
            // one memory per entry (N1), always as long as the history; a relaunch remembers no scroll position or old selection
            historyMemory = restoredHistory.map { _ in HistoryMemory() }
        }
        selection = saved.selection.map(PathUtil.url)
        anchor = saved.anchor.map(PathUtil.url)
        // the shells of a split terminal come back as they were laid out, each in its folder (TM3); a file that holds none reads as one shell
        if isTerminal, let split = saved.terminalSplit { terminalSplit = TerminalSplit.restoring(split, paneID: id) }
        if isTerminal, let saved = saved.programs {
            for (shell, program) in zip(shells, saved) { programs[shell.raw] = program }
        }
    }
}

extension TabState {
    public var sessionSnapshot: SessionTab {
        SessionTab(
            layout: layout.rawValue, activePane: panes.firstIndex { $0.id == activePaneID } ?? 0,
            panes: panes.map { pane in
                var saved = pane.sessionSnapshot
                saved.partner = pane.partner.flatMap { id in panes.firstIndex { $0.id == id } }
                return saved
            }, split: split, setupID: setupID)
    }

    /// A tab as the session left it; `nil` when it holds no pane (nothing to show). A layout that does not fit the panes the file
    /// holds (damaged, hand-edited, or more than four panes) becomes the one that does (`TabLayout.fitting`).
    public init?(restoring saved: SessionTab) {
        var panes = saved.panes.prefix(4).map { PaneState(restoring: $0) }
        for (index, pane) in saved.panes.prefix(4).enumerated() {
            if let partner = pane.partner, panes.indices.contains(partner) { panes[index].partner = panes[partner].id }
        }
        guard !panes.isEmpty else { return nil }
        let active = panes.indices.contains(saved.activePane) ? panes[saved.activePane].id : panes[0].id
        let layout = TabLayout.fitting(paneCount: panes.count, preferring: TabLayout(rawValue: saved.layout) ?? .single)
        self.init(panes: Array(panes), activePaneID: active, layout: layout, split: saved.split, setupID: saved.setupID)
    }
}

extension BrowserState {
    /// A native tab is one window controller with one `BrowserModel`, whose state holds exactly one tab (its panes).
    public var sessionTab: SessionTab { activeTab.sessionSnapshot }

    /// The state of a restored tab; `nil` for a tab without panes.
    public init?(restoring saved: SessionTab) {
        guard let tab = TabState(restoring: saved) else { return nil }
        self.init(tab: tab)
    }
}

// MARK: a folder that vanished while the app was closed

/// Makes a saved pane safe to show: a folder that no longer exists becomes its nearest existing parent (Hap's E14.1 / Finder),
/// and history entries that are gone are dropped. Pure: the caller says what exists (off the main thread, in the app).
public enum SessionSanitizer {
    /// `path` when `isFolder` says it is a folder, else its nearest ancestor that is; `/` when nothing is.
    public static func nearestExistingFolder(_ path: URL, isFolder: (URL) -> Bool) -> URL {
        var candidate = path.fileNormalized
        while !candidate.isFilesystemRoot {
            if isFolder(candidate) { return candidate }
            candidate = candidate.parentFolder
        }
        return candidate
    }

    /// Where disks are mounted: a folder whose nearest surviving ancestor is one of these was on a disk that is gone.
    public static let mountRoots: [URL] = [PathUtil.url("/Volumes")]

    /// The folder a pane reopens at. Its own folder when that still exists, else the nearest existing parent — unless that
    /// "parent" is only where disks are mounted or the root of the file system: then the whole disk (or everything the path
    /// named) is gone, `/Volumes` or `/` says nothing about where the user was, and the pane goes `home` (when given and there).
    public static func reopenFolder(
        _ path: URL, home: URL? = nil, mountRoots: [URL] = SessionSanitizer.mountRoots, isFolder: (URL) -> Bool
    ) -> URL {
        let wanted = path.fileNormalized
        let nearest = nearestExistingFolder(wanted, isFolder: isFolder)
        guard nearest != wanted, let home = home?.fileNormalized else { return nearest }
        let lostItsDisk = nearest.isFilesystemRoot || mountRoots.contains { $0.fileNormalized == nearest }
        return lostItsDisk && isFolder(home) ? home : nearest
    }

    /// The pane with its folder resolved (`reopenFolder`), vanished history entries dropped (adjacent duplicates collapsed) and
    /// the selection kept only while the folder is the same one (the listing prunes selected files that are gone by itself).
    public static func sanitize(
        _ pane: SessionPane, home: URL? = nil, mountRoots: [URL] = SessionSanitizer.mountRoots, isFolder: (URL) -> Bool
    ) -> SessionPane {
        var known: [URL: Bool] = [:]
        func folder(_ url: URL) -> Bool {
            if let cached = known[url] { return cached }
            let value = isFolder(url)
            known[url] = value
            return value
        }
        let current = PathUtil.url(pane.path)
        let resolved = reopenFolder(current, home: home, mountRoots: mountRoots, isFolder: folder)

        var out: [URL] = []
        var index = 0
        for (i, entry) in pane.history.enumerated() {
            let isCurrent = i == pane.historyIndex
            let url = PathUtil.url(entry)
            guard let shown = isCurrent ? resolved : (folder(url) ? url : nil) else { continue }
            if out.last == shown {
                if isCurrent { index = out.count - 1 }
                continue
            }
            out.append(shown)
            if isCurrent { index = out.count - 1 }
        }
        if out.isEmpty || !out.indices.contains(index) || out[index] != resolved {
            out = [resolved]
            index = 0
        }

        var result = pane
        result.path = resolved.path
        result.history = out.map(\.path)
        result.historyIndex = index
        if resolved != current {
            result.selection = []
            result.anchor = nil
        }
        return result
    }
}
