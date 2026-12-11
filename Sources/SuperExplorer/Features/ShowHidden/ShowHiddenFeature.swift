import SuperExplorerCore

/// View ▸ Show Hidden Files (⇧⌘.): hidden files are hidden until the pane asks for them.
final class ShowHiddenFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.commands.add(
            Command(
                id: "view.toggle-hidden", title: String(localized: "Show Hidden Files"), keys: KeyChord("cmd+shift+."), menu: .view(10, order: 1),
                checked: { $0.pane.showHidden },
                run: { ctx in ctx.model.setShowHidden(ctx.paneID, !ctx.pane.showHidden) }))
    }
}
