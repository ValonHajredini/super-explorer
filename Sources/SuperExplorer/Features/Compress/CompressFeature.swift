import AppKit
import SuperExplorerCore

/// Compress (I2; Hap's E2.6): File ▸ Compress “name” / Compress 3 Items, and the same line of the right-click menu
/// (`ContextMenuFeature` keeps its place in Finder's block and shows it once this command exists). The ZIP lands next to the
/// items, is selected, never replaces anything, and ⌘Z removes it. The work is `FileOperations.compress` (Core), run as a transfer:
/// one that takes a while shows in the toolbar with a Cancel button.
final class CompressFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.commands.add(
            Command(
                id: "file.compress", order: 55, title: String(localized: "Compress"), menu: .file(20, order: 1), symbol: "doc.zipper",
                when: { !$0.isEditingText && !$0.selection.isEmpty },
                menuTitle: { $0.selection.isEmpty ? String(localized: "Compress") : ContextMenuTitles.compress($0.selection.map(\.name)) },
                run: { CompressRunner.run($0) }))
    }
}

@MainActor
enum CompressRunner {
    static func run(_ ctx: CommandContext) {
        let sources = CompressPlan.sources(ctx.selection.map(\.url))
        guard let first = sources.first else { return }
        let folder = first.parentFolder
        let center = TransferCenter.shared
        // `begin` is synchronous: transfers keep the order of the user's actions
        let transfer = center.begin(kind: .compress, sources: sources, destination: folder, window: ctx.window.window)
        Task {
            let result = await center.run(
                transfer, sources: sources, mode: .copy, measure: false,
                work: { ops, tracker in ops.compress(sources, transfer: tracker) },
                finished: { result in AppServices.shared.journal.record(.compress, items: result.items) })
            FileOpAlerts.shared.showFailures(result.failures, action: .compress, on: ctx.window.window)
            await follow(result.landed, ctx: ctx, folder: folder)
        }
    }

    /// The archive is selected in the pane that shows its folder (Finder selects what it just made).
    private static func follow(_ urls: [URL], ctx: CommandContext, folder: URL) async {
        guard !urls.isEmpty else { return }
        await ListingWaiter.wait(for: urls, in: folder)
        guard let pane = ctx.model.pane(ctx.paneID), pane.path == folder else { return }
        ctx.model.setSelection(ctx.paneID, urls)
    }
}
