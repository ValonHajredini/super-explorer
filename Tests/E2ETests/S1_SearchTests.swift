import E2EKit
import Foundation
import Testing

/// S1 — Search this folder and below. Every test launches the real `dist/Super Explorer.app` on a fixture (`SE_HOME` = a fixture
/// too) and drives it with real key and mouse events; what the app shows is read from the accessibility tree and from
/// `state.features["search"]`. "This Mac" is Spotlight's, which cannot index a fixture under /private/tmp: `SE_SPOTLIGHT_ROOT` makes
/// the app walk the fixture instead (the whole path through the app is the same; only the index lookup is stood in for).

extension SuperExplorerApp {
    func search() async throws -> JSONValue { try await state().feature("search") }

    /// Poll until `predicate` holds for the search state.
    func waitForSearch(timeout: TimeInterval = 10, _ description: String, _ predicate: @Sendable (JSONValue) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var last: JSONValue = .null
        while true {
            last = try await search()
            if predicate(last) { return }
            if Date() > deadline { throw E2EError.timeout("\(description) (\(timeout)s). Search: \(last.description.prefix(900))") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// ⌘F, then type `text` into the field (a real key event per letter) and wait for the walk to finish.
    func searchFor(_ text: String) async throws {
        try await key("cmd+f")
        try await waitForSearch("the field has the keyboard") { $0["fieldHasKeyboard"].bool == true }
        try await type(text)
        try await waitForSearch("the search for \(text) is done") {
            $0["query"].string == text && $0["status"].string == "done" && $0["stale"].bool == false && $0["shown"].int == $0["count"].int
        }
    }
}

@Suite("S1 · Search this folder and below", .serialized)
struct SearchTests {
    static func tree() -> [String: Fixture.Node] {
        [
            "Projects/auth-notes.txt": "notes about auth",
            "Projects/api-server/src/auth.ts": "export {}",
            "Projects/api-server/src/authors.md": "# authors",
            "Projects/api-server/README.md": "readme",
            "Projects/api-server/node_modules/auth-lib/index.js": "x",
            "Projects/web/Auth.tsx": "x",
            "Projects/web/docs/Résumé.pdf": "x",
            "Projects/.git/auth-config": "x",
            "Projects/.hidden-auth.txt": "x",
            "Projects/Tools.app/Contents/auth-helper": "x",
            "Projects/notes.txt": "notes",
            "Elsewhere/auth-outside.txt": "x",
        ]
    }

    static func row(_ fx: Fixture, _ rel: String) -> String { "entry:\(fx.path(rel))" }
    /// A UI string with spaces and digit separators removed, so a number reads the same in every region format.
    static func plain(_ text: String) -> String {
        String(text.filter { !$0.isWhitespace && ![",", ".", "’", "'", "\u{202F}", "\u{00A0}"].contains($0) })
    }
    static let authHits = ["auth-notes.txt", "web/Auth.tsx", "api-server/src/auth.ts", "api-server/src/authors.md"]

    /// The hits' paths relative to the fixture's `Projects` folder, in the order the list shows them.
    static func results(_ search: JSONValue, _ fx: Fixture) -> [String] {
        let prefix = fx.path("Projects") + "/"
        return search["results"].strings.map { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : $0 }
    }

    // MARK: finding things

    @Test("⌘F focuses the toolbar's field; typing lists what matches below the folder — not node_modules, hidden items or package contents")
    func findFocusesTheFieldAndTypingSearches() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            // Edit ▸ Find is ⌘F, and nothing searches yet: no scope bar, no results list
            let before = try await app.state()
            #expect(before.menu("Edit")?.item("Find")?.key == "cmd+f", "Finder's shortcut: \(String(describing: before.menu("Edit")?.items.map(\.title)))")
            #expect(try await app.element(identifier: "search.scope") == nil)
            #expect(try await app.element(identifier: "search-results") == nil)
            #expect(try await app.search()["active"].bool == false)
            #expect(try await app.search()["placeholder"].string == "Search in Projects + subfolders")

            try await app.searchFor("auth")

            let search = try await app.search()
            #expect(search["fieldHasKeyboard"].bool == true && search["field"].string == "auth")
            // relevance: names that start with the text first, shallower before deeper
            #expect(Self.results(search, fx) == Self.authHits, "got \(Self.results(search, fx))")
            #expect(search["folders"].strings == ["", "web", "api-server/src", "api-server/src"])
            #expect(search["header"].string == "4 results in Projects + subfolders")

            // the table draws its rows on the turn after the results arrive
            try await app.waitForElement("the result rows") { $0.identifier == Self.row(fx, "Projects/api-server/src/authors.md") }
            let els = try await app.elements()
            #expect(els.text(identifier: "search.summary") == "4 results in Projects + subfolders")
            #expect(els.text(identifier: "status.item-count") == "4 items")
            #expect(els.text(identifier: "status.search-hint") == "Esc clears search and returns to Projects")
            // the rows are the list's rows: `entry:<path>` with Name, the folder it is in, Date Modified, Kind, Size
            #expect(els.identifiers(withPrefix: "entry:").count == 4)
            let authTS = Self.row(fx, "Projects/api-server/src/auth.ts")
            let cells = els.cells(ofRow: authTS)
            #expect(cells.first == "auth.ts" && cells.contains("api-server › src") && cells.contains("9 bytes"), "cells: \(cells)")
            #expect(els.filter { $0.role == "AXColumnHeader" }.map(\.label) == ["Name", "Folder", "Date Modified", "Kind", "Size"])
            // the scope bar: three scopes with the folder's name, the skip switch, how many folders were looked into
            let scopes = els.filter { $0.role == "AXRadioButton" && ["Projects + subfolders", "This Folder Only", "This Mac"].contains($0.label) }
            #expect(scopes.map(\.label) == ["Projects + subfolders", "This Folder Only", "This Mac"] && scopes.first?.value == "1")
            #expect(els.with(identifier: "search.skip")?.value == "1")
            #expect(els.text(identifier: "search.indexed") == "Indexed 4 subfolders")
            #expect(try await app.state().pane.path == fx.path("Projects"), "searching never leaves the folder")
        }
    }

    @Test("typing again narrows the results and deleting widens them; accents and case never matter")
    func liveSearchIgnoresAccentsAndCase() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            try await app.searchFor("auth")
            try await app.type("ors")  // "authors": the walk starts over, the old results stay until the new ones arrive
            try await app.waitForSearch("narrowed") { $0["query"].string == "authors" && $0["status"].string == "done" && $0["count"].int == 1 }
            #expect(Self.results(try await app.search(), fx) == ["api-server/src/authors.md"])
            for _ in 0..<3 { try await app.key("delete") }
            try await app.waitForSearch("widened again") { $0["query"].string == "auth" && $0["status"].string == "done" && $0["count"].int == 4 }

            // "resume" finds Résumé.pdf; so do capitals and the accents themselves
            for text in ["resume", "RESUME", "Résumé", "rÉsUmé"] {
                try await app.key("cmd+f")  // selects what is in the field: the next letters replace it
                try await app.type(text)
                try await app.waitForSearch("\(text) is searched") { $0["query"].string == text && $0["status"].string == "done" && $0["stale"].bool == false }
                let found = Self.results(try await app.search(), fx)
                #expect(found == ["web/docs/Résumé.pdf"], "\(text): \(found)")
            }
            // and the other way round: a name with plain letters is found by text that carries accents
            try await app.key("cmd+f")
            try await app.type("authörs")
            try await app.waitForSearch("accents on the query") { $0["query"].string == "authörs" && $0["status"].string == "done" }
            #expect(Self.results(try await app.search(), fx) == ["api-server/src/authors.md"])
        }
    }

    @Test("Show Hidden Files and the 'Skip node_modules, .git, build' switch decide what is looked into")
    func hiddenFilesAndSkippedFolders() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            try await app.searchFor("auth")
            #expect(Self.results(try await app.search(), fx) == Self.authHits)

            // ⇧⌘. shows hidden files in the list; the results follow
            try await app.key("cmd+shift+.")
            try await app.waitForSearch("hidden files are searched too") { $0["count"].int == 5 && $0["status"].string == "done" }
            #expect(Self.results(try await app.search(), fx).contains(".hidden-auth.txt"))
            #expect(!Self.results(try await app.search(), fx).contains { $0.contains("node_modules") || $0.hasPrefix(".git/") }, "still skipped")

            // the scope bar's switch lets the walk into node_modules and .git
            try await app.click(identifier: "search.skip")
            try await app.waitForSearch("generated folders are searched") { $0["skipHeavy"].bool == false && $0["count"].int == 7 && $0["status"].string == "done" }
            let all = Self.results(try await app.search(), fx)
            #expect(all.contains("api-server/node_modules/auth-lib") && all.contains(".git/auth-config"), "\(all)")
            #expect(!all.contains { $0.contains("Tools.app/") }, "a package is a file: never searched into")

            try await app.click(identifier: "search.skip")
            try await app.waitForSearch("skipped again") { $0["skipHeavy"].bool == true && $0["count"].int == 5 && $0["status"].string == "done" }
        }
    }

    @Test("scopes: this folder and subfolders, this folder only, this Mac (Spotlight)")
    func scopes() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            try await app.searchFor("auth")
            #expect(try await app.search()["scope"].string == "subfolders")

            // This Folder Only: just what lies directly in Projects
            try await app.click(label: "This Folder Only", role: "AXRadioButton")
            try await app.waitForSearch("folder only") { $0["scope"].string == "folder" && $0["status"].string == "done" && $0["stale"].bool == false }
            #expect(Self.results(try await app.search(), fx) == ["auth-notes.txt"])
            #expect(try await app.search()["header"].string == "1 result in Projects")
            #expect(try await app.search()["placeholder"].string == "Search in Projects")

            // This Mac: Spotlight's lookup, names only; the folder column becomes "Location" and says where each one is
            try await app.click(label: "This Mac", role: "AXRadioButton")
            try await app.waitForSearch("this Mac") { $0["scope"].string == "mac" && $0["status"].string == "done" && $0["stale"].bool == false }
            let mac = try await app.search()
            #expect(Set(mac["results"].strings) == Set([fx.path("Projects/auth-notes.txt"), fx.path("Projects/web/Auth.tsx"), fx.path("Projects/api-server/src/auth.ts"), fx.path("Projects/api-server/src/authors.md"), fx.path("Elsewhere/auth-outside.txt")]), "\(mac["results"].strings)")
            #expect(mac["header"].string == "5 results on this Mac")
            #expect(mac["placeholder"].string == "Search This Mac")
            let els = try await app.elements()
            #expect(els.filter { $0.role == "AXColumnHeader" }.map(\.label) == ["Name", "Location", "Date Modified", "Kind", "Size"])
            #expect(els.cells(ofRow: Self.row(fx, "Elsewhere/auth-outside.txt")).contains { $0.hasSuffix("Elsewhere") && $0.contains("›") }, "the place, as a trail")
            // the skip switch applies to Spotlight's hits too: switched off, the folder inside node_modules is found as well
            #expect(els.with(identifier: "search.skip")?.enabled == true)
            try await app.click(identifier: "search.skip")
            try await app.waitForSearch("this Mac, nothing skipped") {
                $0["skipHeavy"].bool == false && $0["status"].string == "done" && $0["stale"].bool == false
                    && $0["results"].strings.contains(fx.path("Projects/api-server/node_modules/auth-lib"))
            }
            try await app.click(identifier: "search.skip")
            try await app.waitForSearch("this Mac, skipping again") { $0["skipHeavy"].bool == true && $0["status"].string == "done" && $0["count"].int == 5 }

            // the choice sticks while the text changes, and back to the first scope
            try await app.click(label: "Projects + subfolders", role: "AXRadioButton")
            try await app.waitForSearch("subfolders again") { $0["scope"].string == "subfolders" && $0["count"].int == 4 && $0["status"].string == "done" }

            // the same choices are menu items (Edit) and commands, ticked while they hold
            let edit = try await app.state().menu("Edit")?.items.map(\.title) ?? []
            #expect(["Find", "Search This Folder and Subfolders", "Search This Folder Only", "Search This Mac"].allSatisfy(edit.contains), "\(edit)")
            #expect(try await app.menu(["Edit", "Search This Folder Only"], perform: false).found)
            try await app.command("search.scope.folder")
            try await app.waitForSearch("folder only by command") { $0["scope"].string == "folder" && $0["status"].string == "done" && $0["count"].int == 1 }
            #expect(try await app.menu(["Edit", "Search This Folder Only"], perform: false).checked)
        }
    }

    @Test("nothing found says so, and offers the whole Mac")
    func nothingFound() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            try await app.searchFor("outside")
            try await app.waitForSearch("no results") { $0["count"].int == 0 && $0["status"].string == "done" }
            let els = try await app.elements()
            #expect(els.text(identifier: "search.message") == "Nothing in Projects or its subfolders has “outside” in its name.", "\(els.text(identifier: "search.message") ?? "<none>")")
            #expect(els.text(identifier: "status.item-count") == "0 items")
            // "Not finding it? Search This Mac" widens the same search
            try await app.click(identifier: "search.search-mac")
            try await app.waitForSearch("this Mac finds it") { $0["scope"].string == "mac" && $0["count"].int == 1 && $0["status"].string == "done" }
            #expect(try await app.search()["results"].strings == [fx.path("Elsewhere/auth-outside.txt")])
        }
    }

    @Test("This Mac asks Spotlight for real: a name every Mac has comes back with its place")
    func realSpotlight() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        // no SE_SPOTLIGHT_ROOT: the real index (names only are read; nothing is shown or saved)
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            try await app.key("cmd+f")
            try await app.waitForSearch("the field has the keyboard") { $0["fieldHasKeyboard"].bool == true }
            try await app.type("Calculator")
            try await app.command("search.scope.mac")
            try await app.waitForSearch(timeout: 60, "Spotlight answered") { $0["scope"].string == "mac" && $0["status"].string == "done" && $0["query"].string == "Calculator" && $0["stale"].bool == false }
            let search = try await app.search()
            let paths = search["results"].strings
            #expect(paths.contains("/System/Applications/Calculator.app"), "Calculator is on every Mac: \(paths.count) results")
            #expect(paths.allSatisfy { $0.hasPrefix("/") && !$0.contains("/node_modules/") }, "absolute places, generated folders left out")
            #expect(search["header"].string?.hasSuffix("on this Mac") == true, "\(search["header"].string ?? "")")
            // a hit is a file like any other: its place is its folder, spelled as a trail
            let places = search["folders"].strings
            #expect(places.allSatisfy { $0.hasPrefix("/") }, "\(places.prefix(3))")
        }
    }

    // MARK: ending a search

    @Test("Esc, an emptied field, the clear button and Back each end the search and give the folder back with its selection")
    func endingASearch() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            let selected = Self.row(fx, "Projects/notes.txt")
            try await app.click(identifier: selected)
            try await app.waitUntil("notes.txt selected") { $0.pane.selectedNames == ["notes.txt"] }

            // Esc in the field
            try await app.searchFor("auth")
            #expect(try await app.state().pane.selectedNames.isEmpty, "the folder's selection is not on screen while the results are")
            try await app.key("escape")
            try await app.waitUntil("the folder is back") { $0.pane.selectedNames == ["notes.txt"] }
            var search = try await app.search()
            #expect(search["active"].bool == false && search["field"].string == "" && search["sessions"].int == 0, "\(search)")
            #expect(search["fieldHasKeyboard"].bool == false, "the keyboard went back to the list")
            #expect(try await app.element(identifier: "search-results") == nil)
            #expect(try await app.element(identifier: "list") != nil)
            let folder = try await app.state().pane
            #expect(folder.visibleNames.contains("notes.txt") && folder.path == fx.path("Projects"))
            #expect(try await app.element(identifier: "search.scope") == nil, "the scope bar goes with the results")

            // emptying the field (⌘A, ⌫)
            try await app.searchFor("auth")
            try await app.key("cmd+a")
            try await app.key("delete")
            try await app.waitUntil("an empty field ends it") { $0.feature("search")["active"].bool == false && $0.pane.selectedNames == ["notes.txt"] }

            // the field's own clear button
            try await app.searchFor("auth")
            let field = try #require(try await app.elements().first { $0.role == "AXTextField" && $0.identifier == "search.field" })
            try await app.click(x: field.frame.maxX - 22, y: field.frame.midY)  // the clear button, at the field's right end
            try await app.waitUntil("clear ends it") { $0.feature("search")["active"].bool == false && $0.pane.selectedNames == ["notes.txt"] }
            #expect(try await app.search()["field"].string == "")

            // Esc with the keyboard in the results (↓ moves it there and selects the first hit)
            try await app.searchFor("auth")
            try await app.key("down")
            try await app.waitUntil("the first hit is selected") { $0.pane.selectedNames == ["auth-notes.txt"] }
            #expect(try await app.search()["fieldHasKeyboard"].bool == false)
            try await app.key("escape")
            try await app.waitUntil("Esc in the results ends it") { $0.feature("search")["active"].bool == false }
            // the hit that was selected lies in the folder itself: it stays selected (Finder does the same)
            #expect(try await app.state().pane.selectedNames == ["auth-notes.txt"])

            // Back: the first press closes the search and stays in the folder
            try await app.click(identifier: Self.row(fx, "Projects/notes.txt"))
            try await app.searchFor("auth")
            #expect(try await app.state().pane.canGoBack, "Back is on while searching, even with nothing to go back to")
            try await app.key("cmd+[")
            try await app.waitUntil("Back closed the search") { $0.feature("search")["active"].bool == false && $0.pane.selectedNames == ["notes.txt"] }
            let after = try await app.state().pane
            #expect(after.path == fx.path("Projects") && !after.canGoBack)
            search = try await app.search()
            #expect(search["field"].string == "")
        }
    }

    @Test("Back closes the search first and only then goes back in history; Forward is left alone")
    func backClosesTheSearchFirst() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            try await app.doubleClick(identifier: Self.row(fx, "Projects/api-server"))
            try await app.waitUntil("in api-server") { $0.pane.path == fx.path("Projects/api-server") }
            try await app.searchFor("auth")
            try await app.key("cmd+[")
            try await app.waitUntil("first Back ends the search") { $0.feature("search")["active"].bool == false }
            #expect(try await app.state().pane.path == fx.path("Projects/api-server"), "still in api-server")
            try await app.key("cmd+[")
            try await app.waitUntil("second Back goes back") { $0.pane.path == fx.path("Projects") }
            #expect(try await app.state().pane.canGoForward, "history is intact")
        }
    }

    @Test("navigating away — the sidebar, Enclosing Folder, a folder that is a hit — ends the search")
    func navigatingAwayEndsTheSearch() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            try await app.searchFor("auth")
            try await app.click(identifier: "sidebar:\(home.path("Documents"))")
            try await app.waitUntil("Documents opened, search over") { $0.pane.path == home.path("Documents") && $0.feature("search")["active"].bool == false }
            #expect(try await app.search()["field"].string == "", "the field is emptied too")
            #expect(try await app.element(identifier: "search-results") == nil)
            #expect(try await app.element(identifier: "search.scope") == nil)

            // Enclosing Folder (⌘↑) from a search goes to the parent of the folder that was searched
            try await app.key("cmd+[")
            try await app.waitUntil("back in Projects") { $0.pane.path == fx.path("Projects") }
            try await app.searchFor("auth")
            try await app.key("cmd+up")
            try await app.waitUntil("one level up") { $0.pane.path == fx.path("") || $0.pane.path == String(fx.path("Projects").dropLast("/Projects".count)) }
            #expect(try await app.search()["active"].bool == false)

            // a folder that is a hit: double-click goes into it
            try await app.key("cmd+[")
            try await app.waitUntil("back in Projects again") { $0.pane.path == fx.path("Projects") }
            try await app.searchFor("web")
            #expect(Self.results(try await app.search(), fx) == ["web"])
            try await app.doubleClick(identifier: Self.row(fx, "Projects/web"))
            try await app.waitUntil("web opened, search over") { $0.pane.path == fx.path("Projects/web") && $0.feature("search")["active"].bool == false }
            #expect(Set(try await app.state().pane.visibleNames) == ["docs", "Auth.tsx"])
        }
    }

    @Test("opening a hit: a file opens in its app and the results stay")
    func openingAHit() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            try await app.searchFor("auth")
            try await app.doubleClick(identifier: Self.row(fx, "Projects/api-server/src/auth.ts"))
            try await app.waitUntil("the file was opened") { $0.opened == [fx.path("Projects/api-server/src/auth.ts")] }
            #expect(try await app.search()["active"].bool == true, "opening a file leaves the results where they are")
            #expect(try await app.state().pane.selectedNames == ["auth.ts"])

            // ⌘O opens the selection, too (a person clicks half a second after a double-click, not within it)
            try await Task.sleep(for: .seconds(0.7))
            try await app.click(identifier: Self.row(fx, "Projects/auth-notes.txt"))
            try await app.waitUntil("another hit is selected") { $0.pane.selectedNames == ["auth-notes.txt"] }
            try await app.key("cmd+o")
            try await app.waitUntil("a second file was opened") { $0.opened.last == fx.path("Projects/auth-notes.txt") }
        }
    }

    // MARK: working with hits

    @Test("copy, cut, the right-click menu and Show in Enclosing Folder work on hits like on rows of the list")
    func hitsBehaveLikeRows() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            try await app.searchFor("auth")
            let authTSX = fx.path("Projects/web/Auth.tsx")
            try await app.click(identifier: Self.row(fx, "Projects/web/Auth.tsx"))
            try await app.waitUntil("a hit is selected") { $0.pane.selection == [authTSX] }

            // Space opens Quick Look on the hit (the panel previews what the pane's selection names, wherever it lies) — only on an
            // awake, unlocked display: the panel never shows otherwise (`.needsAwakeDisplay` would skip the whole test)
            if !Display.isUnavailable {
                try await app.key("space")
                try await app.waitUntil("Quick Look shows the hit") { $0.feature("quicklook")["visible"].bool == true && $0.feature("quicklook")["items"].strings == [authTSX] }
                try await app.key("space")
                try await app.waitUntil("Quick Look is closed") { $0.feature("quicklook")["visible"].bool == false }
            }

            // ⌘C copies the hit (not its folder), ⌘X marks it cut
            try await app.key("cmd+c")
            try await app.waitUntil("copied") { $0.feature("clipboard")["pasteboard"].strings == [authTSX] }
            try await app.key("cmd+x")
            try await app.waitUntil("cut") { $0.feature("clipboard")["cut"].strings == [authTSX] }

            // the right-click menu is the list's menu with Show in Enclosing Folder in its own block right under Open / Open With (C1's
            // top block), above Move to Trash (no background menu on empty space)
            let menu = try await app.state().feature("fileops")["contextMenu"].strings
            let reveal = try #require(menu.firstIndex(of: "Show in Enclosing Folder"), "\(menu)")
            #expect(menu.first == "Open" && reveal < (menu.firstIndex(of: "Move to Trash") ?? .max), "\(menu)")
            #expect(menu.contains { $0.hasPrefix("Copy") } && menu.contains { $0.hasPrefix("Move to Trash") || $0.contains("Trash") }, "\(menu)")
            #expect(try await app.menu(["File", "Show in Enclosing Folder"], perform: false).enabled)

            // ⌘R goes to the hit's own folder with it selected; the search is over
            try await app.key("cmd+r")
            try await app.waitUntil("in web with Auth.tsx selected") { $0.pane.path == fx.path("Projects/web") && $0.pane.selection == [authTSX] && $0.feature("search")["active"].bool == false }
            #expect(!(try await app.menu(["File", "Show in Enclosing Folder"], perform: false).enabled), "only while searching")
        }
    }

    @Test("Move to Trash and rename in a result row; the results follow what happened on disk")
    func fileOperationsOnHits() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            try await app.searchFor("auth")
            // Return renames, as in the list: the name cell's field edits; Return commits; the new name no longer matches
            try await app.click(identifier: Self.row(fx, "Projects/api-server/src/authors.md"))
            try await app.key("return")
            try await app.waitUntil("a rename field is open") { !($0.feature("fileops")["rename"].isNull) }
            try await app.type("chapters")
            try await app.key("return")
            try await app.waitUntil("renamed on disk") { _ in FileManager.default.fileExists(atPath: fx.path("Projects/api-server/src/chapters.md")) }
            try await app.waitForSearch("the renamed file left the results") { $0["count"].int == 3 && $0["status"].string == "done" && $0["stale"].bool == false }
            #expect(!Self.results(try await app.search(), fx).contains("api-server/src/authors.md"))

            // ⌘⌫ trashes the hit; the results lose it
            try await app.click(identifier: Self.row(fx, "Projects/web/Auth.tsx"))
            try await app.key("cmd+delete")
            try await app.waitUntil("trashed") { _ in !FileManager.default.fileExists(atPath: fx.path("Projects/web/Auth.tsx")) }
            try await app.waitForSearch("the trashed file left the results") { $0["count"].int == 2 && $0["status"].string == "done" && $0["stale"].bool == false }
            #expect(Self.results(try await app.search(), fx) == ["auth-notes.txt", "api-server/src/auth.ts"])
        }
    }

    @Test("a click on a column header sorts the results; relevance is the order until one is clicked")
    func sortingTheResults() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            try await app.searchFor("auth")
            #expect(try await app.search()["sort"].string == "relevance")
            // (the e2e window is never key: a header ignores the click that would only make it so, a row does not)
            try await app.click(identifier: Self.row(fx, "Projects/web/Auth.tsx"))
            // sizes: Auth.tsx 1 byte, auth.ts 9, authors.md 9, auth-notes.txt 16
            try await app.click(identifier: "column:size")
            try await app.waitForSearch("sorted by size") { $0["sort"].string == "size asc" }
            var order = Self.results(try await app.search(), fx)
            #expect(order.first == "web/Auth.tsx" && order.last == "auth-notes.txt", "\(order)")
            try await app.click(identifier: "column:size")
            try await app.waitForSearch("sorted by size, descending") { $0["sort"].string == "size desc" }
            order = Self.results(try await app.search(), fx)
            #expect(order.first == "auth-notes.txt" && order.last == "web/Auth.tsx", "\(order)")
            // the order survives a new query (it is the user's choice, not the walk's)
            try await app.key("cmd+f")
            try await app.type("authors")
            try await app.waitForSearch("narrowed, still sorted") { $0["query"].string == "authors" && $0["status"].string == "done" && $0["sort"].string == "size desc" }
        }
    }

    // MARK: limits

    @Test("a search that finds more than 5,000 shows the first 5,000 and says so")
    func resultsAreCapped() async throws {
        var big: [String: Fixture.Node] = [:]
        for i in 0..<5_010 { big["Big/part\(i % 10)/report-\(i).txt"] = "x" }
        let fx = try Fixture.make(big)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Big"), home: home.path) { app in
            try await app.key("cmd+f")
            try await app.type("report")
            try await app.waitForSearch("capped") { $0["status"].string == "done" && $0["truncated"].bool == true && $0["shown"].int == 5_000 }
            let search = try await app.search()
            #expect(search["count"].int == 5_000)
            let els = try await app.elements()
            // (digit grouping follows the Mac's region: "5,000", "5 000", "5.000")
            let note = Self.plain(els.text(identifier: "search.footer-note") ?? "")
            #expect(note.contains("Showingthefirst5000results"), "\(note)")
            #expect(Self.plain(els.text(identifier: "status.item-count") ?? "") == "5000items")
            #expect(Self.plain(search["header"].string ?? "").hasPrefix("5000+results") || Self.plain(search["header"].string ?? "").contains("5000"), "\(search["header"].string ?? "")")
        }
    }

    // MARK: pictures

    @Test("the sidebar's Results by folder counts the hits per folder; a click lists only that folder's, another click all of them")
    func resultsByFolder() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            #expect(try await app.element(identifier: "sidebar.header:search.by-folder") == nil, "only while a search has hits in subfolders")
            try await app.searchFor("auth")
            try await app.waitForElement("the Results by folder section") { $0.identifier == "search.by-folder:api-server" }
            let els = try await app.elements()
            #expect(els.with(identifier: "sidebar.header:search.by-folder") != nil)
            #expect(els.identifiers(withPrefix: "search.by-folder:") == ["search.by-folder:api-server", "search.by-folder:web"], "most hits first")

            try await app.click(identifier: "search.by-folder:api-server")
            try await app.waitForSearch("only api-server") { $0["folderFilter"].string == "api-server" && $0["shown"].int == 2 }
            #expect(Self.results(try await app.search(), fx) == ["api-server/src/auth.ts", "api-server/src/authors.md"])
            try await app.waitForText(identifier: "search.summary", equals: "4 results in Projects + subfolders · 2 in api-server")
            try await app.waitForText(identifier: "status.item-count", equals: "2 items")
            #expect(try await app.state().pane.path == fx.path("Projects"), "a filter, not a navigation")

            // another folder switches; the ✕ on the folder in use lists them all again
            try await app.click(identifier: "search.by-folder:web")
            try await app.waitForSearch("only web") { $0["folderFilter"].string == "web" && $0["shown"].int == 1 }
            try await app.click(identifier: "search.by-folder.clear")
            try await app.waitForSearch("all of them again") { $0["folderFilter"].string == nil && $0["shown"].int == 4 }

            try await app.key("escape")
            try await app.waitUntil("the section goes with the search") { $0.feature("search")["active"].bool == false }
            #expect(try await app.element(identifier: "sidebar.header:search.by-folder") == nil)
        }
    }

    @Test("deleting the text letter by letter ends the search and leaves the keyboard in the field: the next letters search again")
    func backspacingKeepsTheField() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            try await app.searchFor("au")
            try await app.key("delete")
            try await app.key("delete")
            try await app.waitUntil("an empty field ends the search") { $0.feature("search")["active"].bool == false }
            try await Task.sleep(for: .milliseconds(400))  // the folder's list is back (and would have taken the keyboard)
            #expect(try await app.search()["fieldHasKeyboard"].bool == true, "the keyboard stays where the user is typing")
            try await app.type("notes")
            try await app.waitForSearch("typed on in the field") { $0["query"].string == "notes" && $0["status"].string == "done" && $0["stale"].bool == false }
            #expect(Self.results(try await app.search(), fx) == ["notes.txt", "auth-notes.txt"])
            #expect(try await app.state().pane.path == fx.path("Projects"), "the letters went to the field, not to the list's type-select")
        }
    }

    @Test("a hit that another app deletes leaves the results")
    func aHitDeletedElsewhereLeaves() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            try await app.searchFor("auth")
            try FileManager.default.removeItem(atPath: fx.path("Projects/web/Auth.tsx"))  // not through the app: Terminal, Finder…
            try await app.waitForSearch("the deleted hit left") { $0["count"].int == 3 && $0["shown"].int == 3 }
            #expect(Self.results(try await app.search(), fx) == ["auth-notes.txt", "api-server/src/auth.ts", "api-server/src/authors.md"])
            #expect(try await app.search()["header"].string == "3 results in Projects + subfolders")
            try await app.waitForText(identifier: "status.item-count", equals: "3 items")
        }
    }

    @Test("⌘F still finds the field when the window is so narrow that the search item folds into a button")
    func findInANarrowWindow() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path) { app in
            let screen = try #require(try await app.state().screens.first)
            _ = try await app.setFrame(CGRect(x: screen.minX + 60, y: screen.minY + 60, width: 640, height: 480))
            try await app.waitUntil("the window is narrow") { ($0.windows.first?.frame.width ?? 0) <= 650 }
            let folded = try await app.elements().first { $0.identifier == "search.field" && $0.role == "AXTextField" }
            #expect(folded == nil || (folded?.frame.width ?? 0) < 120, "the field folded away: \(String(describing: folded?.frame))")

            try await app.searchFor("auth")
            #expect(Self.results(try await app.search(), fx) == Self.authHits)
            #expect(try await app.search()["fieldHasKeyboard"].bool == true)
            try await app.key("escape")
            try await app.waitUntil("Esc ends it") { $0.feature("search")["active"].bool == false }
        }
    }

    @Test("screenshots: the results of a search, light and dark")
    func screenshots() async throws {
        for (appearance, name) in [(Appearance.light, "S1-search"), (.dark, "S1-search-dark")] {
            let fx = try Fixture.make(Self.tree())
            let home = try Fixture.makeHome()
            defer { fx.delete(); home.delete() }
            try await SuperExplorerApp.withApp(startPath: fx.path("Projects"), home: home.path, appearance: appearance) { app in
                try await app.searchFor("auth")
                try await app.click(identifier: Self.row(fx, "Projects/api-server/src/auth.ts"))
                try await app.waitUntil("a hit is selected") { $0.pane.selectedNames == ["auth.ts"] }
                try await Task.sleep(for: .milliseconds(400))
                // the compositor capture (glass and all) needs a display that is awake: try again before settling for the flat one
                var method: SuperExplorerApp.ScreenshotMethod?
                for _ in 0..<6 {
                    try await app.screenshot(name)
                    method = await app.lastScreenshotMethod
                    if method == .compositor { break }
                    try await Task.sleep(for: .seconds(4))
                }
                let note = await app.lastScreenshotNote ?? ""
                #expect(
                    method == .compositor || Display.flatScreenshotsAllowed,
                    "the screenshot has no Liquid Glass in it: \(note)")
            }
        }
    }
}
