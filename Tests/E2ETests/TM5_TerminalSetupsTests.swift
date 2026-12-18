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

    // MARK: seeded files

    /// Write `<userData>/settings/terminal-setups.json` with these names, each a file pane + a terminal on `folder`.
    static func seed(_ userData: URL, names: [String], folder: String) throws {
        let items: [[String: Any]] = names.enumerated().map { index, name in
            [
                "id": "seed-\(index)", "name": name,
                "tab": [
                    "layout": "right", "activePane": 1,
                    "panes": [["path": folder, "viewMode": "list"], ["path": folder, "viewMode": "terminal", "partner": 0]],
                ] as [String: Any],
            ]
        }
        let directory = userData.appendingPathComponent("settings", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: ["version": 1, "items": items]).write(to: directory.appendingPathComponent("terminal-setups.json"))
    }

    static func stripReport(_ app: SuperExplorerApp) async throws -> JSONValue { try await setups(app)["strip"] }

    // MARK: TM5.2 — live chips

    @Test("A chip spins while a shell of a tab that has the setup open is busy — in every window — and stops when it is done")
    func aBusyShellSpinsItsChip() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/mybenpapi")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            try await Self.arrange(app)
            let id = try await Self.save(app)
            #expect(try await Self.item(app, named: "mybenpapi")["busy"].bool == false)
            #expect(try await Self.stripReport(app)["chips"][0]["spinner"].bool == false)

            try await T.run(app, "sleep 60")
            try await Self.waitForBusyShell(app, "sleep 60")
            try await app.waitUntil("the setup is busy") { $0.feature("terminalSetups")["items"].array.first?["busy"].bool == true }
            try await app.waitUntil("the chip spins") { $0.feature("terminalSetups")["strip"]["chips"][0]["spinner"].bool == true }
            let chip = try #require(try await app.element(identifier: "terminal-setup:\(id)"))
            #expect(chip.label == "mybenpapi, running a command", "VoiceOver hears that it is busy")

            // another window shows the same chip spinning
            try await app.key("cmd+n")
            try await app.waitUntil("a second window") { $0.windows.count == 2 }
            try await app.waitUntil("the chip spins in the second window too") { state in
                state.focusedWindow?.index == 1 && state.feature("terminalSetups")["strip"]["chips"][0]["spinner"].bool == true
            }
            try await app.key("cmd+w")
            try await app.waitUntil("back in the first window") { $0.windows.count == 1 }

            // Ctrl-C ends it
            try await app.key("ctrl+c")
            try await app.waitUntil("the setup is idle again") { $0.feature("terminalSetups")["items"].array.first?["busy"].bool == false }
            try await app.waitUntil("the spinner is gone") { $0.feature("terminalSetups")["strip"]["chips"][0]["spinner"].bool == false }
            #expect(try await app.element(identifier: "terminal-setup:\(id)")?.label == "mybenpapi")
        }
    }

    @Test("A setup whose tab has no busy shell never spins, however much its shells print")
    func outputAloneIsNotBusy() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            try await Self.arrange(app)
            try await Self.save(app)
            try await T.run(app, "ls -G; echo done-$((6*7))")
            try await app.waitUntil("done-42 shows") { $0.feature("terminal")["terminals"].array.contains { $0["text"].string?.contains("done-42") == true } }
            #expect(try await Self.item(app, named: "mybenpapi")["busy"].bool == false)
        }
    }

    @Test("A chip of a setup open in another tab or window asks: Go to It selects that tab, Open in New Tab opens it again")
    func goToIt() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/mybenpapi")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            try await Self.arrange(app)
            let id = try await Self.save(app)
            // another tab shows in the first window, so the setup's tab is behind it
            try await app.key("cmd+t")
            try await app.waitUntil("a second tab showing") { $0.windows[0].tabs.count == 2 && $0.windows[0].tabs[1].isActive }
            // and a window of its own
            try await app.key("cmd+n")
            try await app.waitUntil("a second window") { $0.windows.count == 2 && $0.focusedWindow?.index == 1 }
            let location = try await Self.item(app, named: "mybenpapi")["openIn"]
            #expect(location["window"].int == 0 && location["tab"].int == 0)

            try await app.click(identifier: "terminal-setup:\(id)")
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.go-to" }
            let question = try await Self.question(app)
            #expect(question["kind"].string == "open-elsewhere" && question["title"].string == "“mybenpapi” is open in another tab.")
            #expect(question["buttons"].array.compactMap(\.string) == ["Go to It", "Open in New Tab", "Cancel"])
            try await app.click(identifier: "terminal-setup.cancel")
            try await app.waitForNoSheet()
            let afterCancel = try await app.state()
            #expect(afterCancel.windows[0].tabs[1].isActive && afterCancel.tabCount == 3, "Cancel does nothing")

            try await app.click(identifier: "terminal-setup:\(id)")
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.go-to" }
            try await app.click(identifier: "terminal-setup.go-to")
            try await app.waitForNoSheet()
            try await app.waitUntil("the setup's tab is showing in the first window") { state in
                state.focusedWindow?.index == 0 && state.windows[0].tabs[0].isActive && state.windows[0].tabs[0].json["setupID"].string == id
            }
            #expect(try await app.state().tabCount == 3)

            // from the plain tab of the first window: Open in New Tab makes the setup a second time
            try await app.click(identifier: "tab:1")
            try await app.waitUntil("the plain tab shows") { $0.windows[0].tabs[1].isActive }
            try await app.click(identifier: "terminal-setup:\(id)")
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.open-tab" }
            try await app.click(identifier: "terminal-setup.open-tab")
            try await app.waitForNoSheet()
            try await app.waitUntil("a fourth tab") { $0.tabCount == 4 }
            #expect(try await Self.item(app, named: "mybenpapi")["openCount"].int == 2)
        }
    }

    // MARK: TM5.1 — the chip's menu

    @Test("Right-click a chip: Rename…, Update with This Tab, Remove — Remove closes nothing that is open")
    func chipMenu() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/mybenpapi")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            try await Self.arrange(app)
            let id = try await Self.save(app)
            let chip = "terminal-setup:\(id)"
            #expect(try await app.contextMenu(identifier: chip) == ["Rename…", "Update with This Tab", "Remove"])

            // Rename…
            try await app.contextMenu(identifier: chip, pick: 0)
            let field = try await app.waitForSheetElement(timeout: 8, "the name field") { $0.identifier == "terminal-setup.sheet.name" }
            let renameQuestion = try await Self.question(app)
            #expect(field.text == "mybenpapi" && renameQuestion["kind"].string == "rename")
            try await app.key("cmd+a")
            try await app.sheetType("api server")
            try await app.click(identifier: "terminal-setup.sheet.confirm")
            try await app.waitForNoSheet()
            try await app.waitUntil("renamed") { $0.feature("terminalSetups")["items"].array.first?["name"].string == "api server" }
            #expect(try await app.element(identifier: chip)?.label == "api server")

            // Update with This Tab: close the third shell's split, the setup now has two
            #expect(try await Self.item(app, named: "api server")["shells"].int == 3)
            try await app.key("ctrl+cmd+w")
            try await Self.waitForShells(app, 2)
            try await app.contextMenu(identifier: chip, pick: 1)
            try await app.waitUntil("the setup holds two shells") { $0.feature("terminalSetups")["items"].array.first?["shells"].int == 2 }
            #expect(try await Self.items(app).count == 1, "updated, not added")

            // Remove: the chip goes, the tab and its shells stay, and the tab offers to save itself again
            try await app.contextMenu(identifier: chip, pick: 2)
            try await app.waitUntil("the chip is gone") { $0.feature("terminalSetups")["items"].array.isEmpty }
            #expect(try await app.element(identifier: chip) == nil)
            let remaining = try await Self.shells(app)
            #expect(remaining.count == 2 && remaining.allSatisfy { $0["running"].bool == true }, "nothing was closed")
            try await app.waitUntil("Save Setup is back") { $0.feature("terminalSetups")["saveButtonVisible"].bool == true }
        }
    }

    // MARK: files and relaunch

    @Test("Setups and the tab's setup id survive a relaunch; the tab comes back as the setup")
    func relaunch() async throws {
        let home = try Self.makeHome()
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { home.delete(); try? FileManager.default.removeItem(at: userData) }
        let project = home.path("Projects/mybenpapi")
        let first = try await SuperExplorerApp.launch(startPath: project, home: home.path, userData: userData.path, env: Self.env)
        var id = ""
        var pids: [Int] = []
        do {
            try await Self.arrange(first)
            id = try await Self.save(first, as: "my project")
            pids = try await Self.shells(first).compactMap { $0["pid"].int }
            try await N2_TabsAndWindowsTests.waitForSession(userData, "the setup id is saved") { file in
                let tab = N2_TabsAndWindowsTests.sessionWindows(file).first.flatMap { N2_TabsAndWindowsTests.sessionTabs($0).first }
                return tab?["setupID"] as? String == id
            }
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()
        for pid in pids { try await T.waitForExit(pid, "a shell of the app that quit") }
        let file = userData.appendingPathComponent("settings/terminal-setups.json")
        #expect(FileManager.default.fileExists(atPath: file.path))

        try await SuperExplorerApp.withApp(startPath: home.path, home: home.path, userData: userData.path, env: Self.env) { app in
            try await Self.waitForShells(app, 3)
            let item = try await Self.item(app, named: "my project")
            #expect(item["id"].string == id && item["selected"].bool == true && item["shells"].int == 3)
            #expect(try await app.state().windows[0].tabs[0].json["setupID"].string == id)
            #expect(try await Self.setups(app)["saveButtonVisible"].bool == false)
            #expect(try await app.element(identifier: "terminal-setup:\(id)")?.label == "my project")
        }
    }

    @Test("A damaged file reads as no setups; the app starts and a new setup replaces it")
    func damagedFile() async throws {
        let home = try Self.makeHome()
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { home.delete(); try? FileManager.default.removeItem(at: userData) }
        let directory = userData.appendingPathComponent("settings", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{ this is not json".utf8).write(to: directory.appendingPathComponent("terminal-setups.json"))
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, userData: userData.path, env: Self.env) { app in
            #expect(try await Self.items(app).isEmpty)
            try await app.setFrame(Self.big)
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "mybenpapi")
            try await Self.save(app)
            let text = try String(contentsOf: directory.appendingPathComponent("terminal-setups.json"), encoding: .utf8)
            #expect(text.contains("\"mybenpapi\""))
        }
    }

    @Test("A setup whose folders are gone opens at the nearest folder that exists")
    func vanishedFolders() async throws {
        let home = try Self.makeHome()
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { home.delete(); try? FileManager.default.removeItem(at: userData) }
        try Self.seed(userData, names: ["gone"], folder: home.path("Projects/other/deep/er"))
        try await SuperExplorerApp.withApp(startPath: home.path, home: home.path, userData: userData.path, env: Self.env) { app in
            try await app.setFrame(Self.big)
            try await app.click(identifier: "terminal-setup:seed-0")
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.open-tab" }
            try await app.click(identifier: "terminal-setup.open-tab")
            try await app.waitForNoSheet()
            try await app.waitUntil("the tab is open and its folders fell back") { state in
                guard let tab = state.windows.first?.tabs.last, tab.panes.count == 2 else { return false }
                return tab.panes[0].path == home.path("Projects/other")
            }
            try await Self.waitForShells(app, 1, tab: 1)
            #expect(try await Self.shells(app, tab: 1)[0]["folder"].string?.hasSuffix("Projects/other") == true)
        }
    }

    // MARK: the footer's room

    @Test("Many chips: they overflow into a » menu, the tab's own chip stays in sight, and the footer's other items keep their place")
    func overflow() async throws {
        let home = try Self.makeHome()
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { home.delete(); try? FileManager.default.removeItem(at: userData) }
        let names = (1...8).map { "Project number \($0)" }
        try Self.seed(userData, names: names, folder: home.path("Projects/mybenpapi"))
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, userData: userData.path, env: Self.env) { app in
            try await app.setFrame(CGRect(x: 40, y: 40, width: 1100, height: 800))
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "mybenpapi")
            try await app.key("ctrl+cmd+1")  // one pane: the status bar's left text is short
            try await app.key("ctrl+cmd+2")
            try await app.waitUntil("two panes") { $0.feature("split")["paneCount"].int == 2 }
            let id = try await Self.save(app, as: "this one")
            try await app.waitUntil("the strip is laid out") { $0.feature("terminalSetups")["strip"]["overflow"].array.count > 0 }
            let strip = try await Self.stripReport(app)
            let visible = strip["visible"].strings, overflow = strip["overflow"].strings
            #expect(visible.count + overflow.count == 9 && visible.contains(id), "the tab's own chip stays in sight")
            #expect(strip["chips"].array.first { $0["id"].string == id }?["pressed"].bool == true)
            #expect(try await app.element(identifier: "terminal-setup.overflow") != nil)
            // the » menu lists what is left out; choosing a line is clicking that chip
            let titles = try #require(try await app.contextMenu(identifier: "terminal-setup.overflow"))
            #expect(titles.count == overflow.count && titles.allSatisfy { names.contains($0) })
            try await app.contextMenu(identifier: "terminal-setup.overflow", pick: 0)
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.open-tab" }
            try await app.click(identifier: "terminal-setup.cancel")
            try await app.waitForNoSheet()

            // nothing the bar already had is pushed out or overlapped: with the files' pane active the left region says "3 items"
            let panes = try await app.state().windows[0].tabs[0].panes
            let files = try #require(panes.firstIndex { $0.json["viewMode"].string != "terminal" }, "the tab has a pane that lists files")
            #expect(try await app.command("split.pane-\(files + 1)"))
            _ = try await app.waitForElement(timeout: 5, "the item count") { $0.identifier == "status.item-count" }
            try await app.waitUntil("the strip is laid out beside it") { $0.feature("terminalSetups")["strip"]["visible"].array.count > 0 }
            let beside = try await Self.stripReport(app)
            let els = try await app.elements()
            let left = try #require(els.with(identifier: "status.left"))
            let shown = beside["visible"].strings.compactMap { v in beside["chips"].array.first { $0["id"].string == v } }
            let firstX = shown.map { $0["frame"]["x"].double ?? 0 }.min() ?? 0
            let lastX = shown.map { ($0["frame"]["x"].double ?? 0) + ($0["frame"]["width"].double ?? 0) }.max() ?? 0
            #expect(firstX >= left.frame.maxX - 1, "the strip starts after the left region (\(firstX) vs \(left.frame.maxX))")
            if let right = els.with(identifier: "status.right") {
                #expect(lastX <= right.frame.minX + 1, "and ends before the right region (\(lastX) vs \(right.frame.minX))")
            }
            #expect(els.with(identifier: "status.item-count") != nil, "the left items are still there")
        }
    }

    // MARK: screenshots

    @Test("screenshots", arguments: [E2EKit.Appearance.light, .dark])
    func screenshots(_ appearance: E2EKit.Appearance) async throws {
        let home = try Self.makeHome()
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { home.delete(); try? FileManager.default.removeItem(at: userData) }
        try Self.seed(userData, names: ["api", "docs"], folder: home.path("Projects/other"))
        try await SuperExplorerApp.withApp(
            startPath: home.path("Projects/mybenpapi"), home: home.path, userData: userData.path, appearance: appearance, env: Self.env
        ) { app in
            try await Self.arrange(app)
            try await Self.save(app)
            try await T.run(app, "sleep 60")
            try await Self.waitForBusyShell(app, "sleep 60")
            try await app.waitUntil("three chips, one spinning") { state in
                let chips = state.feature("terminalSetups")["strip"]["chips"].array
                return chips.count == 3 && chips.filter { $0["spinner"].bool == true }.count == 1
            }
            try await SplitViewTests.shot(app, appearance == .light ? "TM5-terminal-setups" : "TM5-terminal-setups-dark")
            // a click on a chip asks; Cancel leaves the spinning chip as it was
            try await app.click(identifier: "terminal-setup:seed-0")
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.open-tab" }
            try await app.click(identifier: "terminal-setup.cancel")
            try await app.waitForNoSheet()
            try await app.key("ctrl+c")
        }
    }
}
