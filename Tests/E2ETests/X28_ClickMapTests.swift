import CoreGraphics
import E2EKit
import Foundation
import Testing

/// X28 — a click on the files or on the terminal always makes that part the active one, keyboard included. Two halves:
/// - a "click map": real presses on a grid of points over a pane (tiles, the room between them, the strips, the text of a terminal and the
///   rim round it), each from a state in which the pane does NOT have the keyboard; after every press the pane under it is the active one
///   and holds it;
/// - and nothing but the user moves it: a folder whose files change all the time, a program that prints all the time.
@Suite("X28 · A click makes a pane the active one", .serialized)
struct ClickMapTests {
    static let zshrc = """
        PROMPT='se %1~ %# '
        unset RPROMPT
        unsetopt BEEP
        """

    static func makeHome() throws -> Fixture {
        var tree: [String: Fixture.Node] = [".zshrc": .file(zshrc + "\n"), "Documents/notes.txt": "notes"]
        for i in 1...9 { tree["Projects/app/file-\(i).txt"] = .file("file \(i)\n") }
        for name in ["Sources", "Tests", "docs"] { tree["Projects/app/\(name)/a.txt"] = "a" }
        // prints and renames its window twenty times a second, as an agent at work does
        tree["Projects/noise.zsh"] = .file("while true; do printf '\\e]0;at work %s\\a.' $RANDOM; sleep 0.05; done\n")
        return try Fixture.makeHome(tree)
    }

    static let env = ["SHELL": "/bin/zsh"]

    struct Point: Sendable { let x: Double, y: Double }

    static func split(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state(light: true).feature("split") }

    static func rect(_ json: JSONValue) -> CGRect {
        CGRect(x: json["x"].double ?? 0, y: json["y"].double ?? 0, width: json["width"].double ?? 0, height: json["height"].double ?? 0)
    }

    /// The part of pane `number` the user sees, in window coordinates: beside the sidebar, below the toolbar, above the bars.
    static func visibleArea(_ app: SuperExplorerApp, _ number: Int) async throws -> CGRect {
        let panes = try await split(app)["panes"].array
        return panes.indices.contains(number - 1) ? rect(panes[number - 1]["visible"]) : .zero
    }

    /// A grid of points over the area, without the ones on a control (a button does something, a pop-up would open its menu).
    static func grid(_ app: SuperExplorerApp, over area: CGRect, columns: Int, rows: Int, edge: Double = 5) async throws -> [Point] {
        let controls = try await app.elements().filter {
            ["AXButton", "AXMenuButton", "AXPopUpButton", "AXRadioButton", "AXCheckBox", "AXSplitter", "AXTextField"].contains($0.role) && $0.frame.width > 0
        }
        var points: [Point] = []
        for row in 0..<rows {
            for column in 0..<columns {
                let fx = Double(column) / Double(columns - 1), fy = Double(row) / Double(rows - 1)
                let x = (area.minX + edge + (area.width - 2 * edge) * fx).rounded()
                let y = (area.minY + edge + (area.height - 2 * edge) * fy).rounded()
                if controls.contains(where: { $0.frame.insetBy(dx: -2, dy: -2).contains(CGPoint(x: x, y: y)) }) { continue }
                points.append(Point(x: x, y: y))
            }
        }
        return points
    }

    /// Is `pane` the active one, and does it have the keyboard? Asked for up to 0.4 s: the keyboard follows a turn later.
    static func holds(_ app: SuperExplorerApp, pane: Int) async throws -> (yes: Bool, split: JSONValue) {
        var now = try await split(app)
        for _ in 0..<12 where !(now["active"].int == pane && now["keyboardPane"].int == pane) {
            try await Task.sleep(for: .milliseconds(30))
            now = try await split(app)
        }
        return (now["active"].int == pane && now["keyboardPane"].int == pane, now)
    }

    static func describe(_ split: JSONValue) -> String {
        "active \(split["active"].int ?? -1), keyboard in \(split["keyboardPane"].int ?? -1) [\(split["firstResponder"].string ?? "")], press \(split["lastPress"])"
    }

    /// Press every point; before each one `prepare` puts the keyboard somewhere else. Answers what went wrong, one line a point.
    static func missed(
        _ app: SuperExplorerApp, pane: Int, points: [Point], prepare: (SuperExplorerApp) async throws -> Void
    ) async throws -> [String] {
        var out: [String] = []
        for point in points {
            try await prepare(app)
            try await app.click(x: point.x, y: point.y)
            let (yes, split) = try await holds(app, pane: pane)
            if !yes { out.append("(\(Int(point.x)), \(Int(point.y))): \(describe(split))") }
        }
        return out
    }

    /// The presses did it themselves, not the look at who has the keyboard a moment later (`SplitGridView.keyboardMayBeLost`).
    static func withoutRescues(_ app: SuperExplorerApp, line: Int = #line) async throws {
        let rescues = try await split(app)["keyboardRescues"].int ?? -1
        #expect(rescues == 0, "line \(line): \(rescues) times nobody had the keyboard")
    }

    static func report(_ title: String, _ points: Int, _ missed: [String]) {
        print("CLICKMAP \(title): \(points) points, \(missed.count) missed")
        for line in missed { print("CLICKMAP   \(line)") }
        #expect(missed.isEmpty, "\(title): \(missed.count) of \(points) presses did not make the pane the active one with the keyboard")
    }

    /// Files on the left (pane 1), a terminal at its prompt on the right (pane 2, active) — in the focused window.
    static func openTerminal(_ app: SuperExplorerApp, view: String) async throws {
        if view != "List" { try await app.chooseView(view) }
        try await app.key("ctrl+`")
        try await app.waitUntil("split right") { $0.feature("split")["layout"].string == "right" }
        do {
            try await app.waitUntil(timeout: 10, "a prompt in app, with the keyboard") { state in
                state.feature("terminal")["terminals"].array.contains { $0["focused"].bool == true && $0["text"].string?.contains("se app %") == true }
            }
        } catch {
            let state = try await app.state(light: true)
            let shells = state.feature("terminal")["terminals"].array.map { "focused \($0["focused"]), running \($0["running"]), “\($0["text"].string?.suffix(60) ?? "")”" }
            Issue.record("the new terminal has no prompt or no keyboard: \(shells) — \(describe(state.feature("split")))")
            throw error
        }
    }

    /// Make `pane` the active one by its key, and wait until it has the keyboard.
    static func go(_ app: SuperExplorerApp, to pane: Int, line: Int = #line) async throws {
        let answer = try await app.key("cmd+opt+\(pane)")
        let (yes, split) = try await holds(app, pane: pane)
        if !yes { throw E2EError.notFound("line \(line): ⌥⌘\(pane) (\(answer)) did not make pane \(pane) the active one: \(describe(split))") }
    }

    @Test("files beside a terminal: every press in either part makes it the active one, in every view", arguments: ["Icons", "List", "Columns", "Gallery"])
    func everyPoint(view: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app, view: view)
            let files = try await Self.grid(app, over: try await Self.visibleArea(app, 1), columns: 6, rows: 7)
            let terminal = try await Self.grid(app, over: try await Self.visibleArea(app, 2), columns: 5, rows: 6)
            #expect(files.count > 30 && terminal.count > 20, "the map has \(files.count) and \(terminal.count) points")

            Self.report("\(view): files, from the terminal", files.count, try await Self.missed(app, pane: 1, points: files) { try await Self.go($0, to: 2) })
            Self.report("\(view): terminal, from the files", terminal.count, try await Self.missed(app, pane: 2, points: terminal) { try await Self.go($0, to: 1) })

            // the pane is the active one already, but a view outside the panes has the keyboard
            for (pane, points) in [(1, files), (2, terminal)] {
                try await Self.go(app, to: pane)
                Self.report(
                    "\(view): \(pane == 1 ? "files" : "terminal"), active, the keyboard outside", points.count,
                    try await Self.missed(app, pane: pane, points: points) { app in
                        try await app.command("quicklook.test.focus-outside")
                        try await app.waitUntil("nobody in the panes has the keyboard") {
                            $0.feature("split")["keyboardPane"].int == 0 && $0.feature("split")["active"].int == pane
                        }
                    })
            }
            try await Self.withoutRescues(app)
        }
    }

    @Test("a terminal split into several shells: a press anywhere in a shell makes that shell the one that is typed in")
    func everyShell() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            try await app.setFrame(CGRect(x: 60, y: 60, width: 1700, height: 900))
            try await Self.openTerminal(app, view: "List")
            try await app.command("terminal.split-right")
            try await app.waitUntil("two shells") { $0.feature("terminal")["terminals"].array.count == 2 }
            try await app.command("terminal.split-down")
            try await app.waitUntil("three shells") { $0.feature("terminal")["terminals"].array.count == 3 }
            try await app.waitUntil(timeout: 10, "every shell is at its prompt") {
                $0.feature("terminal")["terminals"].array.allSatisfy { $0["text"].string?.contains("se app %") == true }
            }
            let shells = try await app.state().feature("terminal")["terminals"].array
            var missed: [String] = []
            var count = 0
            for from in ["files", "another shell"] {
                for (index, shell) in shells.enumerated() {
                    // 4 pt off the sides (a divider is grabbed from 3 pt either side of its line) and 1 pt off the top and bottom edge
                    let area = Self.rect(shell["frame"]).insetBy(dx: 4, dy: 1)
                    for point in try await Self.grid(app, over: area, columns: 5, rows: 6, edge: 0) {
                        let nearDivider = shells.contains { other in
                            let r = Self.rect(other["frame"])
                            return other != shell && abs(r.minY - point.y) < 5 || other != shell && abs(r.maxY - point.y) < 5
                        }
                        if nearDivider { continue }
                        count += 1
                        if from == "files" {
                            try await Self.go(app, to: 1)
                        } else {
                            let other = Self.rect(shells[(index + 1) % shells.count]["frame"])
                            try await app.click(x: other.minX + 60, y: other.minY + 60)
                        }
                        try await app.click(x: point.x, y: point.y)
                        var now: JSONValue = .null
                        for _ in 0..<12 {
                            now = try await app.state(light: true).feature("terminal")["terminals"].array.first { $0["shellID"] == shell["shellID"] } ?? .null
                            if now["focused"].bool == true, now["modelFocus"].bool == true { break }
                            try await Task.sleep(for: .milliseconds(30))
                        }
                        if now["focused"].bool != true || now["modelFocus"].bool != true {
                            missed.append(
                                "from \(from), shell \(index + 1) (\(Int(point.x)), \(Int(point.y))): keyboard \(now["focused"]), "
                                    + "model \(now["modelFocus"]), \(Self.describe(try await Self.split(app)))")
                        }
                    }
                }
            }
            Self.report("three shells", count, missed)
        }
    }

    // MARK: a text that is being typed outside the panes

    @Test("typing in the search field or the address bar: a press on the files, the strip or the terminal ends it; a control of the pane does not")
    func typingElsewhere() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            // one pane: the room under the last row
            let list = try #require(try await app.element(identifier: "list"))
            try await app.command("search.focus")
            try await app.waitUntil("the field has the keyboard") { $0.feature("search")["fieldHasKeyboard"].bool == true }
            try await Task.sleep(for: .milliseconds(700))  // the toolbar opens the field, and hands it the keyboard once more when it is open
            try await app.click(x: list.frame.midX, y: list.frame.maxY - 60)
            try await app.waitUntil("the list has the keyboard") { $0.feature("split")["keyboardPane"].int == 1 }

            try await Self.openTerminal(app, view: "List")
            let area = try await Self.visibleArea(app, 1)
            // the address bar, from the active pane's own strip and from the terminal's rim
            for (pane, x, y) in [(1, area.midX, area.minY + 12), (2, area.maxX + 6, area.midY)] {
                try await Self.go(app, to: pane)
                try await app.key("cmd+l")
                try await app.waitUntil("a path is being typed") { $0.feature("split")["keyboardPane"].int == 0 }
                try await app.click(x: x, y: y)
                let (yes, split) = try await Self.holds(app, pane: pane)
                #expect(yes, "a press in pane \(pane) while a path was being typed: \(Self.describe(split))")
                #expect(try await app.state(light: true).feature("pathbar")["editing"].bool != true, "the crumbs are back")
            }

            // a search in the files: its scope is chosen while the typing goes on, a press on the results ends it
            try await Self.go(app, to: 1)
            try await app.command("search.focus")
            try await app.waitUntil("the field has the keyboard") { $0.feature("search")["fieldHasKeyboard"].bool == true }
            try await Task.sleep(for: .milliseconds(700))
            try await app.type("file")
            try await app.waitUntil("results") { ($0.feature("search")["count"].int ?? 0) >= 9 }
            try await app.click(label: "This Folder Only", role: "AXRadioButton")
            try await app.waitUntil("another scope") { $0.feature("search")["scope"].string == "folder" }
            #expect(try await app.state(light: true).feature("search")["fieldHasKeyboard"].bool == true, "the typing goes on")
            let results = try #require(try await app.element(identifier: "search-results"))
            try await app.click(x: results.frame.midX, y: results.frame.maxY - 60)
            let (yes, split) = try await Self.holds(app, pane: 1)
            #expect(yes, "a press on the room under the results: \(Self.describe(split))")
        }
    }

    /// The toolbar's search field used to take the keyboard back 0.2 s after the user had left it, once after every ⌘F: what was typed for the
    /// terminal went into a new search. However it is left, and however soon, the keyboard stays where the user put it.
    @Test("⌘F and back to the files or the terminal, by a press or a key: the search field does not take the keyboard back")
    func theSearchFieldLetsGo() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app, view: "Icons")
            let files = try await Self.visibleArea(app, 1), terminal = try await Self.visibleArea(app, 2)
            typealias Way = (name: String, pane: Int, go: @Sendable (SuperExplorerApp) async throws -> Void)
            let ways: [Way] = [
                ("a press in the terminal", 2, { try await $0.click(x: terminal.midX, y: terminal.midY) }),
                ("a press in the files", 1, { try await $0.click(x: files.midX, y: files.maxY - 30) }),
                ("Esc", 1, { _ = try await $0.key("escape") }),
                ("⌥⌘2", 2, { _ = try await $0.key("cmd+opt+2") }),
                ("⌥⌘→", 2, { _ = try await $0.key("cmd+opt+right") }),
                ("⌃`", 2, { _ = try await $0.key("ctrl+`") }),
            ]
            for way in ways {
                // at once, while the field is still opening, and when it has long been open
                for wait in [0, 120, 900] {
                    try await Self.go(app, to: 1)
                    try await app.key("cmd+f")
                    try await app.waitUntil("the field has the keyboard") { $0.feature("search")["fieldHasKeyboard"].bool == true }
                    try await Task.sleep(for: .milliseconds(wait))
                    try await way.go(app)
                    let (yes, _) = try await Self.holds(app, pane: way.pane)
                    try await Task.sleep(for: .milliseconds(1000))  // the field folds up in the meantime
                    let split = try await Self.split(app)
                    #expect(
                        yes && split["active"].int == way.pane && split["keyboardPane"].int == way.pane,
                        "\(way.name), \(wait) ms after ⌘F: \(yes ? "the keyboard went away again" : "no keyboard") — \(Self.describe(split))")
                }
            }
            // …and typing goes on where the user is, not in a search
            try await Self.go(app, to: 2)
            try await TerminalPaneE2ETests.run(app, "echo typed-$((6*7))")
            try await TerminalPaneE2ETests.waitForText(app, "typed-42")
            #expect(try await app.state(light: true).feature("search")["active"].bool == false)

            // the field is still there for whoever asks: ⌘F, a word, the hits
            try await Self.go(app, to: 1)
            try await app.key("cmd+f")
            try await app.type("file")
            try await app.waitUntil("results") { ($0.feature("search")["count"].int ?? 0) >= 9 }
            // the address bar lets go to a key, too
            try await app.key("escape")
            try await app.waitUntil("the files are back") { $0.feature("search")["active"].bool == false && $0.feature("split")["keyboardPane"].int == 1 }
            try await app.key("cmd+l")
            try await app.waitUntil("a path is being typed") { $0.feature("split")["keyboardPane"].int == 0 }
            try await app.key("cmd+opt+2")
            let (yes, split) = try await Self.holds(app, pane: 2)
            #expect(yes, "⌥⌘2 from the address bar: \(Self.describe(split))")
            #expect(try await app.state(light: true).feature("pathbar")["editing"].bool != true, "the crumbs are back")
        }
    }

    /// A name that is being typed is kept when the user goes on somewhere else, by a key as by a press.
    /// The list comes back when the last letter is deleted, and leaves the keyboard in the field; the field used to fetch it back for a
    /// fifth of a second, from whoever had left it by then, too.
    @Test("the last letter of a search is deleted and the user leaves at once: the keyboard is where they went", arguments: ["Icons", "List", "Columns", "Gallery"])
    func theLastLetterDeleted(view: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app, view: view)
            let files = try await Self.visibleArea(app, 1)
            let ways: [(String, Int, (SuperExplorerApp) async throws -> Void)] = [
                ("Esc", 1, { try await $0.key("escape") }),
                ("⌥⌘2", 2, { try await $0.key("cmd+opt+2") }),
                ("a click on the files", 1, { try await $0.click(x: files.midX, y: files.maxY - 20) }),
                ("nothing", 0, { _ in }),
            ]
            for round in 0..<3 {
                for (name, pane, leave) in ways {
                    try await Self.go(app, to: 1)
                    try await app.key("cmd+f")
                    try await app.type("f")
                    try await app.waitUntil("the hits show") { ($0.feature("search")["count"].int ?? 0) > 0 }
                    try await app.key("delete")
                    if round > 0 { try await Task.sleep(for: .milliseconds(60 * round)) }
                    try await leave(app)
                    try await app.waitUntil("\(name): the search is over") { $0.feature("search")["active"].bool == false }
                    // a moment longer than anything that hands the keyboard over by itself
                    try await Task.sleep(for: .milliseconds(450))
                    let split = try await Self.split(app)
                    #expect(split["keyboardPane"].int == pane, "\(view), \(name), round \(round): \(Self.describe(split))")
                    if pane == 0 {
                        try await app.type("file-3")
                        try await app.waitUntil("typing goes on in the field") { $0.feature("search")["field"].string == "file-3" }
                        try await app.key("escape")
                        try await app.waitUntil("the search is over") { $0.feature("search")["active"].bool == false }
                    }
                }
            }
        }
    }

    @Test("the search field or the address bar has the keyboard and the user goes to a folder or a tag: the files have it then", arguments: ["cmd+f", "cmd+l"])
    func goingSomewhereEndsTheField(field: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let env = Self.env.merging(["SE_SPOTLIGHT_ROOT": home.path]) { $1 }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: env) { app in
            try await app.setWindowHeight(1000)
            try await app.waitForElement("the tags are on screen") { $0.identifier == "sidebar.tag:Red" }
            try await Self.openTerminal(app, view: "List")
            try await Self.go(app, to: 1)
            let row = try #require(try await app.elements().first { $0.identifier == "sidebar:\(home.path("Documents"))" }).frame
            let back = try #require(try await app.elements().first { $0.identifier == "toolbar.go.back" }).frame
            // Documents and back again, by a row of the sidebar, the button, the keys; every step starts in the field
            let steps: [(String, String, (SuperExplorerApp) async throws -> Void)] = [
                ("a folder in the sidebar", "Documents", { try await $0.click(x: row.minX + 40, y: row.midY) }),
                ("the Back button", "Projects/app", { try await $0.click(x: back.midX, y: back.midY) }),
                ("⌘]", "Documents", { try await $0.key("cmd+]") }),
                ("⌘[", "Projects/app", { try await $0.key("cmd+[") }),
                ("Go ▸ Enclosing Folder", "Projects", { try await $0.menu(["Go", "Enclosing Folder"]) }),
                ("a tag in the sidebar", "Projects", { try await $0.click(identifier: "sidebar.tag:Red") }),
                ("another view", "Projects", { try await $0.key("cmd+1") }),
            ]
            for (name, folder, go) in steps {
                try await app.key(field)
                try await app.waitUntil("\(field) has the keyboard") {
                    $0.feature("split")["keyboardPane"].int == 0 && $0.feature("split")["firstResponder"].string == "NSTextView"
                }
                try await go(app)
                try await app.waitUntil("\(name): the folder") { $0.focusedWindow?.activeTab?.panes.first?.path == home.path(folder) }
                let (yes, split) = try await Self.holds(app, pane: 1)
                #expect(yes, "\(field), then \(name): \(Self.describe(split))")
                // …for good, and the address bar shows its crumbs again
                try await Task.sleep(for: .milliseconds(400))
                let state = try await app.state(light: true), later = state.feature("split")
                #expect(later["active"].int == 1 && later["keyboardPane"].int == 1, "\(field), then \(name), later: \(Self.describe(later))")
                #expect(state.feature("pathbar")["editing"].bool != true, "\(field), then \(name): the address bar is still a field")
            }
            // the folder changing under the pane is not the user's going anywhere: the terminal's `cd` leaves the field alone
            try await Self.go(app, to: 2)
            try await app.type("sleep 1; cd ~/Documents")
            try await app.key("return")
            try await Self.go(app, to: 1)
            try await app.key(field)
            try await app.waitUntil("the files followed the terminal") { $0.focusedWindow?.activeTab?.panes.first?.path == home.path("Documents") }
            try await Task.sleep(for: .milliseconds(400))
            let split = try await Self.split(app)
            #expect(split["keyboardPane"].int == 0 && split["firstResponder"].string == "NSTextView", "\(field) lost the keyboard to a cd: \(Self.describe(split))")
        }
    }

    @Test("a name that is being typed: ⌥⌘2 and ⌥⌘→ go to the terminal and keep it")
    func keysEndARename() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app, view: "List")
            for (key, old, new) in [("cmd+opt+2", "file-3.txt", "three.txt"), ("cmd+opt+right", "file-4.txt", "four.txt")] {
                try await Self.go(app, to: 1)
                try await app.click(identifier: "entry:\(home.path("Projects/app/\(old)"))")
                try await app.waitUntil("\(old) is selected") { $0.pane.selectedNames == [old] }
                try await app.key("return")
                try await app.waitUntil("the name is being edited") { $0.feature("fileops")["rename"]["path"].string == home.path("Projects/app/\(old)") }
                try await app.key("cmd+a")
                try await app.type(new)
                try await app.key(key)
                let (yes, split) = try await Self.holds(app, pane: 2)
                #expect(yes, "\(key) while a name is typed: \(Self.describe(split))")
                try await app.waitUntil("\(new) is there") { state in
                    state.feature("fileops")["rename"].isNull && FileManager.default.fileExists(atPath: home.path("Projects/app/\(new)"))
                }
                #expect(!FileManager.default.fileExists(atPath: home.path("Projects/app/\(old)")))
                let later = try await Self.split(app)
                #expect(later["active"].int == 2 && later["keyboardPane"].int == 2, "…and stays there: \(Self.describe(later))")
            }
        }
    }

    @Test("a name that ends with Tab or ⇧Tab is kept and the files have the keyboard again, in every view", arguments: ["Icons", "List", "Columns", "Gallery"])
    func tabEndsARename(view: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            if view != "List" {
                try await app.chooseView(view)
                try await app.waitUntil("the files are there in \(view)") { !$0.feature("split").isNull && $0.pane.viewMode != "list" }
                try await Task.sleep(for: .milliseconds(500))  // the new view is laid out: a click finds its file
            }
            // alone in the tab, then beside a terminal
            for (layout, names) in [("alone", ["file-3.txt", "file-4.txt"]), ("beside a terminal", ["file-5.txt", "file-6.txt"])] {
                if layout != "alone" {
                    try await Self.openTerminal(app, view: "List")  // (the view is chosen already)
                    try await Self.go(app, to: 1)
                }
                for (key, old) in zip(["tab", "shift+tab"], names) {
                    // (it stays beside its neighbours, so the gallery's strip keeps them in sight)
                    let new = old.replacingOccurrences(of: ".txt", with: "x.txt"), where_ = "\(view), \(layout), \(key)"
                    try await app.click(identifier: "entry:\(home.path("Projects/app/\(old)"))")
                    try await app.waitUntil("\(old) is selected") { $0.focusedWindow?.activeTab?.panes.first?.selectedNames == [old] }
                    try await app.key("return")
                    try await app.waitUntil("the name is being edited") { $0.feature("fileops")["rename"]["path"].string == home.path("Projects/app/\(old)") }
                    try await app.key("cmd+a")
                    try await app.type(new)
                    try await app.key(key)
                    let now = try await Self.split(app)
                    #expect(now["active"].int == 1 && now["keyboardPane"].int == 1, "\(where_): \(Self.describe(now))")
                    try await app.waitUntil("\(where_): the new name is there and selected") { state in
                        state.feature("fileops")["rename"].isNull && state.focusedWindow?.activeTab?.panes.first?.selectedNames == [new]
                    }
                    let later = try await Self.split(app)
                    #expect(later["active"].int == 1 && later["keyboardPane"].int == 1, "\(where_), renamed: \(Self.describe(later))")
                    #expect(later["keyboardRescues"].int == 0, "\(where_): nobody had the keyboard for a moment")
                }
            }
        }
    }

    @Test("a new folder, and on to the terminal or the search field at once: its name does not open and take the keyboard back", arguments: ["Icons", "List", "Columns", "Gallery"])
    func aNewFolderThatWasLeft(view: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app, view: view)
            for (round, leave) in ["cmd+opt+2", "cmd+f"].enumerated() {
                try await Self.go(app, to: 1)
                try await app.key("shift+cmd+n")
                try await app.key(leave)
                let folder = round == 0 ? "untitled folder" : "untitled folder 2"
                try await app.waitUntil("the folder is listed and selected") { state in
                    state.focusedWindow?.activeTab?.panes.first?.selectedNames == [folder]
                }
                for _ in 0..<10 {
                    try await Task.sleep(for: .milliseconds(100))
                    let state = try await app.state(light: true), now = state.feature("split")
                    #expect(state.feature("fileops")["rename"].isNull, "\(view), after \(leave) the name opened: \(Self.describe(now))")
                    let there = round == 0 ? now["active"].int == 2 && now["keyboardPane"].int == 2 : state.feature("search")["fieldHasKeyboard"].bool == true
                    guard there else {
                        Issue.record("\(view), after \(leave) the keyboard went back: \(Self.describe(now))")
                        break
                    }
                }
                try await app.key("escape")
            }
            // …but who stays gets the name to edit
            try await Self.go(app, to: 1)
            try await app.key("shift+cmd+n")
            try await app.waitUntil("the new folder's name is being edited") {
                $0.feature("fileops")["rename"]["path"].string == home.path("Projects/app/untitled folder 3")
            }
            try await app.key("escape")
            // …and so does who asks for one in the right-click menu, with the keyboard still in the search field
            guard view == "List" || view == "Icons" else { return }
            try await app.key("cmd+f")
            try await app.waitUntil("the search field has the keyboard") { $0.feature("search")["fieldHasKeyboard"].bool == true }
            let area = try await Self.visibleArea(app, 1)
            try await app.click(x: area.midX, y: area.maxY - 25, button: .right)
            #expect(try await app.menu(["Context Menu", "New Folder"]).performed)
            try await app.waitUntil("the name is being edited, asked for from the right-click menu") {
                $0.feature("fileops")["rename"]["path"].string == home.path("Projects/app/untitled folder 4")
            }
            try await app.key("escape")
        }
    }

    @Test("nobody has the keyboard any more: the active part takes it, the files or the terminal")
    func nobodyHasTheKeyboard() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            // one pane alone
            try await app.command("split.e2e-keyboard-to-nobody")
            #expect(try await Self.holds(app, pane: 1).yes, "the files, alone")
            try await Self.openTerminal(app, view: "List")
            for view in ["List", "Icons", "Columns", "Gallery"] {
                try await Self.go(app, to: 1)
                if view != "List" { try await app.chooseView(view) }
                for pane in [1, 2] {
                    try await Self.go(app, to: pane)
                    let before = try await Self.split(app)["keyboardRescues"].int ?? 0
                    try await app.command("split.e2e-keyboard-to-nobody")
                    let (yes, split) = try await Self.holds(app, pane: pane)
                    #expect(yes, "\(view), \(pane == 1 ? "files" : "terminal"): \(Self.describe(split))")
                    #expect(split["keyboardRescues"].int == before + 1)
                }
            }
            // …but a field that is opened right then keeps it
            try await app.command("split.e2e-keyboard-to-nobody")
            try await app.key("cmd+f")
            for _ in 0..<10 {
                try await Task.sleep(for: .milliseconds(50))
                let state = try await app.state(light: true)
                #expect(state.feature("search")["fieldHasKeyboard"].bool == true, "\(Self.describe(state.feature("split")))")
            }
        }
    }

    /// After a start every tab is there again, but shown only once the user goes to it.
    @Test("tabs that come back after a start: the part that was active has the keyboard, and the first press on the other one counts")
    func afterAStart() async throws {
        let home = try Self.makeHome()
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer {
            home.delete()
            try? FileManager.default.removeItem(at: userData)
        }
        let views = ["List", "Icons", "Columns"], active = [2, 1, 2]  // in the second tab the user was in the files
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, userData: userData.path, env: Self.env) { app in
            for (index, view) in views.enumerated() {
                if index > 0 {
                    try await app.key("cmd+t")
                    try await app.waitUntil("a new tab") { $0.tabCount == index + 1 && $0.focusedWindow?.activeTab?.panes.count == 1 }
                    let (yes, split) = try await Self.holds(app, pane: 1)
                    #expect(yes, "the files of a new tab have the keyboard: \(Self.describe(split))")
                }
                try await Self.openTerminal(app, view: view)
                try await Self.go(app, to: 1)
                try await Self.go(app, to: active[index])
            }
        }
        try await SuperExplorerApp.withApp(startPath: home.path, home: home.path, userData: userData.path, env: Self.env) { app in
            try await app.waitUntil("the tabs are back") { $0.tabCount == 3 && $0.focusedWindow?.activeTab?.panes.count == 2 }
            var shown = 2  // the last one is in front
            for step in 0..<6 {
                let (yes, split) = try await Self.holds(app, pane: active[shown])
                #expect(yes, "tab \(shown + 1), \(step < 3 ? "shown for the first time" : "shown again"): \(Self.describe(split))")
                if step < 3 {
                    // the other part, with the very first press, and back
                    for pane in [3 - active[shown], active[shown]] {
                        let area = try await Self.visibleArea(app, pane)
                        try await app.click(x: area.midX, y: area.maxY - 30)
                        let (pressed, after) = try await Self.holds(app, pane: pane)
                        #expect(pressed, "tab \(shown + 1), a press in pane \(pane): \(Self.describe(after))")
                    }
                }
                let next = (shown + 1) % 3
                try await app.key("ctrl+tab")
                try await app.waitUntil("tab \(next + 1) shows") { $0.focusedWindow?.tabs.firstIndex(where: \.isActive) == next }
                shown = next
            }
        }
    }

    // MARK: nothing but the user moves it

    /// Files come, change, get another name and go in `folder`, about twenty times a second, until the task is cancelled.
    static func churn(_ fx: Fixture, _ folder: String) -> Task<Int, Never> {
        Task {
            var i = 0
            while !Task.isCancelled {
                i += 1
                let name = "\(folder)/busy-\(i % 7).txt"
                switch i % 4 {
                case 0: try? fx.write("\(folder)/file-3.txt", "changed \(i)\n")
                case 1: try? fx.write(name, "new \(i)\n")
                case 2: try? fx.remove("\(folder)/busy-\((i - 1) % 7).txt")
                default: try? fx.write("\(folder)/.hidden-\(i % 3)", "x")
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return i
        }
    }

    @Test("the files change all the time: the terminal that is typed in keeps the keyboard, and every press still counts", arguments: ["Icons", "List", "Columns", "Gallery"])
    func busyFolder(view: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            // a file is selected, as after a click on it: a refresh has a selection to look after
            try await app.click(identifier: "entry:\(home.path("Projects/app/file-3.txt"))")
            try await app.waitUntil("selected") { $0.pane.selectedNames == ["file-3.txt"] }
            try await Self.openTerminal(app, view: view)
            let files = try await Self.visibleArea(app, 1), terminal = try await Self.visibleArea(app, 2)

            let changes = Self.churn(home, "Projects/app")
            defer { changes.cancel() }
            let before = try await Self.split(app)["keyboardMoves"].int ?? 0
            for _ in 0..<20 {
                try await Task.sleep(for: .milliseconds(150))
                let now = try await Self.split(app)
                #expect(now["active"].int == 2 && now["keyboardPane"].int == 2, "\(view): the files took over by themselves: \(Self.describe(now))")
            }
            // …also when the selected file itself goes
            try home.remove("Projects/app/file-3.txt")
            try await Task.sleep(for: .milliseconds(800))
            let after = try await Self.split(app)
            #expect(after["keyboardMoves"].int == before, "\(view): the keyboard went away \((after["keyboardMoves"].int ?? 0) - before) times")
            try await TerminalPaneE2ETests.run(app, "echo typed-$((6*7))")
            try await TerminalPaneE2ETests.waitForText(app, "typed-42")

            // presses while everything moves: each one counts at once, and stays
            var missed: [String] = []
            for round in 0..<8 {
                for (pane, x, y) in [
                    (1, files.minX + 40 + Double(round) * 30, files.maxY - 30 - Double(round) * 12), (2, terminal.minX + 30 + Double(round) * 40, terminal.midY + Double(round) * 10),
                ] {
                    try await app.click(x: x, y: y)
                    let (yes, split) = try await Self.holds(app, pane: pane)
                    if !yes { missed.append("\(view), round \(round), pane \(pane): \(Self.describe(split))") }
                    try await Task.sleep(for: .milliseconds(300))
                    let later = try await Self.split(app)
                    if later["active"].int != pane || later["keyboardPane"].int != pane {
                        missed.append("\(view), round \(round), pane \(pane), 0.3 s later: \(Self.describe(later))")
                    }
                }
            }
            Self.report("\(view): files that change", 16, missed)
            changes.cancel()
            #expect(await changes.value > 60, "the folder was busy")
        }
    }

    /// An agent renames, deletes or writes anew the very folder the user is looking at. The pane says "no longer exists" for a moment, then its
    /// files are back — and that new list took the keyboard from whoever was typing an address: the rest of it selected files.
    @Test("the folder itself is renamed, deleted or replaced while the user types an address: every letter arrives", arguments: ["Icons", "List", "Columns", "Gallery"])
    func theFolderGoesBehindTheUser(view: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            if view != "List" { try await app.chooseView(view) }
            func address(_ text: String) async throws {
                try await app.key("cmd+l")
                try await app.waitUntil("the address bar is a field") { $0.feature("pathbar")["editing"].bool == true }
                try await app.type(text)
            }
            for (number, change) in ["renamed", "away for a moment", "deleted", "deleted with the one around it"].enumerated() {
                let around = "Projects/work-\(number)", folder = around + "/build", what = "\(view), \(change)"
                try home.mkdir(folder)
                for file in 1...5 { try home.write("\(folder)/part-\(file).txt", "part") }
                try await address(home.path(folder))
                try await app.key("return")
                try await app.waitUntil("\(what): in the folder") { $0.pane.path == home.path(folder) && $0.pane.visibleNames.count == 5 }
                let target = home.path("Documents"), half = target.index(target.startIndex, offsetBy: target.count / 2)
                try await address(String(target[..<half]))
                let lands: String
                switch change {
                case "renamed": try home.rename(folder, to: around + "/build-2"); lands = around + "/build-2"
                case "deleted": try home.remove(folder); lands = around
                case "deleted with the one around it": try home.remove(around); lands = "Projects"
                default:
                    try home.rename(folder, to: around + "/elsewhere")
                    try await Task.sleep(for: .milliseconds(250))
                    try home.rename(around + "/elsewhere", to: folder)
                    lands = folder
                }
                try await app.waitUntil("\(what): the pane is where it belongs") {
                    $0.pane.path == home.path(lands) && $0.feature("access")["screens"].array.isEmpty && $0.pane.loadState == "loaded"
                }
                try await Task.sleep(for: .milliseconds(change == "away for a moment" ? 900 : 300))
                try await app.type(String(target[half...]))
                let state = try await app.state(light: true)
                #expect(state.feature("pathbar")["editing"].bool == true, "\(what): the address bar lost the keyboard: \(Self.describe(state.feature("split")))")
                try await app.key("return")
                try await app.waitUntil("\(what): the address, letter by letter") { $0.pane.path == target }
            }
        }
    }

    /// What an agent does all day to the folder the user is looking at. The column view's browser took the keyboard for the column it
    /// reloads whenever a file was selected in it: 12 changes, 12 times the terminal lost it.
    @Test("the selected file is written, renamed and deleted while the user is in the terminal or the address bar: the keyboard stays there", arguments: ["Icons", "List", "Columns", "Gallery"])
    func theFilesChangeBehindTheUser(view: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        func file(_ name: String) -> String { "Projects/app/\(name)" }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app, view: view)
            if view == "Columns" {
                // the files in the second column, as after going into a folder (the first one does not take the keyboard)
                try await Self.go(app, to: 1)
                try await app.key("cmd+up")
                try await app.waitUntil("the columns start at Projects") {
                    let pane = $0.focusedWindow?.activeTab?.panes.first
                    return pane?.path == home.path("Projects") && pane?.selectedNames == ["app"]
                }
            }
            var next = 1
            for (place, key) in [("the terminal", "cmd+opt+2"), ("the address bar", "cmd+l")] {
                for change in ["a new file beside it", "written again", "renamed", "deleted"] {
                    let name = "file-\(next).txt", what = "\(view), \(place), \(change)"
                    next += 1
                    try await Self.go(app, to: 1)
                    try await app.click(identifier: "entry:\(home.path(file(name)))")
                    try await app.waitUntil("\(name) is selected") { $0.focusedWindow?.activeTab?.panes.first?.selectedNames == [name] }
                    try await app.key(key)
                    try await app.waitUntil("the keyboard is in \(place)") { state in
                        let split = state.feature("split")
                        return place == "the terminal" ? split["keyboardPane"].int == 2 && split["active"].int == 2
                            : split["keyboardPane"].int == 0 && split["firstResponder"].string == "NSTextView"
                    }
                    let before = try await Self.split(app)
                    let shown = change == "deleted" ? "" : "new-\(name)", gone = change == "renamed" || change == "deleted" ? name : ""
                    switch change {
                    case "a new file beside it": try home.write(file(shown), "new")
                    case "written again": try home.write(file(name), "longer than it was before")
                    case "renamed": try home.rename(file(name), to: file(shown))
                    default: try home.remove(file(name))
                    }
                    if change == "written again" {
                        try await Task.sleep(for: .milliseconds(700))
                    } else {
                        try await app.waitUntil("\(what): the pane shows it") { state in
                            let names = state.focusedWindow?.activeTab?.panes.first?.visibleNames ?? []
                            return (shown.isEmpty || names.contains(shown)) && !names.contains(gone)
                        }
                        try await Task.sleep(for: .milliseconds(300))
                    }
                    let after = try await Self.split(app)
                    #expect(
                        after["keyboardMoves"].int == before["keyboardMoves"].int && after["active"].int == before["active"].int,
                        "\(what): \(Self.describe(before)) → \(Self.describe(after))")
                    if place == "the address bar" {
                        #expect(try await app.state(light: true).feature("pathbar")["editing"].bool == true, "\(what): the address bar lost what was typed")
                        try await app.key("escape")
                    }
                }
            }
        }
    }

    /// Finder's way: the sheet says why, and the name is there again with what was typed, wherever the user had clicked.
    @Test("a name that is taken, kept by a click into the terminal: after the sheet it can be put right at once", arguments: ["List", "Columns"])
    func aTakenNameComesBack(view: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app, view: view)
            try await Self.go(app, to: 1)
            let file = home.path("Projects/app/file-1.txt")
            try await app.click(identifier: "entry:\(file)")
            try await app.waitUntil("file-1.txt is selected") { $0.focusedWindow?.activeTab?.panes.first?.selectedNames == ["file-1.txt"] }
            try await app.key("return")
            try await app.waitUntil("the name is being edited") { $0.feature("fileops")["rename"]["path"].string == file }
            try await app.type("file-2")
            let terminal = try await Self.visibleArea(app, 2)
            try await app.click(x: terminal.midX, y: terminal.midY)
            try await app.waitUntil("the sheet says that the name is taken") { !$0.feature("fileops")["alert"].isNull }
            try await app.command("fileops.alert.button-1")
            try await app.waitUntil("the name is there again") {
                $0.feature("fileops")["rename"]["text"].string == "file-2.txt" && $0.feature("fileops")["alert"].isNull
            }
            let (yes, split) = try await Self.holds(app, pane: 1)
            #expect(yes, "the name has the keyboard: \(Self.describe(split))")
            try await app.type("other")
            try await app.key("return")
            try await app.waitUntil("the file has the new name") {
                $0.focusedWindow?.activeTab?.panes.first?.visibleNames.contains("other.txt") == true
            }
            // the refused text is used up: the next time the field starts from the name
            try await app.key("return")
            try await app.waitUntil("the new name is being edited") { $0.feature("fileops")["rename"]["text"].string == "other.txt" }
            try await app.key("escape")
        }
    }

    @Test("a search whose hits go one after the other: the terminal that is typed in keeps the keyboard")
    func busySearch() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        for i in 10..<60 { try home.write("Projects/app/deep/file-\(i).txt", "x") }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app, view: "List")
            try await Self.go(app, to: 1)
            try await app.command("search.focus")
            try await app.waitUntil("the field has the keyboard") { $0.feature("search")["fieldHasKeyboard"].bool == true }
            try await app.type("file")
            try await app.waitUntil("results") { ($0.feature("search")["count"].int ?? 0) >= 59 }
            try await app.click(identifier: "entry:\(home.path("Projects/app/file-3.txt"))")
            try await app.waitUntil("a hit is selected") { $0.pane.selectedNames == ["file-3.txt"] }
            try await Self.go(app, to: 2)
            let before = try await Self.split(app)["keyboardMoves"].int ?? 0
            for i in 10..<40 {
                try home.remove("Projects/app/deep/file-\(i).txt")
                if i == 25 { try home.remove("Projects/app/file-3.txt") }  // …the selected one among them
                try await Task.sleep(for: .milliseconds(100))
            }
            try await app.waitUntil("the hits that are gone left the list") { ($0.focusedWindow?.activeTab?.panes.first?.visibleNames.count ?? 99) <= 28 }
            let after = try await Self.split(app)
            #expect(after["active"].int == 2 && after["keyboardPane"].int == 2, "the results took over by themselves: \(Self.describe(after))")
            #expect(after["keyboardMoves"].int == before, "the keyboard went away \((after["keyboardMoves"].int ?? 0) - before) times")
        }
    }

    @Test("a program that prints all the time: the files that are being used keep the keyboard, and every press still counts")
    func noisyTerminal() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app, view: "Icons")
            try await TerminalPaneE2ETests.run(app, "zsh ../noise.zsh")
            try await TerminalPaneE2ETests.waitForText(app, "......")
            let files = try await Self.visibleArea(app, 1), terminal = try await Self.visibleArea(app, 2)
            try await Self.go(app, to: 1)
            let before = try await Self.split(app)["keyboardMoves"].int ?? 0
            for _ in 0..<12 {
                try await Task.sleep(for: .milliseconds(200))
                let now = try await Self.split(app)
                #expect(now["active"].int == 1 && now["keyboardPane"].int == 1, "the terminal took over by itself: \(Self.describe(now))")
            }
            #expect(try await Self.split(app)["keyboardMoves"].int == before)
            var missed: [String] = []
            for round in 0..<8 {
                for (pane, x, y) in [(2, terminal.midX, terminal.minY + 60 + Double(round) * 40), (1, files.minX + 60 + Double(round) * 40, files.maxY - 40)] {
                    try await app.click(x: x, y: y)
                    let (yes, split) = try await Self.holds(app, pane: pane)
                    if !yes { missed.append("round \(round), pane \(pane): \(Self.describe(split))") }
                }
            }
            Self.report("a program that prints", 16, missed)
            // its program is asked about on the way out: end it as a user would
            try await Self.go(app, to: 2)
            try await app.key("ctrl+c")
            try await TerminalPaneE2ETests.waitForPrompt(app, "app")
        }
    }

    /// Claude Code, vim, htop ask the terminal for the mouse: every press goes on to the program. It still makes the terminal the active part.
    @Test("a program that takes the mouse: a press in it makes the terminal the active part, and the keys that follow are the program's", arguments: ["1000", "1002", "1003", "1049;1003"])
    func aProgramThatTakesTheMouse(tracking: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        // the kind of tracking, reports as Claude Code asks for them (1006), keys one by one; 1049 = a screen of its own
        try home.write(
            "Projects/mouse.zsh",
            """
            printf '\\e[?%sh\\e[?1006h' $1
            stty raw -echo
            print -n 'ready '
            while read -k 1 c; do [[ $c == q ]] && break; [[ $c == x ]] && print -n X; done
            stty sane
            printf '\\e[?1000l\\e[?1002l\\e[?1003l\\e[?1006l\\e[?1049l\\nended\\n'

            """)
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app, view: "List")
            try await TerminalPaneE2ETests.run(app, "zsh ../mouse.zsh '\(tracking)'")
            try await TerminalPaneE2ETests.waitForText(app, "ready ")
            let files = try await Self.visibleArea(app, 1), terminal = try await Self.visibleArea(app, 2)
            var missed: [String] = []
            for round in 0..<6 {
                let across = Double(round % 3) / 2, down = Double(round / 3)
                let there = Point(x: files.midX, y: files.maxY - 30 - Double(round) * 9)
                let here = Point(x: terminal.minX + 10 + (terminal.width - 20) * across, y: terminal.minY + 60 + (terminal.height - 100) * down)
                for (pane, point) in [(1, there), (2, here)] {
                    try await app.click(x: point.x, y: point.y)
                    let (yes, split) = try await Self.holds(app, pane: pane)
                    if !yes { missed.append("round \(round), pane \(pane): \(Self.describe(split))") }
                }
                try await app.type("x")
            }
            Self.report("a program that takes the mouse (\(tracking))", 12, missed)
            try await TerminalPaneE2ETests.waitForText(app, "XXXXXX")
            try await app.type("q")
            try await TerminalPaneE2ETests.waitForPrompt(app, "app")
        }
    }

    // MARK: a click that only means "here"

    @Test("back to the files with a click on the name of the file that is still selected: it does not start a rename")
    func activatingClickIsNoRename() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            let row = "entry:\(home.path("Projects/app/file-3.txt"))"
            try await app.click(identifier: row)
            try await app.waitUntil("selected") { $0.pane.selectedNames == ["file-3.txt"] }
            try await Self.openTerminal(app, view: "List")
            func name() async throws -> CGRect {
                try #require(try await app.elements().subtree(of: row).first { $0.role == "AXStaticText" && $0.text == "file-3.txt" }).frame
            }
            var spot = try await name()
            try await app.click(x: spot.minX + 10, y: spot.midY)
            #expect(try await Self.holds(app, pane: 1).yes)
            for _ in 0..<14 {
                try await Task.sleep(for: .milliseconds(100))
                #expect(try await app.state(light: true).feature("fileops")["rename"].isNull, "the click that came back to the files renames")
            }
            // the next one does (Finder's slow click), as before
            spot = try await name()
            try await app.click(x: spot.minX + 10, y: spot.midY)
            try await app.waitUntil(timeout: 4, "the name is being edited") {
                $0.feature("fileops")["rename"]["path"].string == home.path("Projects/app/file-3.txt")
            }
            // and a press on the strip of the same pane leaves the name alone, one on the terminal keeps it
            try await app.key("cmd+a")
            try await app.type("other.txt")
            let terminal = try await Self.visibleArea(app, 2)
            try await app.click(x: terminal.midX, y: terminal.midY)
            #expect(try await Self.holds(app, pane: 2).yes)
            try await app.waitUntil("the new name is kept") { state in
                state.feature("fileops")["rename"].isNull && FileManager.default.fileExists(atPath: home.path("Projects/app/other.txt"))
            }
        }
    }

    @Test("a click on the name of the selected file, then on to the terminal with a key: the name does not open and take the keyboard back")
    func aSlowClickThatWasLeft() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app, view: "List")
            let file = home.path("Projects/app/file-3.txt")
            func clickTheName() async throws {
                let name = try #require(try await app.elements().subtree(of: "entry:\(file)").first { $0.role == "AXStaticText" && $0.text == "file-3.txt" })
                try await app.click(x: name.frame.minX + 10, y: name.frame.midY)
            }
            try await Self.go(app, to: 1)
            try await clickTheName()
            try await app.waitUntil("the file is selected") { $0.pane.selectedNames == ["file-3.txt"] }
            for leave in ["cmd+opt+2", "ctrl+`", "tab"] {
                try await Self.go(app, to: 1)
                try await clickTheName()  // the name of the one selected file, with the keyboard in the files: the slow click
                try await app.key(leave)
                let (yes, split) = try await Self.holds(app, pane: 2)
                #expect(yes, "\(leave) goes to the terminal: \(Self.describe(split))")
                for _ in 0..<15 {
                    try await Task.sleep(for: .milliseconds(100))
                    let state = try await app.state(light: true), now = state.feature("split")
                    #expect(state.feature("fileops")["rename"].isNull, "after \(leave) the name opened: \(Self.describe(now))")
                    guard now["active"].int == 2, now["keyboardPane"].int == 2 else {
                        Issue.record("after \(leave) the keyboard went back: \(Self.describe(now))")
                        break
                    }
                }
            }
            // …but who stays gets the name to edit
            try await Self.go(app, to: 1)
            try await clickTheName()
            try await app.waitUntil("the name is being edited") { $0.feature("fileops")["rename"]["path"].string == file }
            try await app.key("escape")
        }
    }

    @Test("two windows: a press in the other one's files or terminal makes that window and that part the active ones", arguments: [[1, 2], [2, 1]])
    func otherWindow(panes: [Int]) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            try await app.setFrame(CGRect(x: 40, y: 300, width: 900, height: 600))
            try await Self.openTerminal(app, view: "Icons")
            try await app.key("cmd+n")
            try await app.waitUntil("two windows") { $0.windows.count == 2 }
            try await app.setFrame(CGRect(x: 960, y: 300, width: 900, height: 600))
            try await app.waitUntil("the new one is in front") { $0.focusedWindow?.activeTab?.panes.count == 1 }
            try await Self.openTerminal(app, view: "Icons")
            // Each window is pressed once: AppKit never takes the key state from a window of an app that is not the active one, as an e2e
            // app never is, so a second press in the first window changes nothing that AppKit would tell us of.
            for (round, pane) in panes.enumerated() {
                let state = try await app.state(light: true)
                let other = try #require(state.windows.firstIndex { !$0.isFocused })
                let area = try await Self.visibleArea(app, pane)  // both windows are the same size and split alike
                try await app.click(x: area.midX, y: area.maxY - 40, window: other)
                try await app.waitUntil("round \(round): the other window is the focused one") { $0.windows.indices.contains(other) && $0.windows[other].isFocused }
                let (yes, split) = try await Self.holds(app, pane: pane)
                #expect(yes, "round \(round), pane \(pane) of the other window: \(Self.describe(split))")
            }
        }
    }

    // MARK: the active part listens to the keys

    @Test("after a press on the empty room of the files the arrow keys pick a file, in every view", arguments: ["Icons", "List", "Columns", "Gallery"])
    func keysAfterAPress(view: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: Self.env) { app in
            try await Self.openTerminal(app, view: view)
            let area = try await Self.visibleArea(app, 1)
            for (key, last) in [("down", false), ("right", false), ("up", true)] {
                // the gallery is a row (↑ and ↓ have nowhere to go) and always shows a file; a list and columns have no "right" here; in
                // columns the first key opens the folder it picks, and an empty press beside it is that folder's column from then on
                if view == "Gallery" ? key != "right" : view != "Icons" && key == "right" { continue }
                if view == "Columns" && key != "down" { continue }
                try await Self.go(app, to: 2)
                try await app.click(x: area.midX, y: area.maxY - 30)
                #expect(try await Self.holds(app, pane: 1).yes)
                if view != "Gallery" { try await app.waitUntil("nothing is selected") { $0.focusedWindow?.activeTab?.panes.first?.selection.isEmpty == true } }
                try await app.key(key)
                do {
                    try await app.waitUntil("a file is selected") { state in
                        guard let pane = state.focusedWindow?.activeTab?.panes.first, pane.selectedNames.count == 1 else { return false }
                        return view == "Gallery" || pane.selectedNames.first == (last ? pane.visibleNames.last : pane.visibleNames.first)
                    }
                } catch {
                    let state = try await app.state()
                    Issue.record("\(view), \(key): selected \(state.focusedWindow?.activeTab?.panes.first?.selectedNames ?? []) — \(Self.describe(state.feature("split")))")
                }
            }
        }
    }
}
