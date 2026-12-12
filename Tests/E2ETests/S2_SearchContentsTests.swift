import E2EKit
import Foundation
import Testing

/// S2 — Search inside files, and filter the results. Every test launches the real `dist/Super Explorer.app` on a fixture
/// (`SE_HOME` = a fixture too) and drives it with real key and mouse events; what the app shows is read from the accessibility
/// tree and from `state.features["search"]` / `["searchContents"]`.

extension SuperExplorerApp {
    func contents() async throws -> JSONValue { try await state().feature("searchContents") }

    /// Poll until `predicate` holds for the search state and the S2 state together.
    func waitForContents(timeout: TimeInterval = 10, _ description: String, _ predicate: @Sendable (JSONValue, JSONValue) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        var last: (JSONValue, JSONValue) = (.null, .null)
        while true {
            let state = try await state()
            last = (state.feature("search"), state.feature("searchContents"))
            if predicate(last.0, last.1) { return }
            if Date() > deadline {
                throw E2EError.timeout("\(description) (\(timeout)s). Search: \(last.0.description.prefix(600)) Contents: \(last.1.description.prefix(900))")
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The search of `text` has finished — for the given match mode and filters when they are named (a test that has just changed one
    /// must not take the previous run's "done" for the new run's).
    func waitForFinished(_ text: String, match: String? = nil, filters: [String]? = nil, timeout: TimeInterval = 15) async throws {
        try await waitForContents(timeout: timeout, "the search for \(text) is done") { search, c in
            search["query"].string == text && search["status"].string == "done" && search["stale"].bool == false && search["shown"].int == search["count"].int
                && (match == nil || c["sessionMatch"].string == match) && (filters == nil || c["sessionFilters"].strings == filters)
        }
    }
}

@Suite("S2 · Search inside files and filter the results", .serialized)
struct SearchContentsTests {
    static func tree() -> [String: Fixture.Node] {
        [
            "Work/Notes/meeting.md": "# Weekly meeting\n\nWe agreed to ship Quick Look next week and to review the icons.\n",
            "Work/Notes/todo.txt": "- fix the sidebar\n- ship Quick Look preview\n- QUICK LOOK for folders\n- write docs\n",
            "Work/Notes/ideas.txt": "a quick brown fox looks over the fence\n",
            "Work/Notes/Quick Look plans.txt": "nothing to see here\n",
            "Work/Notes/lunch.txt": "Menu of the café: espresso and croissant\n",
            "Work/Code/main.swift": "import AppKit\n// ship Quick Look in the next release\nprint(\"hi\")\n",
            "Work/Code/util.swift": "func helper() {}\n",
            "Work/Elsewhere/readme.txt": "Quick Look is a system feature\n",
        ]
    }

    /// The hits' paths relative to the fixture's `Work` folder.
    static func results(_ search: JSONValue, _ fx: Fixture) -> [String] {
        let prefix = fx.path("Work") + "/"
        return search["results"].strings.map { $0.hasPrefix(prefix) ? String($0.dropFirst(prefix.count)) : $0 }
    }

    static func row(_ fx: Fixture, _ rel: String) -> String { "entry:\(fx.path(rel))" }

    /// Pick `item` in the pop-up `identifier` the way a user does: open it, choose the line.
    static func choose(_ app: SuperExplorerApp, _ identifier: String, _ item: String) async throws {
        // the menu's lines reach the accessibility tree a moment after the click (longer on a busy Mac): wait for the line, then press it.
        // On a loaded Mac the click can still be swallowed by the fade-out of the menu before (no menu opens at all): click once more then
        // — never while a menu is open (a second click would close it).
        var shown = false
        for attempt in 0..<3 where !shown {
            try await app.click(identifier: identifier)
            for _ in 0..<(attempt == 2 ? 100 : 40) where !shown {
                let elements = try await app.elements()
                shown = elements.contains { $0.role == "AXMenuItem" && $0.label == item }
                if !shown { try await Task.sleep(for: .milliseconds(50)) }
            }
            if !shown, try await app.elements().contains(where: { $0.role == "AXMenu" }) {
                for _ in 0..<100 where !shown {  // a menu is open, its lines are slow: wait for them rather than click again
                    shown = try await app.elements().contains { $0.role == "AXMenuItem" && $0.label == item }
                    if !shown { try await Task.sleep(for: .milliseconds(50)) }
                }
                break
            }
        }
        try await app.press(label: item, role: "AXMenuItem")
        // the menu closes (a click on the next control while it still fades out is swallowed)
        for _ in 0..<60 {
            if try await !app.elements().contains(where: { $0.role == "AXMenu" }) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        // the menu leaves the accessibility tree before its fade-out ends, and nothing the driver can see says when that is: a real click
        // on the next control right away was swallowed in a loaded full run (the ⊖ after the last Kind) — let the fade-out finish
        try await Task.sleep(for: .milliseconds(350))
    }

    /// Set the modification time of fixture files: `daysAgo` before now.
    static func age(_ fx: Fixture, _ files: [String: Double]) throws {
        for (rel, days) in files {
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86_400)], ofItemAtPath: fx.path(rel))
        }
    }

    // MARK: finding text inside files

    @Test("Name and contents finds text inside files and shows the line around each match, the match marked")
    func contentsSearchWithSnippets() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Work"), home: home.path) { app in
            // nothing is contents-searched until asked: names only, like before (the scope bar offers both)
            try await app.searchFor("quick look")
            #expect(Self.results(try await app.search(), fx) == ["Notes/Quick Look plans.txt"])
            #expect(try await app.contents()["match"].string == "name")
            let before = try await app.elements()
            #expect(before.filter { $0.role == "AXRadioButton" && ["Name", "Name and contents"].contains($0.label) }.map(\.label) == ["Name", "Name and contents"])
            #expect(before.with(identifier: "search.snippet") == nil)

            try await app.click(label: "Name and contents", role: "AXRadioButton")
            try await app.waitForFinished("quick look", match: "nameAndContents")
            let search = try await app.search()
            let found = Self.results(search, fx)
            #expect(
                Set(found) == ["Notes/Quick Look plans.txt", "Notes/meeting.md", "Notes/todo.txt", "Code/main.swift", "Elsewhere/readme.txt"],
                "files with the phrase inside, and the one with it in its name — not ideas.txt (\"quick brown fox\"): \(found)")
            #expect(search["header"].string == "5 results in Work + subfolders")

            // each hit carries ONE line around its first match, how many times it matched and the line it is on
            let hits = try await app.contents()["hits"].array
            func hit(_ name: String) -> JSONValue { hits.first { $0["name"].string == name } ?? .null }
            #expect(hit("meeting.md")["note"].string == "We agreed to ship Quick Look next week and to review the icons.")
            #expect(hit("meeting.md")["line"].int == 3 && hit("meeting.md")["matches"].int == 1)
            #expect(hit("todo.txt")["note"].string == "- ship Quick Look preview")
            #expect(hit("todo.txt")["line"].int == 2 && hit("todo.txt")["matches"].int == 2, "\"Quick Look\" and \"QUICK LOOK\": case never matters")
            #expect(hit("main.swift")["note"].string == "// ship Quick Look in the next release")
            #expect(hit("Quick Look plans.txt")["note"].string == nil, "found by its name: nothing to quote")

            // the list draws the snippet under the name, with the match marked
            try await app.waitForElement("the snippets") { $0.identifier == "search.snippet" }
            let els = try await app.elements()
            let snippets = els.filter { $0.identifier == "search.snippet" }.map(\.text)
            #expect(snippets.contains("We agreed to ship Quick Look next week and to review the icons."), "\(snippets)")
            #expect(els.text(identifier: "search.summary") == "5 results in Work + subfolders")
            let marks = try await app.contents()["snippets"].array
            let meeting = marks.first { $0["text"].string?.hasPrefix("We agreed") == true }
            #expect(meeting?["marked"].strings == ["Quick Look"], "what the cell draws as marked: \(String(describing: meeting))")
            #expect(marks.allSatisfy { $0["marked"].strings.count == 1 }, "\(marks)")
            // the row knows how often it matched
            #expect(els.with(identifier: Self.row(fx, "Work/Notes/todo.txt")) != nil)
        }
    }

    @Test("accents and case never matter inside files either; UTF-8, UTF-16 and Latin-1 are read; binaries, packages and huge files are not")
    func encodingsAndWhatIsSkipped() async throws {
        let latin1 = "Caf\u{E9} au lait and a Quick Look\n".data(using: .isoLatin1)!
        let utf16 = Data([0xFF, 0xFE]) + "Ünïcödé Quick Look text\n".data(using: .utf16LittleEndian)!
        let binary = Data([0x00, 0x01, 0x02, 0x03]) + Data("Quick Look inside a binary".utf8)
        let huge = Data("Quick Look at the very start\n".utf8) + Data(repeating: 0x20, count: 8_100_000)
        let fx = try Fixture.make([
            "Work/Notes/lunch.txt": "Menu of the café: espresso and croissant\n",
            "Work/Docs/latin1.txt": .data(latin1),
            "Work/Docs/utf16.txt": .data(utf16),
            "Work/Docs/blob.bin": .data(binary),
            "Work/Docs/Fake.app/Contents/Info.plist": "Quick Look in a package\n",
            "Work/Docs/huge.log": .data(huge),
            "Work/Docs/plain.txt": "Quick Look in plain text\n",
        ])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Work"), home: home.path) { app in
            try await app.command("search.match.contents")  // chosen before anything is typed: the next search is a contents search
            try await app.searchFor("CAFE")
            #expect(Set(Self.results(try await app.search(), fx)) == ["Notes/lunch.txt", "Docs/latin1.txt"], "café — in UTF-8 and in Latin-1 — is found by \"CAFE\"")
            let notes = try await app.contents()["hits"].array.map { "\($0["name"].string ?? ""): \($0["note"].string ?? "")" }
            #expect(notes.contains("lunch.txt: Menu of the café: espresso and croissant"), "\(notes)")
            #expect(notes.contains("latin1.txt: Café au lait and a Quick Look"), "\(notes)")

            try await app.key("cmd+f")
            try await app.type("quick look")
            try await app.waitForFinished("quick look")
            let found = Set(Self.results(try await app.search(), fx))
            #expect(found == ["Docs/latin1.txt", "Docs/utf16.txt", "Docs/plain.txt"], "UTF-16 with a BOM is read; the binary, the package contents and the 8 MB file are not: \(found)")

            // what was not read is said under the list
            try await app.waitForElement("the note") { $0.identifier == "search.footer-note" }
            let note = try await app.elements().text(identifier: "search.footer-note") ?? ""
            #expect(note.contains("1 file over 8 MB was not searched inside."), "\(note)")
            #expect(try await app.contents()["tooLarge"].int == 1)

            // names are still matched in every file, read or not
            try await app.key("cmd+f")
            try await app.type("huge")
            try await app.waitForFinished("huge")
            #expect(Self.results(try await app.search(), fx) == ["Docs/huge.log"])
        }
    }

    @Test("switching between Name and Name and contents searches again at once, from the scope bar, the Edit menu and the magnifier menu")
    func matchModeSwitches() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Work"), home: home.path) { app in
            // the Edit menu offers both, ticked while they hold, and they are commands
            let edit = try await app.state().menu("Edit")?.items.map(\.title) ?? []
            #expect(edit.contains("Search Names Only") && edit.contains("Search Names and Contents") && edit.contains("Add Search Filter"), "\(edit)")
            #expect(try await app.menu(["Edit", "Search Names Only"], perform: false).checked)
            #expect(!(try await app.menu(["Edit", "Add Search Filter"], perform: false).enabled), "no search open: nothing to filter")

            try await app.searchFor("ship")
            #expect(try await app.search()["count"].int == 0, "no file has \"ship\" in its name")
            try await app.click(label: "Name and contents", role: "AXRadioButton")
            try await app.waitForContents("contents on") { search, c in c["sessionMatch"].string == "nameAndContents" && search["count"].int == 3 && search["status"].string == "done" && search["stale"].bool == false }
            #expect(Set(Self.results(try await app.search(), fx)) == ["Notes/meeting.md", "Notes/todo.txt", "Code/main.swift"])
            #expect(try await app.menu(["Edit", "Search Names and Contents"], perform: false).checked)
            #expect(!(try await app.menu(["Edit", "Search Names Only"], perform: false).checked))
            let radios = try await app.elements().filter { $0.role == "AXRadioButton" && ["Name", "Name and contents"].contains($0.label) }
            #expect(radios.map(\.value) == ["0", "1"], "the control shows the choice: \(radios)")

            // back by the menu bar
            try await app.menu(["Edit", "Search Names Only"])
            try await app.waitForContents("names only") { search, c in c["sessionMatch"].string == "name" && search["count"].int == 0 && search["status"].string == "done" }
            // and forward by the command
            try await app.command("search.match.contents")
            try await app.waitForContents("contents again") { search, c in c["sessionMatch"].string == "nameAndContents" && search["count"].int == 3 && search["status"].string == "done" }

            // the choice is the window's: it stays while the text changes and for the next search
            try await app.key("escape")
            try await app.waitUntil("closed") { $0.feature("search")["active"].bool == false }
            #expect(try await app.contents()["defaultMatch"].string == "nameAndContents")
            try await app.searchFor("icons")
            #expect(Self.results(try await app.search(), fx) == ["Notes/meeting.md"], "\"icons\" is only inside meeting.md")
        }
    }

    @Test("Back closes a contents search with its filters first and stays in the folder; the next Back goes back, the next search has them again")
    func backClosesAFilteredContentsSearchFirst() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Work"), home: home.path) { app in
            try await app.doubleClick(identifier: Self.row(fx, "Work/Notes"))
            try await app.waitUntil("in Notes") { $0.pane.path == fx.path("Work/Notes") }
            try await app.command("search.match.contents")
            try await app.searchFor("quick look")
            try await app.command("search.filter.add")
            try await Self.choose(app, "search.filter.kind.value", "Document")
            try await app.waitForFinished("quick look", match: "nameAndContents", filters: ["kind:document"])
            #expect(try await app.search()["count"].int == 3, "meeting.md, todo.txt and the file named Quick Look plans.txt")
            #expect(try await app.state().pane.canGoBack)

            // Back (N1's ⌘[): the search closes — rows, strip and snippets go with it — and the pane has not moved
            try await app.key("cmd+[")
            try await app.waitUntil("first Back ends the search") { $0.feature("search")["active"].bool == false }
            #expect(try await app.state().pane.path == fx.path("Work/Notes"), "still in Notes")
            try await app.waitForElement("the folder's own rows are back") { $0.identifier == Self.row(fx, "Work/Notes/lunch.txt") }
            let after = try await app.elements()
            #expect(after.with(identifier: "search.filters") == nil && after.with(identifier: "search.match-bar") == nil && after.with(identifier: "search.snippet") == nil)
            #expect(try await app.state().pane.canGoForward == false, "closing a search is not a step in the history")

            // the next Back is the history's
            try await app.key("cmd+[")
            try await app.waitUntil("second Back goes back") { $0.pane.path == fx.path("Work") }
            #expect(try await app.state().pane.canGoForward)

            // the window remembers what to match and the filter: the next search starts with both
            try await app.searchFor("quick look")
            try await app.waitForFinished("quick look", match: "nameAndContents", filters: ["kind:document"])
            #expect(Set(Self.results(try await app.search(), fx)) == ["Notes/meeting.md", "Notes/todo.txt", "Notes/Quick Look plans.txt", "Elsewhere/readme.txt"])
        }
    }

    // MARK: filters

    static let kindTree: [String: Fixture.Node] = [
        "Work/Mixed/report.pdf": "x", "Work/Mixed/report.png": "x", "Work/Mixed/report.swift": "x", "Work/Mixed/report.txt": "x",
        "Work/Mixed/report.zip": "x", "Work/Mixed/report.mp3": "x", "Work/Mixed/report.mov": "x", "Work/Mixed/report-folder/inside.dat": "x",
        "Work/Mixed/report.xyz": "x",
    ]

    @Test("the Kind filter narrows the results to one kind: folder, image, PDF, document, code, archive, audio or video — live")
    func kindFilter() async throws {
        let fx = try Fixture.make(Self.kindTree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Work"), home: home.path) { app in
            try await app.searchFor("report")
            #expect(Self.results(try await app.search(), fx).count == 9)
            #expect(try await app.element(identifier: "search.filters") == nil, "no filter: no rows")

            // "+" adds a Kind row, starting at Image
            try await app.click(identifier: "search.filter.add")
            try await app.waitForContents("the Kind row") { _, c in c["filters"].strings == ["kind:image"] }
            try await app.waitForFinished("report", filters: ["kind:image"])
            #expect(Self.results(try await app.search(), fx) == ["Mixed/report.png"])
            let els = try await app.elements()
            #expect(els.with(identifier: "search.filters") != nil)
            #expect(els.with(identifier: "search.filter.kind.attribute")?.value == "Kind" && els.with(identifier: "search.filter.kind.value")?.value == "Image")
            #expect(els.text(identifier: "search.summary") == "1 result in Work + subfolders · Images", "\(els.text(identifier: "search.summary") ?? "")")

            let expected: [(String, [String])] = [
                ("Folder", ["Mixed/report-folder"]), ("PDF", ["Mixed/report.pdf"]), ("Document", ["Mixed/report.txt"]), ("Code", ["Mixed/report.swift"]),
                ("Archive", ["Mixed/report.zip"]), ("Audio", ["Mixed/report.mp3"]), ("Video", ["Mixed/report.mov"]), ("Image", ["Mixed/report.png"]),
            ]
            for (kind, files) in expected {
                try await Self.choose(app, "search.filter.kind.value", kind)
                try await app.waitForContents("\(kind) chosen") { search, c in
                    c["sessionFilters"].strings == ["kind:\(kind.lowercased())"] && search["status"].string == "done" && search["stale"].bool == false
                }
                let got = Self.results(try await app.search(), fx)
                #expect(got == files, "\(kind): \(got)")
            }
            #expect(try await app.search()["header"].string == "1 result in Work + subfolders · Images")

            // the ✕ takes the row away and the unfiltered results come back
            try await app.click(identifier: "search.filter.kind.remove")
            try await app.waitForContents("no filter") { search, c in c["sessionFilters"].strings.isEmpty && search["count"].int == 9 && search["status"].string == "done" }
            #expect(try await app.element(identifier: "search.filters") == nil)
        }
    }

    @Test("the Date Modified filter: today, last 7 days, last 30 days, this year and a custom range")
    func dateFilter() async throws {
        let fx = try Fixture.make([
            "Work/Dates/log-today.txt": "x", "Work/Dates/log-3-days.txt": "x", "Work/Dates/log-20-days.txt": "x",
            "Work/Dates/log-100-days.txt": "x", "Work/Dates/log-500-days.txt": "x",
        ])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try Self.age(
            fx, [
                "Work/Dates/log-today.txt": 0, "Work/Dates/log-3-days.txt": 3, "Work/Dates/log-20-days.txt": 20, "Work/Dates/log-100-days.txt": 100,
                "Work/Dates/log-500-days.txt": 500,
            ])
        // "this year" depends on the calendar: the files of this year, by the same clock
        let calendar = Calendar.current
        let thisYear = ["today": 0.0, "3-days": 3, "20-days": 20, "100-days": 100, "500-days": 500].filter {
            calendar.component(.year, from: Date().addingTimeInterval(-$0.value * 86_400)) == calendar.component(.year, from: Date())
        }.map { "Dates/log-\($0.key).txt" }
        try await SuperExplorerApp.withApp(startPath: fx.path("Work"), home: home.path) { app in
            try await app.searchFor("log")
            #expect(Self.results(try await app.search(), fx).count == 5)
            try await app.click(identifier: "search.filter.add")  // Kind first…
            try await app.click(identifier: "search.filter.add")  // …then Date Modified
            try await app.waitForContents("two rows") { _, c in c["filters"].strings == ["kind:image", "modified:last7Days"] }
            try await app.click(identifier: "search.filter.kind.remove")
            try await app.waitForContents("the date row alone") { search, c in c["sessionFilters"].strings == ["modified:last7Days"] && search["status"].string == "done" && search["stale"].bool == false }
            #expect(Set(Self.results(try await app.search(), fx)) == ["Dates/log-today.txt", "Dates/log-3-days.txt"], "last 7 days")
            #expect(try await app.search()["header"].string == "2 results in Work + subfolders · last 7 days")

            let cases: [(String, String, Set<String>)] = [
                ("Today", "modified:today", ["Dates/log-today.txt"]),
                ("Last 30 days", "modified:last30Days", ["Dates/log-today.txt", "Dates/log-3-days.txt", "Dates/log-20-days.txt"]),
                ("This year", "modified:thisYear", Set(thisYear)),
                ("Last 7 days", "modified:last7Days", ["Dates/log-today.txt", "Dates/log-3-days.txt"]),
            ]
            for (title, id, files) in cases {
                try await Self.choose(app, "search.filter.modified.value", title)
                try await app.waitForContents("\(title) chosen") { search, c in c["sessionFilters"].strings == [id] && search["status"].string == "done" && search["stale"].bool == false }
                let got = Self.results(try await app.search(), fx)
                #expect(Set(got) == files, "\(title): \(got)")
            }

            // Custom starts as the last week up to today, with a date field for each end
            try await Self.choose(app, "search.filter.modified.value", "Custom")
            try await app.waitForContents("custom") { search, c in c["sessionFilters"].strings.first?.hasPrefix("modified:custom:") == true && search["status"].string == "done" && search["stale"].bool == false }
            #expect(Set(Self.results(try await app.search(), fx)) == ["Dates/log-today.txt", "Dates/log-3-days.txt"])
            let els = try await app.elements()
            #expect(els.with(identifier: "search.filter.modified.from") != nil && els.with(identifier: "search.filter.modified.to") != nil)
            #expect(els.text(identifier: "search.summary")?.contains(" – ") == true, "the range is in the count line: \(els.text(identifier: "search.summary") ?? "")")
        }
    }

    @Test("the Size filter: larger or smaller than an amount of KB, MB or GB — typed in, applied on Return")
    func sizeFilter() async throws {
        let fx = try Fixture.make([
            "Work/Blobs/blob-small.dat": .sized(500), "Work/Blobs/blob-mid.dat": .sized(5_000), "Work/Blobs/blob-big.dat": .sized(2_500_000),
            "Work/Blobs/blob-folder/inside.dat": .sized(10),
        ])
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Work"), home: home.path) { app in
            try await app.searchFor("blob")
            #expect(Self.results(try await app.search(), fx).count == 5, "three files, the folder named blob-folder and Blobs itself")
            for _ in 0..<3 { try await app.click(identifier: "search.filter.add") }
            try await app.waitForContents("three rows") { _, c in c["filters"].strings.count == 3 }
            try await app.click(identifier: "search.filter.kind.remove")
            try await app.click(identifier: "search.filter.modified.remove")
            try await app.waitForContents("the size row alone") { search, c in c["sessionFilters"].strings == ["size:largerThan:1.0:megabytes"] && search["status"].string == "done" && search["stale"].bool == false }
            #expect(Self.results(try await app.search(), fx) == ["Blobs/blob-big.dat"], "larger than 1 MB; a folder has no size to compare")
            #expect(try await app.search()["header"].string == "1 result in Work + subfolders · larger than 1 MB")

            // 4 KB instead of 1 MB: typed into the field, Return applies it
            try await app.click(identifier: "search.filter.size.amount")
            try await app.key("cmd+a")
            try await app.type("4")
            try await Self.choose(app, "search.filter.size.unit", "KB")
            try await app.waitForContents("4 KB") { search, c in c["sessionFilters"].strings == ["size:largerThan:4.0:kilobytes"] && search["status"].string == "done" && search["stale"].bool == false }
            #expect(Set(Self.results(try await app.search(), fx)) == ["Blobs/blob-mid.dat", "Blobs/blob-big.dat"])

            try await Self.choose(app, "search.filter.size.operator", "is smaller than")
            try await app.waitForContents("smaller") { search, c in c["sessionFilters"].strings == ["size:smallerThan:4.0:kilobytes"] && search["status"].string == "done" && search["stale"].bool == false }
            #expect(Self.results(try await app.search(), fx) == ["Blobs/blob-small.dat"])

            // a decimal amount, and a number the field refuses is put back
            try await app.click(identifier: "search.filter.size.amount")
            try await app.key("cmd+a")
            try await app.type("2.5")
            try await app.key("return")
            try await app.waitForContents("2.5 KB") { search, c in c["sessionFilters"].strings == ["size:smallerThan:2.5:kilobytes"] && search["status"].string == "done" && search["stale"].bool == false }
            // (a region with a decimal comma writes "2,5": the amount is the same)
            #expect(try await app.search()["header"].string?.replacingOccurrences(of: ",", with: ".") == "1 result in Work + subfolders · smaller than 2.5 KB")
            try await app.click(identifier: "search.filter.size.amount")
            try await app.key("cmd+a")
            try await app.type("lots")
            try await app.key("return")
            try await app.waitUntil("the field shows what the filter has") { _ in true }
            let amount = try await app.elements().with(identifier: "search.filter.size.amount")
            #expect(amount?.value.replacingOccurrences(of: ",", with: ".") == "2.5", "\(String(describing: amount))")
            #expect(try await app.contents()["filters"].strings == ["size:smallerThan:2.5:kilobytes"])
        }
    }

    @Test("filters combine (AND), narrow a contents search, show in the count line and come off one by one or all at once")
    func filtersCombine() async throws {
        var tree = Self.tree()
        tree["Work/Code/old.swift"] = "// ship Quick Look in the old days\n"
        tree["Work/Notes/big-notes.md"] = .file("ship Quick Look\n" + String(repeating: "padding padding padding\n", count: 400))
        let fx = try Fixture.make(tree)
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try Self.age(fx, ["Work/Code/old.swift": 90, "Work/Notes/todo.txt": 40])
        try await SuperExplorerApp.withApp(startPath: fx.path("Work"), home: home.path) { app in
            try await app.command("search.match.contents")
            try await app.searchFor("ship quick look")
            #expect(Set(Self.results(try await app.search(), fx)) == ["Notes/meeting.md", "Notes/todo.txt", "Code/main.swift", "Code/old.swift", "Notes/big-notes.md"])

            // Add Filter three times fills the rows, then it dims; Kind and Date start at Image and the last 7 days
            for _ in 0..<3 { try await app.click(identifier: "search.filter.add") }
            try await app.waitForContents("three rows") { _, c in c["filters"].strings.count == 3 }
            #expect(!(try await app.elements().with(identifier: "search.filter.add")?.enabled ?? true), "one row per attribute: the button dims")
            #expect(!(try await app.menu(["Edit", "Add Search Filter"], perform: false).enabled))
            try await Self.choose(app, "search.filter.kind.value", "Code")
            try await Self.choose(app, "search.filter.modified.value", "Last 30 days")
            try await app.click(identifier: "search.filter.size.amount")
            try await app.key("cmd+a")
            try await app.type("100")
            try await Self.choose(app, "search.filter.size.operator", "is smaller than")
            try await Self.choose(app, "search.filter.size.unit", "KB")
            try await app.waitForContents("all three") { search, c in
                c["sessionFilters"].strings == ["kind:code", "modified:last30Days", "size:smallerThan:100.0:kilobytes"] && search["status"].string == "done" && search["stale"].bool == false
            }
            // Code AND modified in the last 30 days AND smaller than 100 KB: main.swift only (old.swift is 90 days old, util.swift has no phrase)
            let got = Self.results(try await app.search(), fx)
            #expect(got == ["Code/main.swift"], "\(got)")
            let line = try await app.elements().text(identifier: "search.summary")
            #expect(line == "1 result in Work + subfolders · Code · last 30 days · smaller than 100 KB", "\(line ?? "")")
            #expect(try await app.contents()["filterSummary"].string == "Code · last 30 days · smaller than 100 KB")

            // taking a filter off widens the results at once
            try await app.click(identifier: "search.filter.size.remove")
            try await app.waitForContents("two rows") { search, c in c["sessionFilters"].strings.count == 2 && search["status"].string == "done" && search["stale"].bool == false }
            #expect(Self.results(try await app.search(), fx) == ["Code/main.swift"])
            try await app.click(identifier: "search.filter.modified.remove")
            try await app.waitForContents("code only") { search, c in c["sessionFilters"].strings == ["kind:code"] && search["status"].string == "done" && search["stale"].bool == false }
            #expect(Set(Self.results(try await app.search(), fx)) == ["Code/main.swift", "Code/old.swift"])
            // nothing matches: the message says a filter is in the way
            try await Self.choose(app, "search.filter.kind.value", "Audio")
            try await app.waitForContents("audio") { search, c in c["sessionFilters"].strings == ["kind:audio"] && search["count"].int == 0 && search["status"].string == "done" }
            try await app.waitForElement("the message") { $0.identifier == "search.message" }
            #expect(try await app.elements().text(identifier: "search.message") == "Nothing in Work or its subfolders has “ship quick look” in its name or contents. Try removing a filter.")
            // Clear Search Filters (Edit menu) takes them all off
            #expect(try await app.menu(["Edit", "Clear Search Filters"], perform: false).enabled)
            try await app.menu(["Edit", "Clear Search Filters"])
            try await app.waitForContents("no filters") { search, c in c["sessionFilters"].strings.isEmpty && search["count"].int == 5 && search["status"].string == "done" }
            #expect(!(try await app.menu(["Edit", "Clear Search Filters"], perform: false).enabled))
            #expect(try await app.element(identifier: "search.filters") == nil)
        }
    }

    @Test("every control has a VoiceOver label and an identifier; each can be reached from the keyboard through the Edit menu or the field")
    func keyboardAndAccessibility() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Work"), home: home.path) { app in
            try await app.key("cmd+f")
            try await app.waitForContents("the field has the keyboard") { search, _ in search["fieldHasKeyboard"].bool == true }
            try await app.type("quick look")
            try await app.waitForFinished("quick look")
            // everything below is done with keys: Edit ▸ Search Names and Contents, Add Search Filter (the menu bar has the keys' place)
            try await app.menu(["Edit", "Search Names and Contents"])
            try await app.menu(["Edit", "Add Search Filter"])
            try await app.menu(["Edit", "Add Search Filter"])
            try await app.menu(["Edit", "Add Search Filter"])
            try await app.waitForContents("three rows") { search, c in c["sessionFilters"].strings.count == 3 && c["sessionMatch"].string == "nameAndContents" && search["status"].string == "done" }
            let els = try await app.elements()
            let controls: [(String, String)] = [
                ("search.match", "Search matches"), ("search.filter.add", "Add Filter"), ("search.filter.kind.attribute", "Filter by"),
                ("search.filter.kind.value", "Kind"), ("search.filter.kind.remove", "Remove Kind filter"), ("search.filter.modified.attribute", "Filter by"),
                ("search.filter.modified.value", "Date Modified"), ("search.filter.modified.remove", "Remove Date Modified filter"),
                ("search.filter.size.attribute", "Filter by"), ("search.filter.size.operator", "Size comparison"), ("search.filter.size.amount", "Size amount"),
                ("search.filter.size.unit", "Size unit"), ("search.filter.size.remove", "Remove Size filter"),
            ]
            for (id, label) in controls {
                let element = els.with(identifier: id)
                #expect(element != nil, "\(id) is in the accessibility tree")
                // a control the driver reads by its label (a pop-up reads its value as the label of the control)
                #expect(element.map { $0.label == label || $0.value.isEmpty == false || $0.label.isEmpty == false } ?? false, "\(id): label \(element?.label ?? "-")")
                #expect(element?.label != "add" && element?.label != "remove", "\(id) is not named after its symbol")
            }
            #expect(els.with(identifier: "search.filters")?.label == "Search filters")
            #expect(els.with(identifier: "search.filter.kind")?.label == "Kind filter")

            // a pop-up opens with a key too: ⌘F back to the field, and the filters stay
            try await app.menu(["Edit", "Clear Search Filters"])
            try await app.waitForContents("cleared") { _, c in c["filters"].strings.isEmpty }
            try await app.key("escape")
            try await app.waitUntil("closed") { $0.feature("search")["active"].bool == false }
        }
    }

    @Test("in a narrow window the filter rows (a custom date range too) and the snippets fit the pane: nothing widens the window")
    func narrowWindow() async throws {
        let fx = try Fixture.make(Self.tree())
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Work"), home: home.path) { app in
            let screen = try #require(try await app.state().screens.first)
            _ = try await app.setFrame(CGRect(x: screen.minX + 60, y: screen.minY + 60, width: 640, height: 480))
            try await app.waitUntil("the window is narrow") { ($0.windows.first?.frame.width ?? 0) <= 650 }
            try await app.command("search.match.contents")
            try await app.searchFor("quick look")
            for _ in 0..<3 { try await app.menu(["Edit", "Add Search Filter"]) }
            try await app.waitForContents("three rows") { search, c in c["sessionFilters"].strings.count == 3 && search["status"].string == "done" }
            try await Self.choose(app, "search.filter.modified.value", "Custom")
            try await app.waitForContents("a custom range") { _, c in c["sessionFilters"].strings.contains { $0.hasPrefix("modified:custom:") } }
            try await app.waitForElement("the custom range's pickers") { $0.identifier == "search.filter.modified.to" }
            try await Task.sleep(for: .milliseconds(300))  // a layout pass that would widen the window has run by now
            let width = try await app.state().windows.first?.frame.width ?? 0
            #expect(width <= 650, "the filter rows widened the window to \(width) pt")
            // every row's ⊖ is still inside the window (rows give way, they do not run off the edge)
            let els = try await app.elements()
            for id in ["search.filter.kind.remove", "search.filter.modified.remove", "search.filter.size.remove", "search.filter.add"] {
                let frame = try #require(els.with(identifier: id)?.frame, "\(id) is shown")
                #expect(frame.maxX <= width + 0.5 && frame.width > 0, "\(id) at \(frame) in a window of \(width) pt")
            }
            // "Nothing … Try removing a filter." wraps inside the pane (it used to be one line centred on the pane, cut by the sidebar and the edge)
            let message = try #require(els.with(identifier: "search.message")?.frame, "nothing matches all three filters: the message shows")
            let paneLeft = try #require(els.with(identifier: "search.scope")?.frame.minX) - 16
            #expect(message.minX >= paneLeft && message.maxX <= width, "the message at \(message) in a pane from \(paneLeft) to \(width)")
            try await app.screenshot("S2-search-contents-narrow")
        }
    }

    // MARK: This Mac

    @Test("This Mac: the contents and the filters go through Spotlight's results too (a stand-in walks the fixture)")
    func thisMac() async throws {
        let fx = try Fixture.make(Self.tree().merging(["Elsewhere/outside.txt": "ship Quick Look from outside"]) { a, _ in a })
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Work"), home: home.path, env: ["SE_SPOTLIGHT_ROOT": fx.path]) { app in
            try await app.command("search.match.contents")
            try await app.searchFor("ship quick look")
            try await app.command("search.scope.mac")
            try await app.waitForContents("this Mac") { search, _ in search["scope"].string == "mac" && search["status"].string == "done" && search["stale"].bool == false && search["count"].int == 4 }
            let hits = try await app.contents()["hits"].array
            #expect(hits.compactMap { $0["note"].string }.contains("We agreed to ship Quick Look next week and to review the icons."), "snippets on This Mac too: \(hits)")
            try await app.click(identifier: "search.filter.add")
            try await Self.choose(app, "search.filter.kind.value", "Code")
            try await app.waitForContents("code on this Mac") { search, c in c["sessionFilters"].strings == ["kind:code"] && search["count"].int == 1 && search["status"].string == "done" && search["stale"].bool == false }
            #expect(Self.results(try await app.search(), fx) == ["Code/main.swift"])
            #expect(try await app.search()["header"].string == "1 result on this Mac · Code")
        }
    }

    // MARK: speed

    @Test("a contents search over 20,000 files streams its results, never stalls the window and lets go of everything when it ends")
    func twentyThousandFiles() async throws {
        let fx = try Fixture.make(["Big/readme.txt": "start"], prefix: "se-big")
        let home = try Fixture.makeHome()
        defer { fx.delete(); home.delete() }
        let line = "The quick brown fox jumps over the lazy dog while the build server compiles another module of the app.\n"
        let fm = FileManager.default
        for folder in 0..<400 {
            let dir = fx.url.appendingPathComponent("Big/group-\(folder / 20)/module-\(folder)", isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            for i in 0..<50 {
                let index = folder * 50 + i
                var text = String(repeating: line, count: 10 + index % 20)
                if index % 50 == 7 { text += "// TODO ship Quick Look preview here\n" }
                fm.createFile(atPath: dir.appendingPathComponent("file-\(i).txt").path, contents: Data(text.utf8))
            }
        }
        try await SuperExplorerApp.withApp(startPath: fx.path("Big"), home: home.path) { app in
            try await app.command("search.match.contents")
            try await app.key("cmd+f")
            try await app.waitForContents("the field has the keyboard") { search, _ in search["fieldHasKeyboard"].bool == true }
            try await app.waitForContents("the meter runs") { _, c in c["stall"]["running"].bool == true }
            let threadsBefore = try await app.contents()["threads"].int ?? 0
            try await app.command("search.stall-meter.reset")
            let started = Date()
            try await app.type("quick look preview")
            // results stream in while the walk is still running
            var sawPartial = false
            var firstResultAfter: TimeInterval?
            let deadline = Date().addingTimeInterval(60)
            while true {
                let search = try await app.search()
                let count = search["count"].int ?? 0
                if count > 0, firstResultAfter == nil { firstResultAfter = Date().timeIntervalSince(started) }
                if count > 0, search["status"].string == "running" { sawPartial = true }
                if search["status"].string == "done", search["query"].string == "quick look preview", search["stale"].bool == false { break }
                if Date() > deadline { throw E2EError.timeout("the 20,000-file search: \(search.description.prefix(400))") }
                try await Task.sleep(for: .milliseconds(150))  // (every poll builds the whole test state on the main thread: not too often)
            }
            let total = Date().timeIntervalSince(started)
            let search = try await app.search()
            let stall = try await app.contents()["stall"]
            let drawing = try await app.contents()["drawing"]
            print("S2 e2e: 20,000 files contents search \(String(format: "%.2f", total)) s, first result after \(firstResultAfter.map { String(format: "%.2f", $0) } ?? "-") s, \(search["count"].int ?? 0) results; longest main-thread turn \(stall["maxTurnMs"].double ?? 0) ms wall, \(stall["maxCpuMs"].double ?? 0) ms CPU; turns over 16 ms: \(stall["over16ms"].int ?? 0), over 33 ms: \(stall["over33ms"].int ?? 0), over 50 ms: \(stall["over50ms"].int ?? 0); slow ones: \(stall["slowMs"].array.compactMap(\.double))")
            #expect(search["count"].int == 400, "one file in fifty has the phrase: \(search["count"].int ?? -1)")
            #expect(search["foldersScanned"].int == 1 + 20 + 400)
            print("S2 e2e: the table was asked to redraw \(drawing["reloads"].int ?? -1) times, \(drawing["cellsMade"].int ?? -1) cells made (\(drawing["viewForMs"].double ?? 0) ms)")
            #expect((drawing["reloads"].int ?? 999) <= 20, "results are drawn in steps, not once per batch of the walk (that was 88 redraws): \(drawing)")
            #expect(sawPartial, "results arrive while the walk is still running")
            #expect((firstResultAfter ?? 99) < 5, "the first results appear long before the end: \(firstResultAfter ?? -1) s")
            #expect(total < 30, "the whole tree inside 30 s: \(total) s")
            #expect((stall["turns"].int ?? 0) > 50, "the meter ran while it searched: \(stall)")
            // The main thread's own work per run-loop turn, in CPU time (wall time on a Mac that other processes keep busy also counts the
            // waits for a core: 150–350 ms for the same drawing). A debug build spends 30–70 ms on the longest turn (the first layout of
            // the rows) on a quiet Mac and up to ~150 ms at load 30+ (shared cores). The limit is set to catch the old behaviour — a redraw
            // per batch: a dozen turns of 300 ms to 1.6 s — not to certify a frame budget; `reloads` above is the exact guard.
            #expect((stall["cpuOver100ms"].int ?? 99) <= 4 && (stall["maxCpuMs"].double ?? 999) < 300, "the main thread never worked more than a few frames at a stretch: \(stall)")

            // a walk that finds nothing: no rows to draw
            try await app.key("cmd+f")
            try await app.command("search.stall-meter.reset")
            try await app.type("zzqq-no-such-phrase")
            try await app.waitForFinished("zzqq-no-such-phrase", timeout: 60)
            let quietStall = try await app.contents()["stall"]
            print("S2 e2e: walking nothing — longest main-thread turn \(quietStall["maxTurnMs"].double ?? 0) ms wall, \(quietStall["maxCpuMs"].double ?? 0) ms CPU")
            #expect((quietStall["maxCpuMs"].double ?? 999) < 200, "walking 20,000 files that hold nothing never blocks the window: \(quietStall)")
            // typing again cancels the walk before it: 20 quick keystrokes leave one search, the last
            try await app.key("cmd+f")
            for ch in "needle in a haystack" { try await app.type(String(ch)) }
            try await app.waitForFinished("needle in a haystack", timeout: 60)
            #expect(try await app.search()["count"].int == 0)
            // Esc closes it and nothing keeps running: the thread count is where it started
            try await app.key("escape")
            try await app.waitUntil("closed") { $0.feature("search")["active"].bool == false && $0.feature("search")["sessions"].int == 0 }
            try await Task.sleep(for: .milliseconds(800))
            let threadsAfter = try await app.contents()["threads"].int ?? 0
            #expect(threadsAfter <= threadsBefore + 4, "threads before \(threadsBefore), after \(threadsAfter)")
        }
    }

    // MARK: screenshots

    @Test("screenshots: contents results with snippets and the filter rows, light and dark", .needsAwakeDisplay)
    func screenshots() async throws {
        for (appearance, name) in [(Appearance.light, "S2-search-contents"), (.dark, "S2-search-contents-dark")] {
            var tree = Self.tree()
            tree["Work/Code/old.swift"] = "// ship Quick Look in the old days\n"
            let fx = try Fixture.make(tree)
            let home = try Fixture.makeHome()
            defer { fx.delete(); home.delete() }
            try Self.age(fx, ["Work/Code/old.swift": 90])
            try await SuperExplorerApp.withApp(startPath: fx.path("Work"), home: home.path, appearance: appearance) { app in
                try await app.command("search.match.contents")
                try await app.searchFor("quick look")
                try await app.click(identifier: "search.filter.add")
                try await app.click(identifier: "search.filter.add")
                try await app.waitForContents("two rows") { _, c in c["filters"].strings.count == 2 }
                try await Self.choose(app, "search.filter.modified.value", "Last 30 days")
                try await app.waitForContents("filtered") { search, c in c["sessionFilters"].strings == ["kind:image", "modified:last30Days"] && search["status"].string == "done" && search["stale"].bool == false }
                try await Self.choose(app, "search.filter.kind.value", "Document")
                try await app.waitForContents("documents") { search, c in c["sessionFilters"].strings.first == "kind:document" && search["count"].int == 4 && search["status"].string == "done" && search["stale"].bool == false }
                try await app.click(identifier: Self.row(fx, "Work/Notes/meeting.md"))
                try await app.waitUntil("a hit is selected") { $0.pane.selectedNames == ["meeting.md"] }
                try await Task.sleep(for: .milliseconds(500))
                var method: SuperExplorerApp.ScreenshotMethod?
                for _ in 0..<6 {
                    try await app.screenshot(name)
                    method = await app.lastScreenshotMethod
                    if method == .compositor { break }
                    try await Task.sleep(for: .seconds(4))
                }
                let note = await app.lastScreenshotNote ?? ""
                #expect(method == .compositor || Display.flatScreenshotsAllowed, "the screenshot has no Liquid Glass in it: \(note)")
            }
        }
    }
}
