import AppKit
import SuperExplorerCore

/// Get Info (I1): ⌘I opens an info window for each selected item (the folder you are in when nothing is selected), ⌃⌘I one summary
/// window for the selection, ⌥⌘I Finder's Inspector — one floating panel that follows the selection.
///
/// The right-click "Get Info" line is C1's: it registers `forCommand("file.get-info")`, so it appears once that story is in
/// and needs nothing from here.
final class GetInfoFeature: Feature {
    override class func register(in app: AppRegistry) {
        app.commands.add(
            Command(
                id: "file.get-info", order: 30, title: String(localized: "Get Info"), keys: KeyChord("cmd+i"),
                menu: .file(20, order: 0), symbol: "info.circle",
                run: { ctx in
                    GetInfoCoordinator.shared.open(targets(of: ctx), askingOn: ctx.window.window)
                }))

        // Finder shows this one while ⌃⌘ is held; here it is its own line while two or more items are selected
        app.commands.add(
            Command(
                id: "file.get-summary-info", order: 31, title: String(localized: "Show Summary Info"), keys: KeyChord("cmd+ctrl+i"),
                extraKeys: [KeyChord("cmd+ctrl+i")].compactMap { $0 }, menu: .file(20, order: 0), symbol: "info.circle",
                when: { $0.selection.count > 1 },
                menuHidden: { $0.selection.count < 2 },
                run: { ctx in GetInfoCoordinator.shared.openSummary(ctx.selection.map(\.url)) }))

        app.commands.add(
            Command(
                id: "file.show-inspector", order: 32, title: String(localized: "Show Inspector"), keys: KeyChord("cmd+alt+i"),
                menu: .file(20, order: 0), symbol: "sidebar.right",
                menuTitle: { _ in GetInfoInspector.shared.isShown ? String(localized: "Hide Inspector") : String(localized: "Show Inspector") },
                run: { _ in GetInfoInspector.shared.toggle() }))

        app.testState.add(TestStateContribution(id: "get-info") { GetInfoProbe.state() })

        // test seam (e2e only): keep folder walks from starting, so a test can look at "Calculating…" and at closing the window
        // while one is running
        if AppServices.shared.environment.isE2E { registerTestSeams(in: app) }
    }

    /// The items ⌘I means: the selection, else the folder the pane shows.
    @MainActor static func targets(of ctx: CommandContext) -> [URL] {
        let selection = ctx.selection
        return selection.isEmpty ? [ctx.path] : selection.map(\.url)
    }

    /// e2e only. A native pop-up menu cannot be clicked by the driver (it runs its own tracking loop), so the choices the window's
    /// menus offer are also commands here; they act on the newest Get Info window.
    ///   `get-info.test.hold-walks` / `release-walks`   keep folder walks from starting (to look at "Calculating…", to close mid-walk)
    ///   `get-info.test.set.<owner|group|everyone>.<readWrite|readOnly|writeOnly|none>`   the permission pop-ups
    ///   `get-info.test.open-with.other` / `.default`   the Open with pop-up: the first app that is not the default / the default
    ///   `get-info.test.change-all`                     the "Change All…" button
    private static func registerTestSeams(in app: AppRegistry) {
        func newest() -> GetInfoModel? { GetInfoCoordinator.shared.controllers.last?.model }
        app.commands.add(
            Command(
                id: "get-info.test.hold-walks", order: 900, title: "Get Info: hold folder walks (test)",
                run: { _ in GetInfoWalkStats.shared.hold(true) }))
        app.commands.add(
            Command(
                id: "get-info.test.release-walks", order: 901, title: "Get Info: release folder walks (test)",
                run: { _ in GetInfoWalkStats.shared.hold(false) }))
        let privileges: [(String, GetInfoPrivilege)] = [
            ("readWrite", .readWrite), ("readOnly", .readOnly), ("writeOnly", .writeOnly), ("none", .none),
        ]
        for permissionClass in GetInfoPermissionClass.allCases {
            for (name, privilege) in privileges {
                app.commands.add(
                    Command(
                        id: "get-info.test.set.\(permissionClass.rawValue).\(name)", order: 910,
                        title: "Get Info: \(permissionClass.rawValue) \(name) (test)",
                        run: { _ in newest()?.setPrivilege(privilege, for: permissionClass) }))
            }
        }
        app.commands.add(
            Command(
                id: "get-info.test.open-with.other", order: 920, title: "Get Info: open with another app (test)",
                run: { _ in
                    guard let model = newest(), let app = model.apps.first(where: { !$0.isDefault }) else { return }
                    model.chooseApp(app)
                }))
        app.commands.add(
            Command(
                id: "get-info.test.open-with.default", order: 921, title: "Get Info: open with the default app (test)",
                run: { _ in
                    guard let model = newest(), let app = model.apps.first(where: \.isDefault) else { return }
                    model.chooseApp(app)
                }))
        app.commands.add(
            Command(
                id: "get-info.test.change-all", order: 922, title: "Get Info: Change All… (test)",
                run: { _ in newest()?.askChangeAll() }))
    }
}
