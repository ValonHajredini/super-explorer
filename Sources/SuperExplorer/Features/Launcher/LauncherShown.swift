import AppKit
import SuperExplorerCore

/// What the bar shows for a pane right now — the one answer the bar, the ⌥1…⌥9 commands and the menu lines all read, so a number
/// on a button is always the key that does it.
struct LauncherShown {
    struct Entry {
        let item: LauncherItem
        /// The app of an app item (commands have none). Items whose app is not installed are left out.
        let app: LauncherApp?
        var title: String { app?.name ?? item.commandTitle ?? "" }
    }

    /// The folder a launch acts on: the one selected subfolder, else the pane's folder.
    var target: URL
    var resolved: LauncherResolved
    /// The items that fit `target` and can run, in order — ⌥N is the Nth.
    var entries: [Entry]

    /// Reads `LauncherStore` state (sets, defaults, names), so a caller inside an observation loop follows every change to it.
    @MainActor
    static func current(pane: PaneState, selection: [FileEntry], store: LauncherStore = .shared) -> LauncherShown {
        let target = LauncherRules.launchTarget(folder: pane.path, selection: selection)
        let resolved = store.resolved(for: pane.path)
        let conditional = LauncherRules.needsNames(resolved.items)
        let matched = conditional ? store.matched(in: target) : []
        let entries = LauncherRules.visible(resolved.items, matched: matched).compactMap { item -> Entry? in
            if item.isCommand { return Entry(item: item, app: nil) }
            guard let app = LauncherApps.shared.app(for: item) else { return nil }
            return Entry(item: item, app: app)
        }
        return LauncherShown(target: target, resolved: resolved, entries: entries)
    }

    @MainActor
    static func current(_ ctx: CommandContext) -> LauncherShown {
        current(pane: ctx.pane, selection: ctx.selection)
    }
}
