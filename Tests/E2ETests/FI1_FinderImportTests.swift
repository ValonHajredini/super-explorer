import E2EKit
import Foundation
import Testing

/// FI1 — Import Favorites from Finder. Finder's list is a file here (`e2e-finder-favorites.json`), so no test ever shows the developer's folders.
/// An e2e app without `SE_FIRST_RUN` stands for somebody who already uses the app and has just updated.
@Suite("FI1 · Import favorites from Finder")
struct FI1_FinderImportTests {
    static let home: [String: Fixture.Node] = [
        "Desktop": .folder, "Documents/notes.md": "# n", "Downloads": .folder, "Pictures/a.txt": "a", "Projects/Website/index.md": "# w",
        "Invoices 2026/invoice.txt": "i",
    ]

    static func setFinder(_ userData: URL, _ paths: [String]) throws {
        let items = paths.map { ["name": ($0 as NSString).lastPathComponent, "path": $0] }
        try JSONSerialization.data(withJSONObject: items).write(to: userData.appendingPathComponent("e2e-finder-favorites.json"))
    }

    static func dialog(_ app: SuperExplorerApp) async throws -> SuperExplorerApp.OverlayWindow {
        try await app.waitUntil("the import dialog is open") { $0.feature("finderImport")["isOpen"].bool == true }
        return app.overlay(try #require(try await app.state().feature("finderImport")["windowNumber"].int))
    }

    static func waitClosed(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("the import dialog is closed") { $0.feature("finderImport")["isOpen"].bool == false }
    }

    static func favorites(_ state: AppState) -> [String] { state.feature("favorites")["items"].array.compactMap { $0["path"].string } }

    static func run(
        appearance: Appearance = .light, userData: URL? = nil, home: Fixture? = nil, finder: [String]?, env: [String: String] = [:],
        _ body: @escaping @Sendable (SuperExplorerApp, Fixture, URL) async throws -> Void
    ) async throws {
        let fx = try home ?? Fixture.make(Self.home)
        defer { if home == nil { fx.delete() } }
        let own = try userData ?? ON1_WelcomeTests.makeUserData()
        defer { if userData == nil { try? FileManager.default.removeItem(at: own) } }
        if let finder { try setFinder(own, finder.map { $0.hasPrefix("/") ? $0 : fx.path($0) }) }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: fx.path, userData: own.path, appearance: appearance, env: env) { app in
            try await body(app, fx, own)
        }
    }

    @Test func screenshots() async throws {
        for appearance in [Appearance.light, .dark] {
            try await Self.run(appearance: appearance, finder: ["Projects/Website", "Pictures", "Invoices 2026", "Documents"]) { app, _, _ in
                let dialog = try await Self.dialog(app)
                try await dialog.screenshot("FI1-import-favorites" + (appearance == .dark ? "-dark" : ""))
            }
        }
    }

    /// After an update: the question comes by itself, brings in what is ticked, under what is there, and never comes again.
    @Test func afterAnUpdateItAsksOnceAndImportsWhatIsTicked() async throws {
        let home = try Fixture.make(Self.home)
        defer { home.delete() }
        let userData = try ON1_WelcomeTests.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        let finder = ["Documents", "Projects/Website", "Pictures", "Invoices 2026", "Gone"]
        try await Self.run(userData: userData, home: home, finder: finder) { app, fx, _ in
            let dialog = try await Self.dialog(app)
            let state = try await app.state()
            let before = Self.favorites(state)
            #expect(before.count == 5)
            // Documents is in the sidebar already, "Gone" is not on the disk
            #expect(state.feature("finderImport")["rows"].array.compactMap { $0["title"].string } == ["Website", "Pictures", "Invoices 2026"])
            #expect(state.feature("finderImport")["rows"].array.allSatisfy { $0["ticked"].bool == true })
            try await dialog.click(identifier: "finder-import.row:\(fx.path("Pictures"))")
            try await app.waitUntil("Pictures is unticked") { $0.feature("finderImport")["rows"].array[1]["ticked"].bool == false }
            try await dialog.click(identifier: "finder-import.import")
            try await Self.waitClosed(app)
            let wanted = before + [fx.path("Projects/Website"), fx.path("Invoices 2026")]
            #expect(Self.favorites(try await app.state()) == wanted)
            #expect(ON1_WelcomeTests.settingsFile(userData, "finder-import")?["answer"] as? String == "imported")
            // they are real favorites: a click goes there
            try await app.click(identifier: "sidebar:\(fx.path("Projects/Website"))")
            try await app.waitUntil("Website is open") { $0.pane.path == fx.path("Projects/Website") }
        }
        try await Self.run(userData: userData, home: home, finder: finder) { app, fx, _ in
            try await Task.sleep(for: .seconds(2))  // longer than the dialog waits for the windows
            let state = try await app.state()
            #expect(state.feature("finderImport")["isOpen"].bool == false, "asked once")
            #expect(Self.favorites(state).count == 7)
            // File ▸ Import Favorites from Finder… still offers what is left
            #expect(try await app.menu(["File", "Import Favorites from Finder…"]).performed)
            _ = try await Self.dialog(app)
            #expect(try await app.state().feature("finderImport")["rows"].array.compactMap { $0["path"].string } == [fx.path("Pictures")])
        }
    }

    /// A first run: Welcome, then the question, then Getting Started; macOS's own questions wait until both windows are gone.
    @Test func aNewUserIsAskedAfterWelcome() async throws {
        try await Self.run(finder: ["Pictures"], env: ON1_WelcomeTests.firstRun) { app, _, userData in
            let welcome = try await ON1_WelcomeTests.welcome(app)
            try await Task.sleep(for: .seconds(1))
            #expect(try await app.state().feature("finderImport")["isOpen"].bool == false, "Welcome comes first")
            try await ON1_WelcomeTests.goToStep(app, welcome, 5)
            try await welcome.click(identifier: "welcome.start")
            let dialog = try await Self.dialog(app)
            var state = try await app.state()
            #expect(state.feature("welcome")["isOpen"].bool == false)
            #expect(state.feature("folder-size")["holds"].strings == ["welcome"])
            #expect(state.feature("gettingStarted")["popover"]["windowNumber"].int ?? 0 == 0, "the checklist waits")
            try await dialog.click(identifier: "finder-import.not-now")
            try await Self.waitClosed(app)
            try await app.waitUntil("the checklist opens") { $0.feature("gettingStarted")["popover"]["windowNumber"].int ?? 0 > 0 }
            state = try await app.state()
            #expect(state.feature("folder-size")["holds"].strings.isEmpty)
            #expect(Self.favorites(state).count == 5, "Not Now changes nothing")
            #expect(ON1_WelcomeTests.settingsFile(userData, "finder-import")?["answer"] as? String == "declined")
        }
    }

    @Test func withNothingNewItSaysSoOnlyWhenAsked() async throws {
        try await Self.run(finder: ["Desktop", "Documents"]) { app, _, _ in
            try await app.waitUntil("there was nothing to ask") { $0.feature("finderImport")["record"].string == "nothing-new" }
            #expect(try await app.menu(["File", "Import Favorites from Finder…"]).performed)
            try await app.waitUntil("it says so") {
                $0.feature("sidebar")["alert"]["title"].string == "Your Finder favorites are already in the sidebar."
            }
            _ = try await app.command("sidebar.alert-default")
        }
    }
}
