import CoreGraphics
import Darwin
import E2EKit
import Foundation
import Testing

/// TM5 — Save a window's panes and terminals as a setup, see it as a chip in the footer of every window, bring it back with a click, and
/// see which setups are busy. Every test launches the real `dist/Super Explorer.app` with a fixture home (`.zshrc` with a prompt that names
/// no user or host), `SHELL=/bin/zsh`, and reads `state.features.terminalSetups` (+ `terminal`). Real login shells run; the sheets are driven
/// through the window like any user's.
@Suite("TM5 · Saved terminal setups", .serialized)
struct TerminalSetupsE2ETests {
    typealias T = TerminalPaneE2ETests
    typealias S = TerminalSplitE2ETests

    static let env = T.env
    static let big = CGRect(x: 40, y: 40, width: 1500, height: 900)

    static func makeHome() throws -> Fixture {
        try Fixture.makeHome([
            ".zshrc": .file(T.zshrc + "\n"),
            "Projects/mybenpapi/README.md": "# mybenpapi",
            "Projects/mybenpapi/Sources/main.swift": "print(1)",
            "Projects/mybenpapi/Docs/guide.md": "guide",
            "Projects/other/notes.txt": "notes",
            "Documents/notes.txt": "notes",
        ])
    }

    // MARK: helpers

    static func setups(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("terminalSetups") }
    static func items(_ app: SuperExplorerApp) async throws -> [JSONValue] { try await setups(app)["items"].array }

    static func item(_ app: SuperExplorerApp, named name: String) async throws -> JSONValue {
        try await items(app).first { $0["name"].string == name } ?? .null
    }

    static func chipID(_ app: SuperExplorerApp, _ name: String) async throws -> String {
        try #require(try await item(app, named: name)["id"].string, "no setup named \(name)")
    }

    /// The shells of one tab (`tab` = index in the window `window`), in the order the driver lists them (pane by pane, reading order).
    static func shells(_ app: SuperExplorerApp, window: Int = 0, tab: Int = 0) async throws -> [JSONValue] {
        let state = try await app.state()
        let panes = Set(state.windows[window].tabs[tab].panes.map { $0.json["id"].string ?? "" })
        return state.feature("terminal")["terminals"].array.filter { panes.contains($0["paneID"].string ?? "") }
    }

    static func waitForShells(_ app: SuperExplorerApp, _ count: Int, window: Int = 0, tab: Int = 0, _ what: String? = nil) async throws {
        try await app.waitUntil(timeout: 25, what ?? "\(count) shells at their prompts in tab \(tab)") { state in
            let panes = Set(state.windows[window].tabs[tab].panes.map { $0.json["id"].string ?? "" })
            let all = state.feature("terminal")["terminals"].array.filter { panes.contains($0["paneID"].string ?? "") }
            return all.count == count && all.allSatisfy { $0["running"].bool == true && $0["text"].string?.contains(" %") == true }
        }
    }

    /// The owner's example: files on `mybenpapi` + a terminal pane split into three shells (two columns, the right one split again), the
    /// third in `Sources`. Leaves the third shell with the keyboard.
    static func arrange(_ app: SuperExplorerApp) async throws {
        try await app.setFrame(big)
        try await app.key("ctrl+`")
        try await app.waitUntil("split right with a terminal") { $0.feature("split")["layout"].string == "right" }
        try await T.waitForPrompt(app, "mybenpapi")
        try await S.splitPane(app, "ctrl+cmd+\\", expecting: 2)
        try await S.splitPane(app, "ctrl+cmd+-", expecting: 3)
        try await T.run(app, "cd Sources")
        try await app.waitUntil("the third shell is in Sources") { state in
            state.feature("terminal")["terminals"].array.contains { $0["folder"].string?.hasSuffix("/mybenpapi/Sources") == true && $0["focused"].bool == true }
        }
    }

    /// Click Save Setup, accept the suggested name (or type `name`), and wait for the chip.
    @discardableResult
    static func save(_ app: SuperExplorerApp, as name: String? = nil, window: Int? = nil) async throws -> String {
        try await app.click(identifier: "terminal-setup.save", window: window)
        let field = try await app.waitForSheetElement(timeout: 8, "the name field") { $0.identifier == "terminal-setup.sheet.name" }
        if let name {
            try await app.click(identifier: field.identifier, window: window)
            try await app.sheetKey("cmd+a", window: window)
            try await app.sheetType(name, window: window)
        }
        try await app.click(identifier: "terminal-setup.sheet.confirm", window: window)
        try await app.waitForNoSheet()
        let wanted = name ?? "mybenpapi"
        try await app.waitUntil("a chip named \(wanted)") { $0.feature("terminalSetups")["items"].array.contains { $0["name"].string == wanted } }
        return try await chipID(app, wanted)
    }

    /// Wait until some shell runs `command` and return it.
    @discardableResult
    static func waitForBusyShell(_ app: SuperExplorerApp, _ command: String) async throws -> JSONValue {
        try await app.waitUntil(timeout: 15, "a shell is busy with \(command)") { state in
            state.feature("terminal")["terminals"].array.contains { $0["busy"].string == command }
        }
        return try await app.state().feature("terminal")["terminals"].array.first { $0["busy"].string == command } ?? .null
    }

    static func question(_ app: SuperExplorerApp) async throws -> JSONValue { try await setups(app)["lastQuestion"] }

    // MARK: TM5.1 — save and reopen

    @Test("Save Setup: a button in the footer names the setup after the first folder; it becomes a chip in every window")
    func saveBecomesAChipInEveryWindow() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/mybenpapi")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            // no terminal, no button
            #expect(try await Self.setups(app)["saveButtonVisible"].bool == false)
            #expect(try await app.element(identifier: "terminal-setup.save") == nil)
            try await Self.arrange(app)
            try await app.waitUntil("the Save Setup button") { $0.feature("terminalSetups")["saveButtonVisible"].bool == true }
            let button = try #require(try await app.element(identifier: "terminal-setup.save"))
            #expect(button.label == "Save Setup")

            try await app.click(identifier: "terminal-setup.save")
            let field = try await app.waitForSheetElement(timeout: 8, "the name field") { $0.identifier == "terminal-setup.sheet.name" }
            #expect(field.text == "mybenpapi", "the first file pane's folder is the name")
            let question = try await Self.question(app)
            #expect(question["kind"].string == "save" && question["buttons"].array.compactMap(\.string) == ["Save", "Cancel"])
            try await app.click(identifier: "terminal-setup.sheet.cancel")
            try await app.waitForNoSheet()
            #expect(try await Self.items(app).isEmpty, "Cancel saves nothing")

            let id = try await Self.save(app)
            let item = try await Self.item(app, named: "mybenpapi")
            #expect(item["selected"].bool == true && item["panes"].int == 2 && item["terminals"].int == 1 && item["openIn"]["window"].int == 0)
            #expect(try await app.state().windows[0].tabs[0].json["setupID"].string == id, "the tab remembers its setup")
            #expect(try await Self.setups(app)["saveButtonVisible"].bool == false, "a tab that is a saved setup offers no Save Setup")
            let chip = try #require(try await app.waitForElement(timeout: 5, "the chip") { $0.identifier == "terminal-setup:\(id)" } as UIElement?)
            #expect(chip.label == "mybenpapi")

            // a second window shows the same chip, not pressed in
            try await app.key("cmd+n")
            try await app.waitUntil("a second window") { $0.windows.count == 2 }
            try await app.waitUntil("the chip in the second window") { state in
                state.feature("terminalSetups")["strip"]["chips"].array.contains { $0["id"].string == id }
            }
            let second = try await Self.item(app, named: "mybenpapi")
            #expect(second["selected"].bool == false, "this window's tab is not the setup")
            #expect(try await Self.setups(app)["strip"]["saveShown"].bool == false)
        }
    }

    @Test("View ▸ Terminal ▸ Save Setup… is there with no shortcut, and works only for a tab that has a terminal")
    func theMenuLine() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            let before = try await app.menu(["View", "Terminal", "Save Setup…"], perform: false)
            #expect(before.found && !before.enabled, "no terminal: nothing to save")
            try await app.setFrame(Self.big)
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "mybenpapi")
            let after = try await app.menu(["View", "Terminal", "Save Setup…"], perform: false)
            #expect(after.found && after.enabled)
            #expect(after.title == "Save Setup…")
            let line = try await app.state().menu("View")?.items.first { $0.title == "Terminal" }
            #expect(line != nil)
            _ = try await app.menu(["View", "Terminal", "Save Setup…"])
            _ = try await app.waitForSheetElement(timeout: 8, "the name field") { $0.identifier == "terminal-setup.sheet.name" }
            #expect(try await Self.question(app)["kind"].string == "save")
            try await app.click(identifier: "terminal-setup.sheet.cancel")
            try await app.waitForNoSheet()
        }
    }

    @Test("A blank name cannot be saved; the name is cleaned; a second setup of one folder gets a number")
    func names() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            try await app.setFrame(Self.big)
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "mybenpapi")
            try await app.click(identifier: "terminal-setup.save")
            _ = try await app.waitForSheetElement(timeout: 8, "the name field") { $0.identifier == "terminal-setup.sheet.name" }
            try await app.key("cmd+a")
            try await app.key("delete")
            let confirm = try await app.waitForSheetElement(timeout: 5, "Save disabled with a blank name") { $0.identifier == "terminal-setup.sheet.confirm" && !$0.enabled }
            #expect(!confirm.enabled)
            try await app.sheetType("  my   bank  ")
            _ = try await app.waitForSheetElement(timeout: 5, "Save enabled") { $0.identifier == "terminal-setup.sheet.confirm" && $0.enabled }
            try await app.click(identifier: "terminal-setup.sheet.confirm")
            try await app.waitForNoSheet()
            try await app.waitUntil("saved as a cleaned name") { $0.feature("terminalSetups")["items"].array.first?["name"].string == "my bank" }
            // a second window with a terminal in the same folder: the suggestion is numbered
            try await app.key("cmd+n")
            try await app.waitUntil("a second window") { $0.windows.count == 2 }
            try await app.key("ctrl+`")
            try await app.waitUntil("a terminal in the second window") { $0.windows.last?.activeTab?.panes.count == 2 }
            try await app.click(identifier: "terminal-setup.save")
            let field = try await app.waitForSheetElement(timeout: 8, "the name field") { $0.identifier == "terminal-setup.sheet.name" }
            #expect(field.text == "mybenpapi", "the second window opens on the same folder; 'my bank' is not that name")
            try await app.click(identifier: "terminal-setup.sheet.cancel")
            try await app.waitForNoSheet()
        }
    }

    @Test("Open in New Tab brings back three shells in their folders in a tab of its own, and nothing is run")
    func openInNewTab() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/mybenpapi")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            try await Self.arrange(app)
            try await T.run(app, "echo ran-$((6*7))")
            try await app.waitUntil("ran-42 shows") { $0.feature("terminal")["terminals"].array.contains { $0["text"].string?.contains("ran-42") == true } }
            let id = try await Self.save(app)
            let original = Set(try await Self.shells(app).compactMap { $0["shellID"].string })

            // a chip of the tab you are in: only the keyboard goes to its terminal
            try await app.click(identifier: "entry:\(project)/Docs")
            try await app.waitUntil("the files have the keyboard") { $0.pane.viewMode != "terminal" }
            try await app.click(identifier: "terminal-setup:\(id)")
            try await app.waitUntil("the terminal has the keyboard again") { state in
                state.feature("terminal")["terminals"].array.contains { $0["focused"].bool == true }
            }
            #expect(try await app.state().tabCount == 1, "no tab was opened")
            #expect(try await app.state().feature("terminalSetups")["lastQuestion"]["kind"].string == "save", "and no question asked")

            // a window with a plain tab, so the first one can go
            try await app.key("cmd+n")
            try await app.waitUntil("a second window") { $0.windows.count == 2 }
            try await app.key("cmd+w", window: 0)
            try await app.waitUntil("the first window is gone") { $0.windows.count == 1 }
            try await app.waitUntil("the setup is open nowhere") { state in
                state.feature("terminalSetups")["items"].array.first?["openIn"].isNull == true
            }
            #expect(try await Self.item(app, named: "mybenpapi")["openCount"].int == 0)

            try await app.click(identifier: "terminal-setup:\(id)")
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.open-tab" }
            let question = try await Self.question(app)
            #expect(question["kind"].string == "open" && question["title"].string == "Open “mybenpapi”?")
            #expect(question["buttons"].array.compactMap(\.string) == ["Open in New Tab", "Open Here", "Cancel"])
            try await app.click(identifier: "terminal-setup.cancel")
            try await app.waitForNoSheet()
            #expect(try await app.state().tabCount == 1, "Cancel opens nothing")

            try await app.click(identifier: "terminal-setup:\(id)")
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.open-tab" }
            try await app.click(identifier: "terminal-setup.open-tab")
            try await app.waitForNoSheet()
            try await app.waitUntil("a second tab") { $0.windows.first?.tabs.count == 2 && $0.windows.first?.tabs.last?.isActive == true }
            try await Self.waitForShells(app, 3, window: 0, tab: 1)

            let state = try await app.state()
            let tab = try #require(state.windows[0].tabs.last)
            #expect(tab.json["setupID"].string == id && tab.json["layout"].string == "right" && tab.panes.count == 2)
            #expect(tab.panes[0].path == project, "the file pane is on its folder")
            let shells = try await Self.shells(app, tab: 1)
            #expect(shells.map { ($0["folder"].string ?? "").split(separator: "/").last.map(String.init) } == ["mybenpapi", "mybenpapi", "Sources"])
            #expect(Set(shells.compactMap { $0["shellID"].string }).isDisjoint(with: original), "every shell is new")
            #expect(shells.allSatisfy { ($0["busy"].string ?? "x") == "" }, "nothing is running")
            #expect(shells.allSatisfy { $0["text"].string?.contains("ran-42") == false && $0["text"].string?.contains("cd ") == false }, "nothing was typed or run")
            let pane = tab.panes.first { $0.json["id"].string == shells[0]["paneID"].string }
            #expect(pane != nil)
            let split = try #require(state.feature("terminal")["splits"].array.first { $0["pane"].string == shells[0]["paneID"].string })
            #expect(split["tree"]["axis"].string == "columns" && split["tree"]["second"]["axis"].string == "rows", "the split tree is the one saved")
            let item = try await Self.item(app, named: "mybenpapi")
            #expect(item["selected"].bool == true && item["openCount"].int == 1)
        }
    }

    @Test("Open Here turns this tab into the setup; a busy shell that would end asks first, and Cancel leaves everything as it was")
    func openHereAsksWhenBusy() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/mybenpapi")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            try await Self.arrange(app)
            let id = try await Self.save(app)
            // a second window with a terminal of its own that runs something; then the first window goes
            try await app.key("cmd+n")
            try await app.waitUntil("a second window") { $0.windows.count == 2 }
            try await app.key("ctrl+`")
            try await app.waitUntil("a terminal in the second window") { $0.windows.last?.activeTab?.panes.count == 2 }
            try await app.waitUntil("a shell at its prompt") { state in
                state.feature("terminal")["terminals"].array.contains { $0["focused"].bool == true && $0["text"].string?.contains(" %") == true }
            }
            try await T.run(app, "sleep 300")
            let busy = try await Self.waitForBusyShell(app, "sleep 300")
            let pid = busy["pid"].int ?? 0
            try await app.key("cmd+w", window: 0)
            try await app.waitUntil("the first window is gone") { $0.windows.count == 1 }

            try await app.click(identifier: "terminal-setup:\(id)")
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.open-here" }
            try await app.click(identifier: "terminal-setup.open-here")
            // the shell that would end is busy: the usual question, first
            try await app.waitUntil("the close question") { $0.feature("terminal")["question"]["title"].string == "Close the terminal?" }
            let asked = try await app.state().feature("terminal")["question"]
            #expect(asked["message"].string?.contains("sleep 300") == true)
            try await app.click(identifier: "terminal.close.cancel")
            try await app.waitUntil("no question") { $0.feature("terminal")["question"]["message"].string == nil }
            var tab = try #require(try await app.state().windows[0].activeTab)
            #expect(tab.json["setupID"].isNull && tab.panes.count == 2 && T.alive(pid), "Cancel changes nothing")

            try await app.click(identifier: "terminal-setup:\(id)")
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.open-here" }
            try await app.click(identifier: "terminal-setup.open-here")
            try await app.waitUntil("the close question") { $0.feature("terminal")["question"]["title"].string == "Close the terminal?" }
            try await app.click(identifier: "terminal.close.confirm")
            try await app.waitUntil("this tab is the setup") { $0.windows[0].activeTab?.json["setupID"].string == id }
            try await Self.waitForShells(app, 3)
            tab = try #require(try await app.state().windows[0].activeTab)
            #expect(try await app.state().tabCount == 1 && tab.panes[0].path == project)
            try await T.waitForExit(pid, "the busy shell that was replaced")
            #expect(try await Self.item(app, named: "mybenpapi")["selected"].bool == true)
        }
    }

    @Test("A tab that is not busy turns into the setup without a question")
    func openHereWithoutAQuestion() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/mybenpapi")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            try await Self.arrange(app)
            let id = try await Self.save(app)
            try await app.key("cmd+n")
            try await app.waitUntil("a second window") { $0.windows.count == 2 }
            try await app.key("cmd+w", window: 0)
            try await app.waitUntil("the first window is gone") { $0.windows.count == 1 }
            // the remaining window shows another folder, no terminal
            try await app.click(identifier: "terminal-setup:\(id)")
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.open-here" }
            try await app.click(identifier: "terminal-setup.open-here")
            try await app.waitForNoSheet()
            try await app.waitUntil("this tab is the setup") { $0.windows[0].activeTab?.json["setupID"].string == id }
            try await Self.waitForShells(app, 3)
            #expect(try await app.state().feature("terminal")["question"]["message"].string == nil)
            #expect(try await app.state().windows[0].activeTab?.panes.first?.path == project)
        }
    }
}
