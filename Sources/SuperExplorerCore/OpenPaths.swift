import Foundation

/// What to open when the outside world hands Super Explorer something: a folder dropped on the Dock icon, `open -a "Super Explorer"
/// <path>`, Finder ▸ Open With, `application(_:open:)` (R1; Hap's E14.5 `open-paths`). The rules are pure — the only thing asked of
/// the disk goes through an injectable `OpenPathProbe` — so CoreTests run them without an app.
///
/// Nothing here ever *executes* a path: a name is only looked at (`realpath`, `stat`) and turned into a folder to show.

/// One tab to open: a folder, and the file in it to select when a FILE was handed over.
public struct OpenTarget: Equatable, Sendable {
    public var folder: URL
    public var select: URL?
    /// Opens in a window of its own instead of a tab (X9: a folder taken over from Finder, as Finder opens a window for it).
    public var inNewWindow: Bool
    /// The other app's window the new window takes the place of (X10: Finder's window of a taken folder): its frame and its
    /// place in the window stack. `nil` = an ordinary new window.
    public var replacing: ReplacedWindow?

    public init(folder: URL, select: URL? = nil, inNewWindow: Bool = false, replacing: ReplacedWindow? = nil) {
        self.folder = folder
        self.select = select
        self.inNewWindow = inNewWindow
        self.replacing = replacing
    }
}

/// A window of another app that a new window takes the place of (X10): the window server's number (the new window is ordered right
/// above it) and its frame in AppKit screen coordinates (`nil` when the window server no longer knew it).
public struct ReplacedWindow: Equatable, Sendable {
    /// The other app's window; 0 = there was none (X20: a folder double-clicked on the Desktop), only the frame counts.
    public var number: Int
    public var frame: SessionFrame?

    public init(number: Int, frame: SessionFrame?) {
        self.number = number
        self.frame = frame
    }
}

/// How the disk is asked about one path (swapped for a fake in tests).
public struct OpenPathProbe: Sendable {
    public struct Found: Equatable, Sendable {
        /// The real, canonical path: symlinks resolved, spelled the way the disk spells it (`~/downloads` → `~/Downloads`).
        public var path: String
        public var isDirectory: Bool

        public init(path: String, isDirectory: Bool) {
            self.path = path
            self.isDirectory = isDirectory
        }
    }

    /// `nil` = nothing there, or not readable (gone, an unmounted volume): nothing to open.
    public var look: @Sendable (String) -> Found?

    public init(look: @escaping @Sendable (String) -> Found?) { self.look = look }

    public static let disk = OpenPathProbe { path in
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        var info = stat()
        guard stat(resolved, &info) == 0 else { return nil }
        return Found(path: String(cString: resolved), isDirectory: (info.st_mode & S_IFMT) == S_IFDIR)
    }
}

public enum OpenPaths {
    /// More than this in one go is not a person dropping folders on the Dock: the rest is ignored.
    public static let maxOpen = 30
    /// How many names of one batch are looked at on disk at most (a command line can carry thousands).
    public static let maxProbed = 200

    /// The tabs to open for `urls`, in the order given. A folder opens itself; a file — or a package (`Foo.app`: packages are files,
    /// Q2.1) — opens its folder with the item selected; a path that does not exist, cannot be read or is not a file URL is skipped.
    /// The same target twice in one batch opens once. At most `maxOpen` targets come back, after looking at `maxProbed` names.
    public static func classify(_ urls: [URL], probe: OpenPathProbe = .disk) -> [OpenTarget] {
        var out: [OpenTarget] = []
        var seen = Set<String>()
        var probed = 0
        for url in urls {
            if out.count >= maxOpen || probed >= maxProbed { break }
            guard url.isFileURL else { continue }
            // a file REFERENCE url (`file:///.file/id=…`) names a file by id: its path form is the real path
            let path = ((url as NSURL).filePathURL ?? url).path
            guard !path.isEmpty, !path.utf8.contains(0) else { continue }
            probed += 1
            guard let found = probe.look(path) else { continue }
            let real = PathUtil.url(found.path)
            let target: OpenTarget
            if found.isDirectory, !Packages.isPackageName(real.lastPathComponent) {
                target = OpenTarget(folder: real)
            } else {
                // the root has no parent; a "file" there cannot be told apart from the volume itself
                guard !real.isFilesystemRoot else { continue }
                target = OpenTarget(folder: real.parentFolder, select: real)
            }
            guard seen.insert("\(target.folder.path)\u{0}\(target.select?.path ?? "")").inserted else { continue }
            out.append(target)
        }
        return out
    }

    /// `classify`, off the main thread: a path on a network volume that went away can make a `stat` wait.
    @concurrent
    public static func classifyOffMain(_ urls: [URL]) async -> [OpenTarget] { classify(urls) }
}

/// Targets that arrived before the app could show them wait here: `open-file` fires while the app is still launching, before the
/// session (N2) has put its windows back, and a tab opened then would land in a window that is about to be replaced. Once the app is
/// `ready` every submission goes through at once; before that the queue keeps at most `OpenPaths.maxOpen` (the first ones win).
public struct OpenQueue: Sendable, Equatable {
    public private(set) var pending: [OpenTarget] = []
    public private(set) var isReady = false

    public init() {}

    /// New targets. Returns what to open NOW — empty while the app is not ready (they wait).
    public mutating func submit(_ targets: [OpenTarget]) -> [OpenTarget] {
        guard !targets.isEmpty else { return [] }
        if isReady { return targets }
        pending.append(contentsOf: targets)
        if pending.count > OpenPaths.maxOpen { pending.removeLast(pending.count - OpenPaths.maxOpen) }
        return []
    }

    /// The app is ready (its session is back): everything that waited, in the order it arrived.
    public mutating func markReady() -> [OpenTarget] {
        isReady = true
        defer { pending = [] }
        return pending
    }
}
