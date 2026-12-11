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
        Task {
            let result = await Task.detached { AliasMaker.makeAliases(of: urls) }.value
            services.journal.record(.newFile, items: result.items)
            FileOpAlerts.shared.showFailures(result.failures, action: .create, on: ctx.window.window)
            let landed = result.landed.filter { $0.parentFolder == folder.fileNormalized }
            guard !landed.isEmpty else { return }
            await ListingWaiter.wait(for: landed, in: folder)
            guard let pane = ctx.model.pane(ctx.paneID), pane.path == folder.fileNormalized else { return }
            ctx.model.setSelection(ctx.paneID, landed)
        }
    }
}
