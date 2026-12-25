import AppKit
import SuperExplorerCore

/// LB1 — the "Open here" bar: apps (and commands) that open the folder you are in, chosen per folder and inherited by its subfolders.
///
/// - The bar (`LauncherBarView`) is a `paneTops` contribution; ⌥1…⌥9 are File menu lines ("Open Here in Xcode"), shown only while
///   there is an Nth app; File ▸ Set Apps for This Folder… and the right-click ▸ Set Apps… open the setup sheet.
/// - **Seam for the preview pane (P1):** `Launcher.describe(folder:)` says which apps a folder uses and where they come from (the
///   folder card's "Apps for this folder — uses the launcher from <folder>"), and the command `launcher.setup` opens the sheet.
final class LauncherFeature: Feature {
    override class func register(in app: AppRegistry) {
        LauncherStore.shared.start()

        app.paneTops.add(PaneTopContribution(id: "launcher.bar", order: 10) { ctx in LauncherBarView(context: ctx) })

        // ⌥1 … ⌥9: the Nth app of the bar (File menu lines that only exist while the bar has an Nth)
        for number in 1...LauncherRules.shortcutCount {
            app.commands.add(
                Command(
                    id: "launcher.open\(number)", order: 100 + number, title: String(localized: "Open Here in App \(number)"),
                    keys: KeyChord("opt+\(number)"), menu: .file(12, order: number),
                    when: { ctx in !ctx.pane.isSearching && !isBlocked(in: ctx) && nth(number, in: ctx) != nil },
                    menuTitle: { ctx in
                        nth(number, in: ctx).map { String(localized: "Open Here in \($0.entry.title)") } ?? String(localized: "Open Here in App \(number)")
                    },
                    menuHidden: { ctx in nth(number, in: ctx) == nil },
                    run: { ctx in
                        guard let (entry, target) = nth(number, in: ctx) else { return }
                        LauncherLaunch.run(entry.item, folder: target, in: ctx.window.window)
                    }))
        }

        app.commands.add(
            Command(
                id: "launcher.setup", order: 120, title: String(localized: "Set Apps for This Folder…"), menu: .file(12, order: 20),
                when: { ctx in !ctx.pane.isSearching },
                run: { ctx in
                    guard let window = ctx.window.window else { return }
                    LauncherSetupSheet.present(folder: ctx.path, in: window)
                }))

        app.commands.add(
            Command(
                id: "launcher.add-app", order: 121, title: String(localized: "Add App to This Folder…"),
                when: { ctx in !ctx.pane.isSearching },
                run: { ctx in
                    guard let window = ctx.window.window else { return }
                    LauncherSetupSheet.present(folder: ctx.path, in: window, pickAppFirst: true)
                }))

        // right-click a folder ▸ Set Apps… (the background menu stays Finder's short one: the current folder's apps are File ▸ Set Apps for
        // This Folder…, the bar's own menu and "Add app")
        app.contextMenuItems.add(
            ContextMenuContribution(
                id: "launcher.setup", order: 44, group: 40, title: { _ in String(localized: "Set Apps…") },
                when: { ctx in
                    !ctx.pane.isSearching && setupFolder(in: ctx) != nil
                },
                run: { ctx in
                    guard let window = ctx.window.window else { return }
                    LauncherSetupSheet.present(folder: setupFolder(in: ctx) ?? ctx.path, in: window)
                }))

        // test handle: a test cannot complete a native drag session, so this hands the sheet's table the calls a drop makes
        if AppServices.shared.environment.isE2E {
            app.commands.add(
                Command(id: "launcher.e2e-drag", order: 910, title: "E2E Launcher Sheet Drag") { ctx in
                    LauncherSetupSheet.runE2EDrag(in: ctx.window.window)
                })
            // …and the active pane's bar makes its buttons a thousand times: what that leaves behind would grow for as long as the app runs
            app.commands.add(
                Command(id: "launcher.e2e-rebuild", order: 911, title: "E2E Rebuild the Launcher Bar 1000 Times") { ctx in
                    @MainActor func bar(in view: NSView) -> LauncherBarView? {
                        if let bar = view as? LauncherBarView { return bar }
                        return view.subviews.lazy.compactMap(bar(in:)).first
                    }
                    ctx.window.window?.contentViewController?.paneController(ctx.paneID).flatMap { bar(in: $0.view) }?.e2eRebuild(1000)
                })
        }

        app.testState.add(TestStateContribution(id: "launcher") { stateJSON() })
    }

    // MARK: helpers

    /// The Nth shown app of the pane and the folder it would open (nil = there is no Nth).
    @MainActor
    private static func nth(_ number: Int, in ctx: CommandContext) -> (entry: LauncherShown.Entry, target: URL)? {
        let shown = LauncherShown.current(ctx)
        guard shown.entries.indices.contains(number - 1) else { return nil }
        return (shown.entries[number - 1], shown.target)
    }

    /// ⌥1 typed into a text field is the field's (a search, a rename — and on a German keyboard ⌥5…⌥9 type `[ ] | { }`), and a sheet
    /// over the window has the keyboard: the shortcut stands back in both. The text field may be in another window of the app that
    /// has the keyboard (Settings, a popover), so the key window is asked too. A disabled menu line leaves the key to the field.
    @MainActor
    private static func isBlocked(in ctx: CommandContext) -> Bool {
        guard let window = ctx.window.window else { return true }
        if window.attachedSheet != nil || window.firstResponder is NSText { return true }
        if let key = NSApp.keyWindow, key !== window, key.firstResponder is NSText || key.attachedSheet != nil { return true }
        return false
    }

    /// The one selected real folder, if that is what is selected.
    @MainActor
    private static func setupFolder(in ctx: CommandContext) -> URL? {
        guard ctx.pane.selection.count == 1 else { return nil }  // never build a 100,000-entry selection to learn it is not one folder
        let selection = ctx.selection
        guard selection.count == 1, let one = selection.first, one.isDirectory, !one.isPackage else { return nil }
        return one.url
    }

    @MainActor
    private static func stateJSON() -> Any {
        let store = LauncherStore.shared
        func json(_ item: LauncherItem) -> [String: Any] {
            var out: [String: Any] = ["id": item.id, "when": item.showWhen.summary]
            switch item.kind {
            case .app(let path, let bundleID):
                out["kind"] = "app"
                out["path"] = path
                out["bundleID"] = bundleID ?? ""
                out["title"] = LauncherApps.shared.app(for: item)?.name ?? ""
            case .command(let label, let command):
                out["kind"] = "command"
                out["title"] = item.commandTitle ?? ""
                out["label"] = label
                out["command"] = command
            }
            return out
        }
        var sets: [String: Any] = [:]
        for (folder, set) in store.sets { sets[folder] = ["inherit": set.inherit, "items": set.items.map(json)] as [String: Any] }

        var bar: Any = NSNull()
        if let context = AppServices.shared.windows.focused?.context {
            let pane = context.model.activePane
            let shown = LauncherShown.current(pane: pane, model: context.model)
            let origin = LauncherOrigin.label(for: pane.path.path, resolved: shown.resolved, rootName: String(localized: "Macintosh HD"))
            let view = context.window?.contentViewController?.paneController(pane.id)?.view.firstDescendant(LauncherBarView.self)
            bar = [
                "fit": view?.fitState ?? [:],
                "hidden": pane.isSearching, "target": shown.target.path, "setFolder": shown.resolved.folder, "isDefault": shown.resolved.isDefault,
                "origin": origin.text,
                "items": shown.entries.enumerated().map { index, entry -> [String: Any] in
                    ["id": entry.item.id, "title": entry.title, "shortcut": index < LauncherRules.shortcutCount ? index + 1 : 0, "isCommand": entry.item.isCommand]
                },
            ] as [String: Any]
        }
        let launches = store.launches.map { launch -> [String: Any] in
            switch launch.target {
            case .app(let path): ["folder": launch.folder, "app": path]
            case .command(let command, let script): ["folder": launch.folder, "command": command, "script": script]
            }
        }
        return [
            "sets": sets, "bar": bar, "launches": launches,
            "defaults": store.defaultItems.map(json), "e2eDrag": LauncherSetupSheet.lastE2EDrag,
            // how much work the bars have made so far: at rest neither number grows (X28)
            "work": ["folderReads": store.fits.reads, "rebuilds": LauncherBarView.rebuilds],
        ] as [String: Any]
    }
}

/// What other features ask the launcher (P1's folder card…).
enum Launcher {
    /// Which apps `folder` uses and where they come from — `apps` are the installed ones in order (conditions not applied).
    @MainActor
    static func describe(folder: URL) -> LauncherStore.Description { LauncherStore.shared.describe(folder: folder) }

    /// The command that opens the setup sheet for the active pane's folder (`CommandDispatcher.shared.run(commandID:)`).
    static let setupCommandID = "launcher.setup"
}

extension NSView {
    /// The first view of this type below this one (depth first).
    func firstDescendant<T: NSView>(_ type: T.Type) -> T? {
        for view in subviews {
            if let found = view as? T ?? view.firstDescendant(type) { return found }
        }
        return nil
    }
}
