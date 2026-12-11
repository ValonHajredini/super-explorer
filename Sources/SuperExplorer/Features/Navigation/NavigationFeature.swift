import AppKit
import SuperExplorerCore

/// Back / Forward / Enclosing Folder / Open: the Go menu, File ▸ Open, the toolbar's navigation buttons and the
/// shortcuts (⌘[ ⌘] ⌘↑ ⌘O, plus ⌘↓ and Return which also open).
final class NavigationFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.commands.add(
            Command(
                id: "go.back", title: String(localized: "Back"), keys: KeyChord("cmd+["), menu: .go(10, order: 1), symbol: "chevron.left",
                when: { $0.pane.canGoBack }, run: { $0.model.goBack($0.paneID) }))
        app.commands.add(
            Command(
                id: "go.forward", title: String(localized: "Forward"), keys: KeyChord("cmd+]"), menu: .go(10, order: 2), symbol: "chevron.right",
                when: { $0.pane.canGoForward }, run: { $0.model.goForward($0.paneID) }))
        app.commands.add(
            Command(
                id: "go.enclosing", title: String(localized: "Enclosing Folder"), keys: KeyChord("cmd+up"), menu: .go(10, order: 3), symbol: "arrow.up",
                when: { $0.pane.canGoUp }, run: { $0.model.goUp($0.paneID) }))
        app.commands.add(
            Command(
                id: "file.open", title: String(localized: "Open"), keys: KeyChord("cmd+o"),
                extraKeys: [KeyChord("cmd+down")!, KeyChord("return")!, KeyChord("enter")!].compactMap { $0 },
                menu: .file(10, order: 1),
                when: { !$0.selection.isEmpty }, run: { Opening.open($0.selection, in: $0) }))

        app.toolbarItems.add(
            ToolbarItemContribution(
                id: "nav", order: 10, placement: .navigation, label: String(localized: "Navigation"),
                make: { _ in
                    ToolbarItems.commandGroup(
                        id: "nav", label: String(localized: "Navigation"),
                        commands: [
                            (id: "go.back", symbol: "chevron.left", label: String(localized: "Back")),
                            (id: "go.forward", symbol: "chevron.right", label: String(localized: "Forward")),
                            (id: "go.enclosing", symbol: "arrow.up", label: String(localized: "Enclosing Folder")),
                        ])
                }, refresh: nil))
    }
}

/// What "open" means for a selection: one folder → go into it; files and packages → their default app. (Several folders
/// open as tabs / windows once those exist.)
enum Opening {
    static func open(_ entries: [FileEntry], in ctx: CommandContext) {
        if entries.count == 1, let only = entries.first, only.isDirectory {
            ctx.model.navigate(ctx.paneID, to: only.url)
            return
        }
        for entry in entries where !entry.isDirectory {
            ctx.services.opener.open(entry.url)
        }
    }
}
