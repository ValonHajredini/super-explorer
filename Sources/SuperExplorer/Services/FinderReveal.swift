import AppKit
import SuperExplorerCore

/// "Show in Finder" from Super Explorer's own menus must reach FINDER. `NSWorkspace.activateFileViewerSelecting(_:)` asks the Mac's file
/// viewer (the global `NSFileViewer`), which is Super Explorer itself while X7's setting is on (or ForkLift while that holds it): the
/// request would come straight back as a tab here, and the user who chose "Show in Finder" would never see Finder.
///
/// - **Finder is the file viewer** (the normal case): the system call, no permission needed.
/// - **Anybody else is**: an Apple event to Finder (`reveal` the items, `activate`) — the Automation permission that X8 and the
///   put-back fallback ask for anyway. A refusal (or a Finder that does not answer) falls back to opening the folder above the
///   items with Finder as the app (`open(_:withApplicationAt:)`): the window shows without the selection, never the wrong app.
///
/// The Apple event runs on its own serial queue (Finder takes 50–200 ms), never on the main thread. The paths travel as parameters
/// of an AppleScript handler, never as part of the script's text.
enum FinderReveal {
    /// How a reveal is delivered.
    enum Route: String, Equatable {
        /// `NSWorkspace.activateFileViewerSelecting` — Finder is the Mac's file viewer, so that is Finder.
        case system
        /// Straight to Finder, around whoever the file viewer is.
        case finder
    }

    static func route(for owner: FileViewerSetting.Owner) -> Route { owner == .finder ? .system : .finder }

    nonisolated private static let queue = DispatchQueue(label: "app.superexplorer.finder-reveal", qos: .userInitiated)
    nonisolated private static let handler = "reveal_items"
    nonisolated private static let source = """
        on reveal_items(thePaths)
        	set theItems to {}
        	repeat with p in thePaths
        		set end of theItems to (POSIX file (contents of p)) as alias
        	end repeat
        	tell application "Finder"
        		reveal theItems
        		activate
        	end tell
        end reveal_items
        """

    /// Show `urls` in Finder, selected. Returns at once.
    static func reveal(_ urls: [URL]) {
        let paths = urls.map(\.path)
        queue.async {
            guard !run(paths: paths) else { return }
            DispatchQueue.main.async { openFolders(above: paths) }
        }
    }

    /// `true` when Finder did it.
    nonisolated private static func run(paths: [String]) -> Bool {
        guard let script = NSAppleScript(source: source) else { return false }
        let event = NSAppleEventDescriptor(
            eventClass: fourCC("ascr"), eventID: fourCC("psbr"),   // kASAppleScriptSuite, kASSubroutineEvent
            targetDescriptor: NSAppleEventDescriptor.currentProcess(), returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        event.setDescriptor(NSAppleEventDescriptor(string: handler), forKeyword: fourCC("snam"))   // keyASSubroutineName
        let list = NSAppleEventDescriptor.list()
        for (index, path) in paths.enumerated() { list.insert(NSAppleEventDescriptor(string: path), at: index + 1) }
        let parameters = NSAppleEventDescriptor.list()
        parameters.insert(list, at: 1)
        event.setDescriptor(parameters, forKeyword: fourCC("----"))   // keyDirectObject
        var error: NSDictionary?
        script.executeAppleEvent(event, error: &error)
        return error == nil
    }

    nonisolated private static func fourCC(_ code: String) -> FourCharCode {
        code.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
    }

    /// The fallback: the folder above each item opens in Finder (no selection, and no permission needed).
    @MainActor
    private static func openFolders(above paths: [String]) {
        guard let finder = NSWorkspace.shared.urlForApplication(withBundleIdentifier: FileViewerSetting.finderID) else { return }
        var seen = Set<String>()
        let folders = paths.compactMap { path -> URL? in
            let parent = (path as NSString).deletingLastPathComponent
            return seen.insert(parent).inserted ? URL(fileURLWithPath: parent, isDirectory: true) : nil
        }
        guard !folders.isEmpty else { return }
        NSWorkspace.shared.open(folders, withApplicationAt: finder, configuration: NSWorkspace.OpenConfiguration())
    }
}
