import AppKit
import SuperExplorerCore

/// ⌘C / ⌘X / ⌘V through the system pasteboard, so it works both ways with Finder: a copy writes the items as file URLs
/// (`public.file-url`, one pasteboard item each — what Finder writes and reads), and a paste reads whatever file URLs are there, from
/// Hap or from Finder. ⌘X writes the same and also remembers the items as *cut* (`CutMark`): they look dimmed until a ⌘V
/// moves them. Under `SE_E2E=1` a private named pasteboard stands in for the general one (never the developer's clipboard).
final class ClipboardState {
    static let shared = ClipboardState(pasteboard: ClipboardState.makePasteboard())

    /// Posted when the set of cut items changed (rows and tiles repaint their dimming from `isCut`).
    static let cutMarksDidChange = Notification.Name("SuperExplorer.Clipboard.cutMarksDidChange")
    /// How faded a cut item is drawn.
    static let cutAlpha: CGFloat = 0.45

    let pasteboard: NSPasteboard
    private(set) var cut: CutMark? {
        didSet { if cut != oldValue { NotificationCenter.default.post(name: Self.cutMarksDidChange, object: self) } }
    }
    private var cutSet: Set<URL> = []

    init(pasteboard: NSPasteboard) { self.pasteboard = pasteboard }

    private static func makePasteboard() -> NSPasteboard {
        let env = AppServices.shared.environment
        if let name = env.pasteboardName { return NSPasteboard(name: NSPasteboard.Name(name)) }
        return .general
    }

    // MARK: writing

    /// ⌘C: the items go on the pasteboard; nothing is marked cut (an earlier cut is forgotten — the pasteboard changed).
    func copy(_ urls: [URL]) {
        write(urls)
        cut = nil
        cutSet = []
    }

    /// ⌘X: like a copy, and the items are marked cut until pasted (or until anything else is copied).
    func cut(_ urls: [URL]) {
        write(urls)
        let mark = CutMark(urls: urls, changeCount: pasteboard.changeCount)
        cutSet = Set(mark.urls)
        cut = mark
    }

    private func write(_ urls: [URL]) {
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
    }

    // MARK: reading

    /// The file URLs on the pasteboard (normalised), in order; empty when there are none (text, an image…).
    var pastedURLs: [URL] {
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return objects.map(\.fileNormalized)
    }

    /// Cheap enough for menu validation: is there a file on the pasteboard?
    var hasFiles: Bool { pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) }

    /// What ⌘V does with what is on the pasteboard now: the items, and copy or move (a move only for our own untouched cut).
    func readForPaste(forceMove: Bool = false) -> (urls: [URL], mode: PasteMode, changeCount: Int) {
        dropStaleCut()
        let count = pasteboard.changeCount
        let urls = pastedURLs
        let mode = forceMove ? PasteMode.move : ClipboardPlan.pasteMode(cut: cut, pasteboardChangeCount: count, pasted: urls)
        return (urls, mode, count)
    }

    /// Is this item marked cut? (Rows and tiles dim themselves with it.)
    func isCut(_ url: URL) -> Bool { !cutSet.isEmpty && cutSet.contains(url.fileNormalized) }

    var cutURLs: [URL] { cut?.urls ?? [] }

    // MARK: after a paste

    /// Called when a paste finished. A move has put the items in a new home, so the cut mark goes and, if nobody wrote to the
    /// pasteboard since it was read (`readAtChangeCount`), the now-stale URLs on it go too.
    func pasted(_ mode: PasteMode, readAtChangeCount: Int) {
        guard mode == .move else { return }
        if ClipboardPlan.shouldClearPasteboardAfterMove(readAtChangeCount: readAtChangeCount, now: pasteboard.changeCount) {
            pasteboard.clearContents()
        }
        cut = nil
        cutSet = []
    }

    /// A cut mark whose pasteboard was overwritten (a ⌘C in Finder, another app) is stale: forget it.
    func dropStaleCut() {
        if let cut, cut.changeCount != pasteboard.changeCount {
            self.cut = nil
            cutSet = []
        }
    }
}
