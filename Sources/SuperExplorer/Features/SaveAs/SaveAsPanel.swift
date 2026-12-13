import AppKit
import SuperExplorerCore

/// The save panel on screen and what happens when it says Save. One per window (it is that window's sheet).
final class SaveAsSession: NSObject, NSOpenSavePanelDelegate {
    let panel = SaveAs.expandedPanel()
    let source: URL
    let context: CommandContext
    /// The folder the panel opened in.
    let folder: URL
    /// The panel's answer, when the test gave one instead of the panel (e2e).
    var testChoice: (url: URL, tags: [String]?)?

    init(source: URL, context: CommandContext, folder: URL) {
        self.source = source
        self.context = context
        self.folder = folder
    }

    /// The panel asks before it closes on Save: a choice that would destroy or swallow the original keeps it open and says why.
    func panel(_ sender: Any, validate url: URL) throws {
        guard let refusal = SaveAsRules.refusal(source: source, destination: url) else { return }
        throw NSError(
            domain: "app.superexplorer.save-as", code: 1,
            userInfo: [NSLocalizedDescriptionKey: refusal.sentence(for: source.lastPathComponent)])
    }
}

@MainActor
enum SaveAs {
    private static var sessions: [SaveAsSession] = []
    private static var presented = 0
    /// What the test's Save was answered with (e2e).
    private static var lastRefusal: String?
    private static var askedToReplace = 0

    // MARK: presenting

    /// The item's tags are read first (off the main thread), then the panel goes up.
    static func present(_ ctx: CommandContext) {
        guard ctx.selection.count == 1, let entry = ctx.selection.first, let window = ctx.window.window else { return }
        let source = entry.url
        // a virtual list (tags, search of this Mac) has no folder of its own: start where the item is
        let folder = ctx.pane.listsFolder ? ctx.path : source.parentFolder
        let isLink = entry.isSymlink
        Task {
            // a symbolic link's tags would be its target's: the panel shows no tags for it
            let tags: [FinderTag]? = isLink ? nil : await Task.detached(priority: .userInitiated) { TagStorage.read(source) }.value
            guard window.attachedSheet == nil, !sessions.contains(where: { $0.panel.sheetParent === window }) else { return }
            // e2e only: what AppKit itself notes down about the panel (its size, the last folder) goes back afterwards
            if AppServices.shared.environment.isE2E, savedPanelState == nil { savedPanelState = panelState() }
            show(SaveAsSession(source: source, context: ctx, folder: folder), name: entry.name, tags: tags, on: window)
        }
    }

    /// A save panel that opens as the full browser (sidebar, columns, New Folder), not as the one-line panel. The panel runs in
    /// another process and takes this from the app's saved preferences (a registered or launch-argument default does not reach
    /// it) **as they are when `NSSavePanel` is created** — so they say "expanded" for that one moment, and then go back to what the
    /// user had: their preference is never changed.
    static func expandedPanel() -> NSSavePanel {
        let keys = ["NSNavPanelExpandedStateForSaveMode", "NSNavPanelExpandedStateForSaveMode2"]
        let before = ownPreferences()
        for key in keys { UserDefaults.standard.set(true, forKey: key) }
        defer { for key in keys { UserDefaults.standard.set(before[key], forKey: key) } }  // `nil` removes it
        return NSSavePanel()
    }

    /// What is saved in the app's own preferences domain (no launch arguments, no system-wide values).
    private static func ownPreferences() -> [String: Any] {
        Bundle.main.bundleIdentifier.flatMap { UserDefaults.standard.persistentDomain(forName: $0) } ?? [:]
    }

    /// e2e: every app under test shares the installed app's preferences domain, and a test must leave it as it found it.
    private static var savedPanelState: [String: Any]?

    private static func panelState() -> [String: Any] { ownPreferences().filter { isPanelKey($0.key) } }

    private static func isPanelKey(_ key: String) -> Bool {
        ["NSNav", "NSOSP", "NSWindow Frame NSNav"].contains { key.hasPrefix($0) }
    }

    private static func restorePanelState() {
        guard let saved = savedPanelState, sessions.isEmpty else { return }
        savedPanelState = nil
        for key in Set(panelState().keys).union(saved.keys) { UserDefaults.standard.set(saved[key], forKey: key) }
    }

    private static func show(_ session: SaveAsSession, name: String, tags: [FinderTag]?, on window: NSWindow) {
        let panel = session.panel
        panel.directoryURL = session.folder
        panel.nameFieldStringValue = name
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.canSelectHiddenExtension = false
        panel.treatsFilePackagesAsDirectories = false
        panel.showsHiddenFiles = session.context.pane.showHidden
        panel.showsTagField = tags != nil
        if let tags { panel.tagNames = tags.map(\.name) }
        panel.delegate = session
        sessions.append(session)
        presented += 1
        panel.beginSheetModal(for: window) { response in
            sessions.removeAll { $0 === session }
            // on the next turn: after whatever the closing panel still writes
            DispatchQueue.main.async { restorePanelState() }
            if let choice = session.testChoice {
                save(session, to: choice.url, tagNames: choice.tags ?? (tags.map { $0.map(\.name) }))
            } else if response == .OK, let url = panel.url {
                save(session, to: url, tagNames: tags == nil ? nil : panel.tagNames)
            }
        }
    }

    // MARK: saving

    private static func save(_ session: SaveAsSession, to chosen: URL, tagNames: [String]?) {
        let source = session.source
        let context = session.context
        // the panel spells folders its own way (`/tmp` for `/private/tmp`): use the app's spelling where it is the same folder
        let destination = SaveAsRules.respelled(chosen, like: [context.path, session.folder, source.parentFolder])
        // the panel asks "Replace?" itself before it closes: a name that is taken now is one the user said yes to
        let replacing = SaveAsRules.isTaken(destination)
        let tags = tagNames.map { names in names.map { FinderTag(name: $0, color: TagStore.shared.color(named: $0)) } }
        let window = context.window.window
        let folder = destination.parentFolder
        let center = TransferCenter.shared
        let transfer = center.begin(kind: .copy, sources: [source], destination: folder, window: window)
        Task {
            let result = await center.run(
                transfer, sources: [source], mode: .copy,
                work: { ops, tracker in ops.saveAs(source, to: destination, replacing: replacing, tags: tags, transfer: tracker) },
                finished: { result in
                    let journal = AppServices.shared.journal
                    if result.copy != nil {
                        journal.record(.saveAs, items: result.journalItems)
                    } else if let replaced = result.replaced {
                        // the copy did not land and the old item could not be put back: it is in the Trash, and ⌘Z restores it
                        journal.record(.trash, items: [replaced])
                    }
                })
            if result.copy == nil, let left = result.replaced?.from {
                // the worst case: say where the old item went, and why nothing took its place
                let why = result.failures.first.map { $0.reason.sentence + " " } ?? ""
                FileOpAlerts.shared.show(
                    title: String(localized: "“\(left.lastPathComponent)” is in the Trash."),
                    detail: why + String(localized: "The copy couldn’t be saved in its place. Choose Edit ▸ Undo to put it back."), on: window)
            } else {
                FileOpAlerts.shared.showFailures(result.failures, action: .saveAs, on: window)
            }
            guard let landed = result.copy?.to else { return }
            if result.tagsFailed {
                FileOpAlerts.shared.show(
                    title: String(localized: "“\(landed.lastPathComponent)” was saved, but its tags couldn’t be set."), on: window)
            }
            await reveal(landed, in: context)
        }
    }

    /// The copy is selected when the pane shows the folder it landed in.
    private static func reveal(_ url: URL, in ctx: CommandContext) async {
        let folder = url.parentFolder
        guard let pane = ctx.model.pane(ctx.paneID), pane.listsFolder, pane.path == folder else { return }
        await ListingWaiter.wait(for: [url], in: folder)
        guard let now = ctx.model.pane(ctx.paneID), now.path == folder else { return }
        ctx.model.setSelection(ctx.paneID, [url])
    }

    // MARK: test seam (e2e)

    private struct Choice: Decodable {
        var path: String
        var tags: [String]?
        /// The answer to the panel's "Replace?" when something is there.
        var replace: Bool?
    }

    /// What pressing Save in the panel does, with the choice in `<userData>/save-as-choice.json`: the panel's own check, its
    /// "Replace?" question, then the panel closes and its answer is taken from the file.
    static func testConfirm() {
        let file = AppServices.shared.environment.userData.appendingPathComponent("save-as-choice.json")
        guard let session = sessions.last, let data = try? Data(contentsOf: file), let choice = try? JSONDecoder().decode(Choice.self, from: data)
        else { return }
        let url = URL(fileURLWithPath: choice.path)
        do {
            try session.panel(session.panel, validate: url)
        } catch {
            lastRefusal = error.localizedDescription
            return
        }
        if SaveAsRules.isTaken(url), choice.replace != true {
            askedToReplace += 1  // the panel's question, answered with Cancel: it stays up
            return
        }
        session.testChoice = (url, choice.tags)
        session.panel.cancel(nil)
    }

    static func testCancel() { sessions.last?.panel.cancel(nil) }

    static var testState: [String: Any] {
        var state: [String: Any] = ["presented": presented, "askedToReplace": askedToReplace]
        state["refused"] = lastRefusal ?? NSNull() as Any
        guard let session = sessions.last else {
            state["panel"] = NSNull()
            return state
        }
        let panel = session.panel
        // where the sheet sits in its window, from the window's top-left corner (the test's picture)
        let frame = panel.sheetParent?.frame ?? panel.frame
        state["panel"] = [
            "rect": [panel.frame.minX - frame.minX, frame.maxY - panel.frame.maxY, panel.frame.width, panel.frame.height],
            "class": String(describing: type(of: panel)), "isSheet": panel.sheetParent?.attachedSheet === panel, "visible": panel.isVisible,
            "expanded": panel.isExpanded, "name": panel.nameFieldStringValue, "directory": panel.directoryURL?.path ?? "",
            "showsTagField": panel.showsTagField, "tags": panel.tagNames ?? [], "canCreateDirectories": panel.canCreateDirectories,
            "width": panel.frame.width, "windowNumber": panel.windowNumber,
        ] as [String: Any]
        return state
    }
}
