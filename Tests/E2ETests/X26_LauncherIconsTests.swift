import E2EKit
import Foundation
import Testing

/// X26 — the "Open here" bar shows its apps as icons. The owner, 19 December 2026, with a picture of a bar whose five named buttons
/// (Terminal ⌥1, ChatGPT ⌥2, Claude ⌥3, Blender ⌥4, Visual Studio Code ⌥5) cut "Add app" off: "show as icon". An app's button is its
/// icon at every width; its name and ⌥N are its tooltip and its VoiceOver label. A custom command (whose icon is a generic terminal
/// glyph) and "Add app" keep their names while there is room. Built on LB1's world (`LauncherWorld`): nothing is ever launched.
@Suite("X26 · The Open here bar shows its apps as icons", .serialized)
struct LauncherIconsTests {
    static let terminal = LauncherTests.terminal
    static let preview = LauncherTests.preview
    static let apps = [terminal, LauncherWorld.notes, LauncherWorld.textEdit, LauncherWorld.calculator, preview]
    static let appIDs = ["t", "n", "x", "c", "p"]
    static var command: [String: Any] {
        ["id": "dev", "kind": "command", "label": "npm run dev", "command": "npm run dev", "showWhen": ["type": "always"] as [String: Any]]
    }
    static let tree: [String: Fixture.Node] = [
        "Projects/api-server/Package.swift": "x", "Projects/web/package.json": "{}", "Projects/README.md": "# Projects", "Projects/notes.txt": "n",
    ]

    static func seed(_ world: LauncherWorld) throws {
        let projects = world.fixture.path("Projects")
        try world.seed([projects: (zip(appIDs, apps).map { LauncherTests.item($0, $1) } + [command], true)])
    }

    /// The bar's buttons as the app reports them, by id.
    static func buttons(_ app: SuperExplorerApp) async throws -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for button in try await app.launcher()["bar"]["fit"]["buttons"].array { out[button["id"].string ?? ""] = button }
        return out
    }

    @Test("every app in the bar is its icon; its name and ⌥N are its tooltip and VoiceOver label; a command and Add app keep their names")
    func appsAreIcons() async throws {
        let world = try LauncherWorld(Self.tree)
        defer { world.delete() }
        try Self.seed(world)
        let projects = world.fixture.path("Projects")
        try await world.run(startPath: projects) { app in
            try await app.waitForBar(Self.apps.map(\.name) + ["npm run dev"])
            let ids = Self.appIDs + ["dev"]
            try await app.waitForLauncher("the bar is laid out") { $0["bar"]["fit"]["visible"].strings == ids }

            // a wide pane: every app an icon, the command and Add app with their names, and room for where the set comes from
            let fit = try await app.launcher()["bar"]["fit"]
            #expect(fit["style"].string == "full" && fit["addInBar"].bool == true && fit["addShowsName"].bool == true)
            #expect(fit["originShown"].bool == true, "five icons leave room for the origin text: \(fit)")
            let buttons = try await Self.buttons(app)
            for (index, (id, shown)) in zip(Self.appIDs, Self.apps).enumerated() {
                let button = try #require(buttons[id])
                #expect(button["showsName"].bool == false, "\(shown.name) shows only its icon: \(button)")
                let tip = button["toolTip"].string ?? ""
                #expect(tip.contains(shown.name) && tip.contains("⌥\(index + 1)"), "the tooltip names \(shown.name) and ⌥\(index + 1): \(tip)")
            }
            #expect(buttons["dev"]?["showsName"].bool == true, "a command keeps its name")

            // on screen: icon-sized buttons that VoiceOver still names; the command and Add app wider, with their names
            let elements = try await app.elements()
            for (id, shown) in zip(Self.appIDs, Self.apps) {
                let chip = try #require(elements.with(identifier: "launcher.chip:\(id)"))
                #expect(chip.label == "Open here in \(shown.name)")
                #expect(chip.frame.width < 44 && chip.frame.height > 16, "\(shown.name) is an icon button: \(chip.frame)")
            }
            #expect((elements.with(identifier: "launcher.chip:dev")?.frame.width ?? 0) > 60)
            #expect((elements.with(identifier: "launcher.add")?.frame.width ?? 0) > 60)
            #expect(elements.text(identifier: "launcher.origin") == "Set on Projects · used by all subfolders")
            let order = elements.filter { $0.identifier.hasPrefix("launcher.chip:") }.sorted { $0.frame.minX < $1.frame.minX }.map(\.identifier)
            #expect(order == ids.map { "launcher.chip:\($0)" }, "the set's order")

            // an icon opens the folder in its app, and ⌥N still opens the Nth one
            try await app.click(identifier: "launcher.chip:x")
            try await app.waitForLauncher("the icon's click is recorded") { $0["launches"].array.count == 1 }
            #expect(try await app.launcher()["launches"].array[0]["app"].string == LauncherWorld.textEdit.path)
            #expect(try await app.launcher()["launches"].array[0]["folder"].string == projects)
            try await app.key("opt+5")
            try await app.waitForLauncher("⌥5 opens the fifth app") { $0["launches"].array.count == 2 }
            #expect(try await app.launcher()["launches"].array[1]["app"].string == Self.preview.path)

            // four panes: the apps stay icons whatever the width; what has no room goes into the » menu as before
            try await app.key("ctrl+cmd+4")
            try await SplitViewTests.waitForLayout(app, "quad", panes: 4)
            try await app.waitForLauncher("the narrow bar") { ($0["bar"]["fit"]["width"].double ?? 999) < 500 }
            for button in try await app.launcher()["bar"]["fit"]["buttons"].array where button["id"].string != "dev" {
                #expect(button["showsName"].bool == false, "still an icon in a narrow pane: \(button)")
            }
            let pieces = try await LauncherTests.barPieces(app)
            #expect(!pieces.isEmpty)
        }
    }

    @Test("screenshots: the bar of icons in a wide window, light and dark (with a purple accent colour in dark)")
    func screenshots() async throws {
        for (appearance, suffix, env) in [(Appearance.light, "", [String: String]()), (.dark, "-dark", ["-AppleAccentColor": "5"])] {
            let world = try LauncherWorld(Self.tree)
            defer { world.delete() }
            try Self.seed(world)
            try await world.run(startPath: world.fixture.path("Projects"), appearance: appearance, env: env) { app in
                try await app.waitForBar(Self.apps.map(\.name) + ["npm run dev"])
                try await app.waitForLauncher("laid out") { $0["bar"]["fit"]["originShown"].bool == true }
                try await app.click(identifier: "entry:\(world.fixture.path("Projects/web"))")
                try await app.waitUntil("web selected") { $0.pane.selectedNames == ["web"] }
                try await Task.sleep(for: .milliseconds(500))
                try await LauncherTests.capture(app, "X26-launcher-icons\(suffix)")
            }
        }
    }
}
