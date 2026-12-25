import AppKit
import SuperExplorerCore

/// File ▸ Make Alias (⌃⌘A, and the line in the right-click menu): a Finder alias next to each selected item (`AliasMaker`, Core), which
/// is then what is selected — as after Duplicate. Recorded in the journal as a created file, so undo takes the alias away.
enum MakeAlias {
    static func run(_ ctx: CommandContext) {
        let urls = ctx.selection.map(\.url)
        guard !urls.isEmpty else { return }
        let folder = ctx.path
        let services = AppServices.shared
        let arrivals = Arrivals()
        Task {
            let result = await Task.detached { AliasMaker.makeAliases(of: urls) }.value
            services.journal.record(.newFile, items: result.items)
            FileOpAlerts.shared.showFailures(result.failures, action: .create, on: ctx.window.window)
            await arrivals.select(result.landed, in: folder, pane: ctx.paneID)
        }
    }
}
