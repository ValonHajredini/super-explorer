import Foundation

// "Follow folder" (TM2, Hap's E19.2 / E19.3): a terminal and ONE file pane beside it go to the same folder. Which pane that is
// (`TabState.followTarget`), and who has to move when one of the two did (`TerminalFollow`), is decided here.

extension TabState {
    /// The file pane that terminal `terminal` belongs to (`followTargets`); `nil` = none is left for it.
    public func followTarget(of terminal: PaneID) -> PaneID? { followTargets[terminal] }

    /// Which file pane each terminal follows, dealt for the whole tab at once so that two terminals never follow one pane:
    /// first every partner — the pane a terminal was opened from — while that is a file pane of this tab, then each terminal
    /// left over takes the nearest file pane nobody has.
    private var followTargets: [PaneID: PaneID] {
        var targets: [PaneID: PaneID] = [:]
        var taken: Set<PaneID> = []
        for terminal in panes where !terminal.listsFolder {
            if let partner = validPartner(of: terminal), taken.insert(partner).inserted { targets[terminal.id] = partner }
        }
        for (at, terminal) in panes.enumerated() where !terminal.listsFolder && targets[terminal.id] == nil {
            // nearest first: left / above, then right / below
            let order = Array(panes[..<at].reversed()) + Array(panes[(at + 1)...])
            guard let free = order.first(where: { $0.listsFolder && !taken.contains($0.id) })?.id else { continue }
            targets[terminal.id] = free
            taken.insert(free)
        }
        return targets
    }

    /// The file panes that have a terminal.
    var followedPanes: Set<PaneID> { Set(followTargets.values) }

    /// The terminal that follows the file pane `id` — where ⌃` goes from it.
    public func terminal(following id: PaneID) -> PaneID? {
        terminalPanes.first { followTarget(of: $0.id) == id }?.id
    }

    /// The partner a terminal opened from `origin` gets: `origin` (a terminal: its own file pane) unless that one has a terminal
    /// already.
    func partner(forTerminalFrom origin: PaneID) -> PaneID? {
        guard let source = panes.first(where: { $0.id == origin }) else { return nil }
        let candidate = source.listsFolder ? source.id : followTarget(of: source.id)
        guard let candidate, !followedPanes.contains(candidate) else { return nil }
        return candidate
    }

    private func validPartner(of terminal: PaneState) -> PaneID? {
        guard let partner = terminal.partner, panes.contains(where: { $0.id == partner && $0.listsFolder }) else { return nil }
        return partner
    }
}

/// What one terminal knows about where it and its file pane are, so that a move of one is told to the other exactly once and
/// nothing goes back and forth. All folders are real paths (symlinks resolved), so two spellings of one folder are one folder.
public struct TerminalFollow: Equatable, Sendable {
    /// Where the shell was last seen.
    public private(set) var shellFolder: String
    private var pane: PaneID?
    private var paneFolder: String?
    /// The folder the shell was asked to go to and has not arrived in yet.
    public private(set) var requested: String?
    /// The pane moved again while a request was on its way: asked for at the next prompt.
    public private(set) var pending: String?

    public init(shellFolder: String) { self.shellFolder = shellFolder }

    /// The shell is in `folder` now. True = the file pane (`pane`, at `paneIsAt`) should go there too. `userActed` false = nobody
    /// has typed yet: a `cd` in the user's startup files moves nothing.
    public mutating func shellMoved(to folder: String, paneIsAt: String?, follow: Bool, userActed: Bool) -> Bool {
        guard folder != shellFolder else { return false }
        shellFolder = folder
        // the arrival of our own request (the pane is there already, or on its way somewhere newer)
        if folder == requested {
            requested = nil
            return false
        }
        requested = nil
        pending = nil  // the user went somewhere: what the pane did before that is old news
        guard follow, userActed, let paneIsAt else { return false }
        return paneIsAt != folder
    }

    /// The followed pane is `id` and shows `folder`. Returns the folder the shell has to be asked for, if the pane MOVED (another
    /// pane taking over as partner is not a move) and the shell is not there or headed there already.
    public mutating func paneShows(_ id: PaneID?, folder: String?, follow: Bool) -> String? {
        let moved = id != nil && id == pane && folder != paneFolder
        pane = id
        paneFolder = folder
        guard moved, follow, let folder, folder != (pending ?? requested ?? shellFolder) else { return nil }
        return folder
    }

    /// The request for `folder` was sent.
    public mutating func asked(_ folder: String) {
        requested = folder
        pending = nil
    }

    /// A request is on its way: ask for `folder` when it has arrived.
    public mutating func askLater(_ folder: String) { pending = folder }

    /// The line editor refused the request (there was text on the line): the move is not made up for later.
    public mutating func refused() {
        requested = nil
        pending = nil
    }

    /// A prompt is up: the request that had to wait for it, if it still says something new.
    public mutating func takePending() -> String? {
        defer { pending = nil }
        // the request before it did not arrive (a `cd` that failed): it is over either way
        requested = nil
        return pending == shellFolder ? nil : pending
    }
}

public enum TerminalFolder {
    /// The shell's folder (`cwd`, a real path as the system names it) spelled the way the app spells it: through the longest part of
    /// it that a folder the app already shows — or an ancestor of one — stands for (`/tmp/x`, a linked `~/Projects`, home).
    public static func spelled(cwd: String, known: [URL], realPath: (URL) -> String) -> URL {
        var names: [String: URL] = [:]
        for folder in known {
            var at = folder.fileNormalized
            while at.path != "/" {
                let real = realPath(at)
                if names[real] == nil { names[real] = at }
                at = at.deletingLastPathComponent().fileNormalized
            }
        }
        var prefix = cwd
        var rest: [String] = []
        while prefix != "/", !prefix.isEmpty {
            if let base = names[prefix] {
                return rest.reversed().reduce(base) { $0.appendingPathComponent($1, isDirectory: true) }.fileNormalized
            }
            rest.append((prefix as NSString).lastPathComponent)
            prefix = (prefix as NSString).deletingLastPathComponent
        }
        return URL(fileURLWithPath: cwd, isDirectory: true).fileNormalized
    }
}

/// The terminal's saved settings.
public struct TerminalPreferences: Codable, Equatable, Sendable {
    public static let namespace = "terminal"
    public var follow: Bool

    public init(follow: Bool = true) { self.follow = follow }
}
