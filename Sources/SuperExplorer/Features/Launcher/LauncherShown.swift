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
    /// What `target` holds, when an item asks about it (nil = no condition, the folder is never read). A bar keeps it while it shows
    /// the folder, so it is not forgotten (`LauncherFits`).
    var fit: LauncherFolderFit?

    /// Reads `LauncherStore` state (sets, defaults) and what this one folder holds, so a caller inside an observation loop follows every
    /// change to them.
    @MainActor
    static func current(pane: PaneState, selection: [FileEntry], store: LauncherStore = .shared) -> LauncherShown {
        let target = LauncherRules.launchTarget(folder: pane.path, selection: selection)
        let resolved = store.resolved(for: pane.path)
        let fit = LauncherRules.needsNames(resolved.items) ? store.fits.fit(for: target) : nil
        let entries = LauncherRules.visible(resolved.items, matched: fit?.matched ?? []).compactMap { item -> Entry? in
            if item.isCommand { return Entry(item: item, app: nil) }
            guard let app = LauncherApps.shared.app(for: item) else { return nil }
            return Entry(item: item, app: app)
        }
        return LauncherShown(target: target, resolved: resolved, entries: entries, fit: fit)
    }

    @MainActor
    static func current(_ ctx: CommandContext) -> LauncherShown {
        current(pane: ctx.pane, model: ctx.model)
    }

    /// The same for a pane of `model`. Only ONE selected entry can be the target, so the selected entries are looked up only then:
    /// building them for ⌘A in a 100,000-row folder compares every row (~35 ms on the main thread, measured with L1's big folder) —
    /// work the bar would do on every selection change for an answer that is "the pane's folder" anyway.
    @MainActor
    static func current(pane: PaneState, model: BrowserModel, store: LauncherStore = .shared) -> LauncherShown {
        current(pane: pane, selection: pane.selection.count == 1 ? model.selectedEntries(pane.id) : [], store: store)
    }
}
