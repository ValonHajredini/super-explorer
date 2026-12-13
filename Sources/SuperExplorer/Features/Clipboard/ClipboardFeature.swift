import AppKit
import SuperExplorerCore

/// Copy (⌘C), Cut (⌘X), Paste (⌘V) and Move Item Here (⌥⌘V) through the system pasteboard. The Edit menu keeps its standard
/// items (`copy:` `cut:` `paste:`); with a file list focused those travel the responder chain to the window controller, which runs
/// the commands below (`BrowserWindowController.copy(_:)`), and a text field being edited takes them itself.
final class ClipboardFeature: Feature {
    override class func register(in app: AppRegistry) {
        let clipboard = ClipboardState.shared
        let hasSelection: @MainActor (CommandContext) -> Bool = { !$0.isEditingText && !$0.selection.isEmpty }
        let canPaste: @MainActor (CommandContext) -> Bool = { !$0.isEditingText && $0.pane.listsFolder && clipboard.hasFiles }

        // no `menu` / `keys`: the standard Edit-menu items reach these through the responder chain
        app.commands.add(
            Command(id: "edit.copy", order: 20, title: "Copy", symbol: "doc.on.doc", when: hasSelection, run: { clipboard.copy($0.selection.map(\.url)) }))
        app.commands.add(
            Command(id: "edit.cut", order: 21, title: "Cut", symbol: "scissors", when: hasSelection, run: { clipboard.cut($0.selection.map(\.url)) }))
        app.commands.add(
            Command(id: "edit.paste", order: 22, title: "Paste", symbol: "doc.on.clipboard", when: canPaste, run: { FileOpsRunner.paste($0) }))
        // Finder's "Move Item Here" (⌥⌘V): move what ⌘C copied
        app.commands.add(
            Command(
                id: "file.move-here", order: 23, title: "Move Item Here", keys: KeyChord("cmd+opt+v"), menu: .edit(10, order: 1),
                when: canPaste, run: { FileOpsRunner.paste($0, forceMove: true) }))

        func add(
            _ id: String, order: Int, _ title: @escaping @MainActor (CommandContext) -> String,
            when: @escaping @MainActor (CommandContext) -> Bool, run: @escaping @MainActor (CommandContext) -> Void, symbol: String? = nil
        ) {
            app.contextMenuItems.add(ContextMenuContribution(id: id, order: order, group: 30, title: title, when: when, run: run, symbol: symbol))
        }
        add("clipboard.ctx.copy", order: 1, { FileMenuTitles.copy($0.selection.map(\.name)) }, when: { !$0.selection.isEmpty }, run: { clipboard.copy($0.selection.map(\.url)) }, symbol: "doc.on.doc")
        add("clipboard.ctx.cut", order: 2, { FileMenuTitles.cut($0.selection.map(\.name)) }, when: { !$0.selection.isEmpty }, run: { clipboard.cut($0.selection.map(\.url)) }, symbol: "scissors")
        add("clipboard.ctx.paste", order: 3, { _ in FileMenuTitles.paste(count: clipboard.pastedURLs.count) }, when: { $0.selection.isEmpty && clipboard.hasFiles }, run: { FileOpsRunner.paste($0) }, symbol: "doc.on.clipboard")

        // another app's copy makes our cut mark stale: look again whenever we come to the front
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { clipboard.dropStaleCut() }
        }

        app.testState.add(
            TestStateContribution(id: "clipboard") {
                [
                    "dimmed": dimmedRows(),
                    "cut": clipboard.cutURLs.map(\.path),
                    "pasteboard": clipboard.pastedURLs.map(\.path),
                    "pasteboardName": clipboard.pasteboard.name.rawValue,
                ] as [String: Any]
            })
    }
}

/// The rows of the focused window whose cells are drawn faded (what a cut item looks like) — for the test driver.
@MainActor
private func dimmedRows() -> [String] {
    var found: [String] = []
    func walk(_ view: NSView) {
        if let row = view as? EntryRowView, let url = row.entryURL, row.subviews.contains(where: { $0.alphaValue < 1 }) { found.append(url.path) }
        for sub in view.subviews { walk(sub) }
    }
    if let content = AppServices.shared.windows.focused?.window?.contentView { walk(content) }
    return found.sorted()
}
