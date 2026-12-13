import E2EKit
import Foundation
import Testing

/// X14 — type to select in every view, and the NEAREST name when none starts with what was typed. Everything goes through the running
/// app with real key events and NO click first: a window that is open takes typed letters. The view is chosen with ⌘1…⌘4 (a key, not a
/// click); a word is a series of `type` calls less than a second apart, a new word starts after the system's pause (`TypeSelect.pause`,
/// 1 s — there is nothing to poll for, so the tests sleep a little over it).
@Suite("X14 · Type to select, nearest name", .serialized)
struct TypeToSelectTests {
    static let tree: [String: Fixture.Node] = [
        "Hello": .folder, "Home": .folder, "Hotel": .folder, "Images": .folder, "my file.txt": "1", "my notes.txt": "2", "Zeta": .folder,
    ]

    /// A view: its mode, the ⌘ key that shows it, and the key that steps to the next item in it.
    struct ViewCase: Sendable, CustomTestStringConvertible {
        let mode: String
        let key: String
        let next: String
        var testDescription: String { mode }
    }

    static let views = [
        ViewCase(mode: "icon", key: "cmd+1", next: "right"), ViewCase(mode: "list", key: "cmd+2", next: "down"),
        ViewCase(mode: "column", key: "cmd+3", next: "down"), ViewCase(mode: "gallery", key: "cmd+4", next: "right"),
    ]

    static func show(_ view: ViewCase, in app: SuperExplorerApp) async throws {
        if view.mode != "list" {
            _ = try await app.key(view.key)
            try await app.waitUntil("the \(view.mode) view") { $0.pane.viewMode == view.mode }
        }
        try await app.waitUntil("the folder is listed") { $0.pane.visibleNames.count == 7 || $0.pane.visibleCount == 7 || view.mode == "column" }
    }

    /// A pause over the system's one second: the next key starts a new word.
    static func pause() async throws { try await Task.sleep(for: .milliseconds(1250)) }

    static func selected(_ app: SuperExplorerApp, _ names: [String], _ why: String) async throws {
        try await app.waitUntil(why) { $0.pane.selectedNames == names }
    }

    // MARK: every view

    @Test("typing a name selects it with no click first — h, then ome; then the nearest name when none starts with it", arguments: views)
    func typingSelectsInEveryView(view: ViewCase) async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.show(view, in: app)

            // "h" selects the first name that starts with H; "ome" a moment later makes "home"
            try await app.type("h")
            try await Self.selected(app, ["Hello"], "h selects the first name that starts with h (\(view.mode))")
            try await app.type("ome")
            try await Self.selected(app, ["Home"], "home selects Home (\(view.mode))")
            #expect(try await app.state().pane.anchorName == "Home", "the ⇧ anchor is the selected item")

            // arrows keep doing what they do
            _ = try await app.key(view.next)
            try await Self.selected(app, ["Hotel"], "the arrow steps on from the item typing selected (\(view.mode))")

            // a new word after the pause: nothing starts with it, the longest shared start and the closest spelling decide
            try await Self.pause()
            try await app.type("hoem")  // shares "ho" with Home and Hotel; one swap from Home
            try await Self.selected(app, ["Home"], "hoem → Home (\(view.mode))")
            try await Self.pause()
            try await app.type("ixx")  // shares "i" with Images only
            try await Self.selected(app, ["Images"], "ixx → Images (\(view.mode))")
            try await Self.pause()
            try await app.type("homx")
            try await Self.selected(app, ["Home"], "homx → Home (\(view.mode))")
            try await Self.pause()
            try await app.type("xome")  // no name shares x: spelling over every name
            try await Self.selected(app, ["Home"], "xome → Home (\(view.mode))")
            try await Self.pause()
            try await app.type("x")  // no x-name: the one right after x alphabetically
            try await Self.selected(app, ["Zeta"], "x → Zeta (\(view.mode))")
            try await Self.pause()
            try await app.type("c")  // no c-name: the name right after c is Hello
            try await Self.selected(app, ["Hello"], "c → Hello (\(view.mode))")
        }
    }

    @Test("a pause starts a new word: after it typing begins at the first letter again", arguments: views)
    func aPauseStartsANewWord(view: ViewCase) async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.show(view, in: app)
            try await app.type("zeta")
            try await Self.selected(app, ["Zeta"], "zeta (\(view.mode))")
            try await Self.pause()
            // without the pause this would be "zetaho…" and select nothing new; after it, "ho" is a word of its own
            try await app.type("ho")
            try await Self.selected(app, ["Home"], "ho (\(view.mode))")
        }
    }

    // MARK: Space

    @Test("a Space in the middle of a typed name is part of it — “my n” finds my notes.txt, no Quick Look", arguments: views)
    func spaceInTheMiddleOfAName(view: ViewCase) async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.show(view, in: app)
            try await app.type("my")
            try await Self.selected(app, ["my file.txt"], "my (\(view.mode))")
            #expect(try await app.key("space") == "responder", "the view takes the Space, not the key router")
            try await app.type("n")
            try await Self.selected(app, ["my notes.txt"], "“my n” finds my notes.txt (\(view.mode))")
            #expect(try await app.state().feature("quicklook")["visible"].bool != true)
        }
    }

    @Test("a Space with nothing typed is still Quick Look's, in the icon grid and the gallery", .needsAwakeDisplay, arguments: views.filter { $0.mode == "icon" || $0.mode == "gallery" })
    func spaceWithNothingTypedIsQuickLook(view: ViewCase) async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.show(view, in: app)
            try await app.type("zeta")
            try await Self.selected(app, ["Zeta"], "zeta (\(view.mode))")
            try await Self.pause()
            #expect(try await app.key("space") == "router", "nothing is being typed: Space is Quick Look's")
            try await app.waitUntil("the Quick Look panel opens on Zeta") {
                $0.feature("quicklook")["visible"].bool == true && $0.feature("quicklook")["current"].string == fx.path("Zeta")
            }
            _ = try await app.key("space")
            try await app.waitUntil("the panel closes") { $0.feature("quicklook")["visible"].bool != true }
        }
    }

    // MARK: what typing must not touch

    @Test("a text field being edited is never hijacked — the rename field takes the letters, the selection stays", arguments: views)
    func renameFieldIsNotHijacked(view: ViewCase) async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.show(view, in: app)
            try await app.type("home")
            try await Self.selected(app, ["Home"], "home (\(view.mode))")
            _ = try await app.key("return")  // Finder: Return renames
            try await app.waitUntil("Home is being renamed (\(view.mode))") { $0.feature("fileops")["rename"]["path"].string == fx.path("Home") }
            try await app.type("zeta")
            try await app.waitUntil("the letters went into the name") { $0.feature("fileops")["rename"]["text"].string?.contains("zeta") == true }
            #expect(try await app.state().pane.selectedNames == ["Home"], "typing into the field selects nothing")
            _ = try await app.key("escape")
            try await app.waitUntil("the rename is over") { $0.feature("fileops")["rename"].isNull }
            #expect(FileManager.default.fileExists(atPath: fx.path("Home")))
        }
    }

    @Test("the search field is never hijacked — letters typed there search, they do not select", arguments: views)
    func searchFieldIsNotHijacked(view: ViewCase) async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.show(view, in: app)
            try await app.type("zeta")
            try await Self.selected(app, ["Zeta"], "zeta (\(view.mode))")
            try await app.key("cmd+f")
            try await app.waitForSearch("the field has the keyboard") { $0["fieldHasKeyboard"].bool == true }
            try await app.type("home")
            try await app.waitForSearch("home is searched, as typed: the letters went to the field") { $0["query"].string == "home" }
        }
    }

    @Test("keys with ⌘ ⌃ ⌥ never type-select; Tab, Esc and the arrows end the word", arguments: views.filter { $0.mode == "icon" || $0.mode == "gallery" })
    func shortcutsAreNotLetters(view: ViewCase) async throws {
        let fx = try Fixture.make(Self.tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.show(view, in: app)
            try await app.type("hotel")
            try await Self.selected(app, ["Hotel"], "hotel (\(view.mode))")
            _ = try await app.key("opt+z")
            _ = try await app.key("ctrl+z")
            try await Task.sleep(for: .milliseconds(200))
            #expect(try await app.state().pane.selectedNames == ["Hotel"], "⌥Z and ⌃Z are not the letter z")
            // an arrow ends the word: "i" after it is a word of its own (it would otherwise be "hoteli")
            _ = try await app.key(view.next)
            try await Self.selected(app, ["Images"], "the arrow moved on (\(view.mode))")
            try await app.type("z")
            try await Self.selected(app, ["Zeta"], "z after an arrow starts a new word (\(view.mode))")
        }
    }

    // MARK: windows, tabs and relaunch

    @Test("a window opened straight into the icon view takes typing with no click, a new tab too, and so does a relaunch")
    func launchStraightIntoIcons() async throws {
        let fx = try Fixture.make(Self.tree)
        let home = try Fixture.makeHome()
        let userData = "/private/tmp/se-ud-x14-\(UUID().uuidString.lowercased().prefix(8))"
        try FileManager.default.createDirectory(atPath: userData, withIntermediateDirectories: true)
        defer {
            fx.delete()
            home.delete()
            try? FileManager.default.removeItem(atPath: userData)
        }
        // this folder remembers the icon view (V1's per-folder view)…
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData) { app in
            _ = try await app.key("cmd+1")
            try await app.waitUntil("icons") { $0.pane.viewMode == "icon" }
        }
        try? FileManager.default.removeItem(atPath: userData + "/settings/session.json")
        // …so the next launch opens on it, and the first keys typed select
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData) { app in
            try await app.waitUntil("the window opens on icons") { $0.pane.viewMode == "icon" && $0.pane.visibleNames.count == 7 }
            try await app.type("home")
            try await Self.selected(app, ["Home"], "home selects Home in a window just opened")
            try await app.screenshot("x14-type-to-select")

            // a new tab on the same folder takes typing at once too
            _ = try await app.key("cmd+t")
            try await app.waitUntil("a second tab") { $0.windows.first?.tabs.count == 2 }
            try await app.waitUntil("the new tab shows icons") { $0.pane.viewMode == "icon" && $0.pane.selection.isEmpty }
            try await app.type("hoem")
            try await Self.selected(app, ["Home"], "hoem selects Home in a new tab")
        }
    }

    @Test("the results of a search (a list of hits from below the folder) type-select too, and the search stays")
    func searchResultsTypeSelect() async throws {
        let fx = try Fixture.make([
            "Projects/auth-notes.txt": "1", "Projects/web/Auth.tsx": "2", "Projects/api/auth.ts": "3", "Projects/api/authors.md": "4",
        ])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            try await app.searchFor("auth")
            try await app.waitForSearch("four hits") { $0["count"].int == 4 }
            // a click on a hit gives the results the keyboard; then typing picks among the hits' names
            try await app.click(identifier: "entry:\(fx.path("Projects/web/Auth.tsx"))")
            try await Self.selected(app, ["Auth.tsx"], "a hit is selected")
            try await Self.pause()
            try await app.type("authors")
            try await Self.selected(app, ["authors.md"], "authors selects authors.md among the hits")
            try await Self.pause()
            try await app.type("authx")  // no hit starts with it: the nearest one
            try await app.waitUntil("a hit is selected") { $0.pane.selectedNames.count == 1 }
            let search = try await app.search()
            #expect(search["query"].string == "auth" && search["count"].int == 4, "typing in the results leaves the search alone")
        }
    }
}
