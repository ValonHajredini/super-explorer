import AppKit
import ApplicationServices
import SuperExplorerCore

/// Whether Super Explorer may send Apple events to Finder (System Settings ▸ Privacy & Security ▸ Automation).
enum FinderAccess: String, Equatable {
    case allowed
    /// The user said no (or switched it off later).
    case denied
    /// Not decided yet, and the question has not been asked.
    case undetermined
    case notRunning
}

/// Everything the takeover needs from Finder and the machine around it, behind one seam so the e2e suite can run the whole feature
/// against a fake and never touch the real Finder. The real one (`SystemFinderBridge`) talks Apple events on its own serial queue,
/// so a slow Finder (50–200 ms an event) never holds the main thread.
protocol FinderBridge: AnyObject {
    /// Ask whether we may control Finder; `ask: true` shows the system's question the first time.
    func access(ask: Bool) async -> FinderAccess
    /// Finder's windows with the folder each shows, in Finder's own order. `nil` = Finder did not answer (nothing is taken then).
    func listWindows() async -> [FinderWindowInfo]?
    /// What ONE Finder window shows, asked for by its id (X9: a single-window question takes ~16 ms warm, the whole list ~165 ms).
    /// `nil` = Finder did not answer; nothing is taken then.
    func windowTarget(id: Int) async -> FinderWindowAnswer?
    /// Close one Finder window by id. `true` when Finder did.
    func close(windowID: Int) async -> Bool
    /// Numbers of Finder's windows on screen right now — cheap and synchronous (no Apple event): the "something may have appeared"
    /// signal. Anything that is not a window of Finder (menu bar, desktop) is left out.
    func onScreenWindowNumbers() -> Set<Int>
    /// Where Finder's window `id` is on screen, in AppKit screen coordinates — cheap and synchronous (one window-server look, no Apple
    /// event). Only the stand-in for Finder's own `bounds` (`FinderWindowAnswer.bounds`), which the folder taken from the window opens at
    /// (X10): while the window's opening zoom runs, this is the animated rectangle. `nil` = the window server does not know the window.
    func windowFrame(id: Int) -> SessionFrame?
    /// The highest window number of the whole system right now (all owners, on screen or not — one cheap window-server look): every
    /// window that exists has a number up to it, every window made later a higher one. `nil` when the window server did not give a usable
    /// list (failed, empty, no numbers): the watch then takes nothing.
    func highestWindowNumber() -> Int?
    var isFinderFrontmost: Bool { get }
    /// When the running Finder was launched (`nil` = not running). A Finder that has just started (a crash, `killall Finder`, login)
    /// restores ITS OLD windows with brand-new numbers: those are not new windows.
    var finderLaunchDate: Date? { get }
    /// Is ⌥ down right now?
    var isOptionDown: Bool { get }
}

// MARK: the real Finder

/// Finder over Apple events (`NSAppleScript` on one serial queue — it is never touched from anywhere else) and the window list of the
/// window server for the cheap signal. Needs only the Automation permission: no Accessibility, no Screen Recording (the window list
/// is asked for numbers, owners and layers, never names or pixels).
final class SystemFinderBridge: FinderBridge {
    nonisolated static let finderBundleID = "com.apple.finder"
    private let queue = DispatchQueue(label: "app.superexplorer.finder-takeover", qos: .userInitiated)
    /// The permission question has a queue of its own: asking can take seconds (the system's question, tccd), and a list of Finder's
    /// windows must never wait behind it.
    private let accessQueue = DispatchQueue(label: "app.superexplorer.finder-takeover.access", qos: .userInitiated)

    /// Iterating `Finder window i` works; `repeat with w in every Finder window` with `id of w` fails with -1700. A window with no
    /// folder behind it (Recents, AirDrop, Network, a search) has no alias target: its path stays empty.
    nonisolated private static let listScript = """
        tell application "Finder"
        	set out to ""
        	repeat with i from 1 to (count of Finder windows)
        		set w to Finder window i
        		set wid to id of w
        		set p to ""
        		try
        			set p to POSIX path of ((target of w) as alias)
        		end try
        		set out to out & (wid as text) & tab & p & linefeed
        	end repeat
        	return out
        end tell
        """

    func access(ask: Bool) async -> FinderAccess {
        await withCheckedContinuation { continuation in
            accessQueue.async {
                continuation.resume(returning: Self.determineAccess(ask: ask))
            }
        }
    }

    nonisolated private static func determineAccess(ask: Bool) -> FinderAccess {
        guard NSRunningApplication.runningApplications(withBundleIdentifier: finderBundleID).first != nil else { return .notRunning }
        let target = NSAppleEventDescriptor(bundleIdentifier: finderBundleID)
        guard let desc = target.aeDesc else { return .undetermined }
        let status = AEDeterminePermissionToAutomateTarget(desc, typeWildCard, typeWildCard, ask)
        switch status {
        case noErr: return .allowed
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(procNotFound): return .notRunning
        default: return .undetermined   // errAEEventWouldRequireUserConsent: not asked yet
        }
    }

    func listWindows() async -> [FinderWindowInfo]? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.runList())
            }
        }
    }

    nonisolated private static func runList() -> [FinderWindowInfo]? {
        let started = Date()
        var error: NSDictionary?
        let text = NSAppleScript(source: listScript)?.executeAndReturnError(&error).stringValue
        FinderTakeover.trace("list took \(Int(Date().timeIntervalSince(started) * 1000)) ms\(error.map { ", error \($0)" } ?? "")")
        guard let text, error == nil else { return nil }
        return parse(text)
    }

    /// `id<TAB>path` lines.
    nonisolated static func parse(_ text: String) -> [FinderWindowInfo]? { FinderWindowList.parse(text) }

    /// One window. NO `exists` check first: every Apple event costs Finder about one frame (~16 ms). What Finder says to an id that
    /// is no Finder window (a Get Info panel, a window that has gone: -1700 / -1728) or to a window with no folder behind it
    /// (Recents, AirDrop: -1700) is a plain "no folder" and the window stays in Finder. ANY OTHER error (Finder busy or gone, the
    /// Automation permission withdrawn: -1712, -600, -609, -1743…) is no answer at all: nothing is taken and the window is asked about
    /// again, as a failed list always was. An answer is `ok<TAB>l,t,r,b<TAB>path` (X10: the window's final `bounds`, the frame the folder
    /// opens at; empty when Finder gives none — read in the same event, so it costs no round trip), an error `error<TAB>number`.
    nonisolated private static func targetScript(id: Int) -> String {
        """
        tell application "Finder"
        	set p to ""
        	set b to ""
        	try
        		set p to POSIX path of ((target of Finder window id \(id)) as alias)
        	on error errMsg number n
        		if n is not in {-1700, -1728, -1708, -1719, -10006} then return "error" & tab & n
        	end try
        	if p is not "" then
        		try
        			set {l, t, r, btm} to bounds of Finder window id \(id)
        			set b to ((l as integer) as text) & "," & ((t as integer) as text) & "," & ((r as integer) as text) & "," & ((btm as integer) as text)
        		end try
        	end if
        	return "ok" & tab & b & tab & p
        end tell
        """
    }

    func windowTarget(id: Int) async -> FinderWindowAnswer? {
        await withCheckedContinuation { continuation in
            queue.async {
                let started = Date()
                var error: NSDictionary?
                let text = NSAppleScript(source: Self.targetScript(id: id))?.executeAndReturnError(&error).stringValue
                FinderTakeover.trace("target of \(id) took \(Int(Date().timeIntervalSince(started) * 1000)) ms\(error.map { ", error \($0)" } ?? "")")
                continuation.resume(returning: error == nil ? FinderWindowAnswer.parse(text) : nil)
            }
        }
    }

    func close(windowID: Int) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                let started = Date()
                var error: NSDictionary?
                NSAppleScript(source: "tell application \"Finder\" to close Finder window id \(windowID)")?.executeAndReturnError(&error)
                FinderTakeover.trace("close took \(Int(Date().timeIntervalSince(started) * 1000)) ms\(error.map { ", error \($0)" } ?? "")")
                continuation.resume(returning: error == nil)
            }
        }
    }

    /// The running Finder (kept while it runs: a lookup by bundle identifier ten times a second is wasted work).
    private var cachedFinder: NSRunningApplication?
    private var finder: NSRunningApplication? {
        if let cachedFinder, !cachedFinder.isTerminated { return cachedFinder }
        cachedFinder = NSRunningApplication.runningApplications(withBundleIdentifier: Self.finderBundleID).first
        return cachedFinder
    }

    /// `launchDate` is `nil` for Finder (not launched through Launch Services): the kernel's start time of the process stands in.
    var finderLaunchDate: Date? {
        guard let finder else { return nil }
        return ProcessStart.effective(
            reportedLaunchDate: finder.launchDate, processStart: ProcessStart.date(of: finder.processIdentifier))
    }

    func onScreenWindowNumbers() -> Set<Int> {
        guard let finder else { return [] }
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let list = (CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]]) ?? []
        return Set(
            list.filter {
                ($0[kCGWindowOwnerPID as String] as? Int32) == finder.processIdentifier && ($0[kCGWindowLayer as String] as? Int) == 0
            }.compactMap { $0[kCGWindowNumber as String] as? Int })
    }

    func windowFrame(id: Int) -> SessionFrame? {
        guard id > 0, id <= Int(UInt32.max), let primary = NSScreen.screens.first,
            let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(id)) as? [[String: Any]],
            let info = list.first(where: { ($0[kCGWindowNumber as String] as? Int) == id }),
            let bounds = info[kCGWindowBounds as String] as? NSDictionary, let rect = CGRect(dictionaryRepresentation: bounds)
        else { return nil }
        let frame = WindowPlacement.appKitFrame(
            fromWindowServer: SessionFrame(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height),
            primaryHeight: primary.frame.height)
        return frame.isUsable ? frame : nil
    }

    func highestWindowNumber() -> Int? {
        guard let list = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else { return nil }
        return list.compactMap { $0[kCGWindowNumber as String] as? Int }.max()
    }

    var isFinderFrontmost: Bool { NSWorkspace.shared.frontmostApplication?.bundleIdentifier == Self.finderBundleID }

    var isOptionDown: Bool { NSEvent.modifierFlags.contains(.option) }
}

// MARK: the fake (SE_E2E=1 only)

/// A Finder that lives in the test: windows, the front app and ⌥ are what the driver says, closing a window removes it and is
/// remembered. Nothing here reaches the real Finder.
final class FakeFinderBridge: FinderBridge {
    var accessAnswer: FinderAccess = .allowed
    private(set) var windows: [FinderWindowInfo] = []
    /// Windows Finder lists that the window server does not show (minimised, on another Space).
    private(set) var hidden: Set<Int> = []
    private(set) var closed: [Int] = []
    private(set) var listCalls = 0
    private(set) var accessAsks = 0
    var isFinderFrontmost = false
    var isOptionDown = false
    /// What `NSRunningApplication.launchDate` says (the real Finder's is `nil`) and what the kernel says of the process: a test makes
    /// Finder (re)start by setting them.
    var reportedLaunchDate: Date? = Date(timeIntervalSince1970: 1_000_000)
    var processStart: Date? = Date(timeIntervalSince1970: 1_000_000)
    var finderLaunchDate: Date? { ProcessStart.effective(reportedLaunchDate: reportedLaunchDate, processStart: processStart) }
    /// A Finder that is slow (every Apple event takes this long), as the real one is.
    var delay: Duration = .milliseconds(60)

    func access(ask: Bool) async -> FinderAccess {
        if ask { accessAsks += 1 }
        return accessAnswer
    }

    /// A test makes the window server's list (`highestWindowNumber`) or Finder's list fail.
    var windowServerFails = false
    var listFails = false

    func listWindows() async -> [FinderWindowInfo]? {
        try? await Task.sleep(for: delay)
        listCalls += 1
        return accessAnswer == .allowed && !listFails ? windows : nil
    }

    private(set) var targetCalls = 0

    /// One window, as the real Finder answers: its folder, or none when there is no such window. A test can make Finder fail (`listFails`).
    func windowTarget(id: Int) async -> FinderWindowAnswer? {
        try? await Task.sleep(for: delay)
        targetCalls += 1
        guard accessAnswer == .allowed, !listFails else { return nil }
        // Finder's `bounds` (window-server coordinates) of a window the driver gave a frame: the conversion is its own inverse
        let bounds = frames[id].flatMap { frame in
            NSScreen.screens.first.map { WindowPlacement.appKitFrame(fromWindowServer: frame, primaryHeight: $0.frame.height) }
        }
        return FinderWindowAnswer(path: windows.first(where: { $0.id == id })?.path, bounds: bounds)
    }

    func close(windowID: Int) async -> Bool {
        try? await Task.sleep(for: delay)
        guard let index = windows.firstIndex(where: { $0.id == windowID }) else { return false }
        windows.remove(at: index)
        closed.append(windowID)
        return true
    }

    func onScreenWindowNumbers() -> Set<Int> { Set(windows.map(\.id)).subtracting(hidden) }
    /// Where each window is, as the driver said (AppKit coordinates); a window given no frame has none, as one the window server lost.
    private(set) var frames: [Int: SessionFrame] = [:]
    func windowFrame(id: Int) -> SessionFrame? { windows.contains { $0.id == id } ? frames[id] : nil }
    /// What the window server's list shows: a hidden window is not part of it (that is how a hidden one can be newer than the highest number).
    func highestWindowNumber() -> Int? { windowServerFails ? nil : max(1, windows.map(\.id).filter { !hidden.contains($0) }.max() ?? 1) }

    func add(id: Int, path: String?, hidden isHidden: Bool = false, frame: SessionFrame? = nil) {
        windows.append(FinderWindowInfo(id: id, path: path))
        if isHidden { hidden.insert(id) }
        frames[id] = frame
    }
    /// A hidden window comes into view (un-minimised, its Space came forward).
    func show(id: Int) { hidden.remove(id) }
    func removeAll() {
        windows.removeAll()
        hidden = []
        frames = [:]
    }
}
