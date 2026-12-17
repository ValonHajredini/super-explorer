import CoreGraphics
import E2EKit
import Foundation
import Testing

/// TM2 — The terminal and the files follow each other, several terminals, and a busy one asks before it closes. Real shells
/// (zsh, and bash once) started in a fixture home whose startup files set a prompt with no user or host name.
@Suite("TM2 · Terminal follows folder", .serialized)
struct TerminalFollowE2ETests {
    typealias T = TerminalPaneE2ETests

    /// `npm run dev` is what the user types; what runs is a `sleep` (bounded, in case a test fails before it is ended).
    static let zshrc = T.zshrc + "\nnpm() { echo '  ready in 312 ms'; sleep 90 }\n"

    static func makeHome() throws -> Fixture {
        try Fixture.makeHome([
            ".zshenv": .file("export FIXTURE_ZSHENV=ran\n"),
            ".zshrc": .file(zshrc),
            ".bash_profile": .file("PS1='se \\W % '\nexport FIXTURE_PROFILE=ran\n"),
            "Projects/app/README.md": "# app",
            "Projects/app/Sources/main.swift": "print(1)",
            "Projects/app/it's $(touch pwned); `x`/inside.txt": "odd",
            "Documents/notes.txt": "notes",
        ])
    }

    static let env = T.env

    // MARK: helpers

    static func pane(_ app: SuperExplorerApp, _ number: Int) async throws -> PaneSnapshot {
        try #require(try await app.state().focusedWindow?.activeTab?.panes[number - 1])
    }

    static func waitForPane(_ app: SuperExplorerApp, _ number: Int, at path: String, _ what: String) async throws {
        try await app.waitUntil(what) {
            guard let panes = $0.focusedWindow?.activeTab?.panes, panes.count >= number else { return false }
            return panes[number - 1].path == path
        }
    }

    /// The only terminal is at a prompt in `folder`.
    static func waitForShell(_ app: SuperExplorerApp, in folder: String, _ what: String) async throws {
        try await T.wait(app, what) { $0["folder"].string == folder && $0["atPrompt"].bool == true }
    }

    static func question(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("terminal")["question"] }

    static func waitForQuestion(_ app: SuperExplorerApp, _ message: String) async throws {
        do {
            try await app.waitUntil("asked: \(message)") {
                $0.feature("terminal")["question"]["message"].string?.contains(message) == true
            }
        } catch {
            Issue.record("the question is \(try await question(app)); terminals \(try await T.terminals(app))")
            throw error
        }
    }

    static func waitForNoQuestion(_ app: SuperExplorerApp) async throws {
        try await app.waitUntil("no question") { $0.feature("terminal")["question"]["message"].string == nil }
    }

    /// Run `npm run dev` in the terminal that has the keyboard and wait until it runs.
    static func startDevServer(_ app: SuperExplorerApp) async throws {
        try await T.run(app, "npm run dev")
        try await app.waitUntil("the dev server runs") {
            $0.feature("terminal")["terminals"].array.contains { $0["focused"].bool == true && $0["busy"].string == "npm run dev" }
        }
    }

    static func focused(_ app: SuperExplorerApp) async throws -> JSONValue {
        try #require(try await T.terminals(app).first { $0["focused"].bool == true })
    }

    static func openAndEnter(_ app: SuperExplorerApp, _ folder: String) async throws {
        try await app.doubleClick(identifier: "entry:\(folder)")
    }

    // MARK: following

    @Test("cd in the terminal moves the file pane and the file pane moves the shell; typed text and a running command are left alone")
    func followBothWays() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        let sources = home.path("Projects/app/Sources")
        let odd = home.path("Projects/app/it's $(touch pwned); `x`")
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, userData: userData.path, env: Self.env) { app in
            try await app.setFrame(CGRect(x: 80, y: 80, width: 1180, height: 640))
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "app")
            try await Self.waitForShell(app, in: project, "at the first prompt")
            #expect(try await T.terminal(app)["follows"].string == Self.pane(app, 1).id)
            #expect(try await app.element(identifier: "terminal.follow:2") != nil)
            // the user's own startup files ran underneath the hooks, and nothing of ours is left in the environment
            try await T.run(app, "echo $FIXTURE_ZSHENV-${ZDOTDIR-own}-${SUPEREXPLORER_SECRET-none}-${HISTFILE:t}")
            try await T.waitForText(app, "ran-own-none-.zsh_history")

            // cd in the terminal moves the file pane
            try await T.run(app, "cd Sources")
            try await Self.waitForPane(app, 1, at: sources, "the file pane follows the shell")
            try await Self.waitForShell(app, in: sources, "the shell is in Sources")
            #expect(try await app.state().feature("split")["active"].int == 2, "the terminal keeps the keyboard")

            // …and the file pane moves the shell: Back, then a double-click into a folder with a hostile name
            try await app.key("ctrl+`")
            try await app.key("cmd+[")
            try await Self.waitForPane(app, 1, at: project, "Back")
            try await Self.waitForShell(app, in: project, "the shell went back")
            try await T.waitForText(app, "cd -- '")
            try await Self.openAndEnter(app, odd)
            try await Self.waitForPane(app, 1, at: odd, "into the odd folder")
            try await Self.waitForShell(app, in: odd, "the shell went there, literally")
            #expect(!FileManager.default.fileExists(atPath: project + "/pwned"))
            #expect(!FileManager.default.fileExists(atPath: odd + "/pwned"))

            // the sidebar with the keyboard in the terminal: the file pane it follows goes, and the shell with it
            try await app.key("ctrl+`")
            try await T.wait(app, "in the terminal") { $0["focused"].bool == true }
            try await app.click(identifier: "sidebar:\(home.path("Documents"))")
            try await Self.waitForPane(app, 1, at: home.path("Documents"), "the file pane is in Documents")
            try await Self.waitForShell(app, in: home.path("Documents"), "and the shell")

            // something typed and not sent stays as it is: nothing is typed into it
            try await app.click(identifier: "terminal.screen")
            try await app.key("cmd+k")
            try await app.type("echo half-")
            try await app.key("cmd+shift+h")
            try await Self.waitForPane(app, 1, at: home.path, "the pane moves")
            try await Task.sleep(for: .milliseconds(600))
            #expect(try await T.terminal(app)["folder"].string == home.path("Documents"))
            try await app.click(identifier: "terminal.screen")
            try await app.type("done")
            try await app.key("return")
            try await T.waitForText(app, "\nhalf-done")
            try await Self.waitForShell(app, in: home.path("Documents"), "the move is not made up for later")

            // a running command is left alone too
            try await Self.startDevServer(app)
            try await app.click(identifier: "sidebar:\(home.path("Documents"))")
            try await Self.waitForPane(app, 1, at: home.path("Documents"), "the pane moves while the server runs")
            try await app.key("cmd+shift+h")
            try await Self.waitForPane(app, 1, at: home.path, "and again")
            try await app.click(identifier: "terminal.screen")
            try await app.key("ctrl+c")
            try await Self.waitForShell(app, in: home.path("Documents"), "the shell stayed")
            #expect(try await T.terminal(app)["text"].string?.contains("5733") == false, "nothing was typed into the program")

            // "Follow folder" off: neither side moves the other
            try await app.click(identifier: "terminal.follow:2")
            try await app.waitUntil("off") { $0.feature("terminal")["follow"].bool == false }
            try await app.click(identifier: "terminal.screen")
            try await T.run(app, "cd \(sources)")
            try await Self.waitForShell(app, in: sources, "the shell moved")
            #expect(try await Self.pane(app, 1).path == home.path)
            try await app.click(identifier: "sidebar:\(home.path("Documents"))")
            try await Self.waitForPane(app, 1, at: home.path("Documents"), "the pane moved")
            try await Task.sleep(for: .milliseconds(600))
            #expect(try await T.terminal(app)["folder"].string == sources)
            #expect(try await app.menu(["View", "Terminal Follows Folder"], perform: false).checked == false)

            // back on: the next move is followed
            #expect(try await app.menu(["View", "Terminal Follows Folder"]).performed)
            try await app.waitUntil("on") { $0.feature("terminal")["follow"].bool == true }
            #expect(try await T.terminal(app)["folder"].string == sources, "switching it on moves nothing")
            try await app.key("cmd+shift+h")
            try await Self.waitForShell(app, in: home.path, "followed again")

            // a zsh without its line editor gets nothing: the folder's name would wait on the line for the next Return
            try await app.click(identifier: "terminal.screen")
            try await T.run(app, "unsetopt zle")
            try await Self.waitForShell(app, in: home.path, "a prompt without the editor")
            try await app.click(identifier: "sidebar:\(home.path("Documents"))")
            try await Self.waitForPane(app, 1, at: home.path("Documents"), "the pane moves")
            try await Task.sleep(for: .milliseconds(600))
            try await app.click(identifier: "terminal.screen")
            try await T.run(app, "echo still-$((40+2))")
            try await T.waitForText(app, "\nstill-42")
            #expect(try await T.terminal(app)["text"].string?.contains("5733") == false)
        }
        let saved = try String(contentsOf: userData.appendingPathComponent("settings/terminal.json"), encoding: .utf8)
        #expect(saved.contains("true"))
    }

    @Test("bash follows too: the file pane's folder is typed at its prompt, never into a half-typed line")
    func bashFollows() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: ["SHELL": "/bin/bash"]) { app in
            try await app.key("ctrl+`")
            try await T.wait(app, "bash at its prompt") { $0["atPrompt"].bool == true && $0["focused"].bool == true }
            try await T.run(app, "echo $FIXTURE_PROFILE-${SUPEREXPLORER_SECRET-none}")
            try await T.waitForText(app, "ran-none")
            try await T.run(app, "cd Sources")
            try await Self.waitForPane(app, 1, at: home.path("Projects/app/Sources"), "the file pane follows bash")
            try await Self.waitForShell(app, in: home.path("Projects/app/Sources"), "at the prompt")

            let odd = home.path("Projects/app/it's $(touch pwned); `x`")
            try await app.click(identifier: "sidebar:\(home.path("Documents"))")
            try await Self.waitForShell(app, in: home.path("Documents"), "bash follows the pane")
            try await app.key("cmd+shift+h")
            try await Self.waitForShell(app, in: home.path, "and again")
            try await app.key("cmd+[")
            try await Self.waitForShell(app, in: home.path("Documents"), "Back")
            try await app.key("cmd+[")
            try await Self.waitForShell(app, in: home.path("Projects/app/Sources"), "Back again")
            try await app.key("cmd+up")
            try await Self.waitForShell(app, in: project, "Up")
            try await Self.openAndEnter(app, odd)
            try await Self.waitForShell(app, in: odd, "into the odd folder")
            #expect(!FileManager.default.fileExists(atPath: project + "/pwned"))

            try await app.click(identifier: "terminal.screen")
            try await app.type("echo half-")
            try await app.click(identifier: "sidebar:\(home.path("Documents"))")
            try await Self.waitForPane(app, 1, at: home.path("Documents"), "the pane moves")
            try await app.click(identifier: "terminal.screen")
            try await app.type("done")
            try await app.key("return")
            try await T.waitForText(app, "\nhalf-done")
            #expect(try await T.terminal(app)["folder"].string == odd)
        }
    }

    // MARK: several terminals

    @Test("Several terminals: each follows its own file pane and ⌃` goes between a pair")
    func severalTerminals() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            try await app.setFrame(CGRect(x: 80, y: 80, width: 1300, height: 760))
            try await app.key("ctrl+cmd+2")
            try await app.waitUntil("two panes") { $0.feature("split")["paneCount"].int == 2 }
            // ⌃` from pane 1: the terminal is a new pane (TM4: no file pane is ever replaced)
            try await app.key("opt+cmd+1")
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "app")
            #expect(try await app.state().feature("split")["paneCount"].int == 3)
            #expect(try await app.state().feature("split")["active"].int == 3)
            // and one more from pane 2: the tab grows to four, the two file panes stay
            try await app.key("opt+cmd+2")
            #expect(try await app.menu(["View", "Open Terminal in New Pane"]).performed)
            try await app.waitUntil("two shells") { $0.feature("terminal")["terminals"].array.count == 2 }
            try await T.wait(app, "both are up") { $0["atPrompt"].bool == true }
            try await app.waitUntil("the new one has the keyboard") { $0.feature("split")["active"].int == 4 }
            try await app.waitUntil("and a prompt") {
                $0.feature("terminal")["terminals"].array.contains { $0["focused"].bool == true && $0["atPrompt"].bool == true }
            }
            let (one, two) = (try await Self.pane(app, 1).id, try await Self.pane(app, 2).id)
            let pairs = try await T.terminals(app).map { [$0["pane"].string ?? "", $0["follows"].string ?? ""] }
            let three = try await Self.pane(app, 3).id
            let four = try await Self.pane(app, 4).id
            #expect(Set(pairs) == [[three, one], [four, two]])

            // cd in the second moves only its own file pane
            try await T.run(app, "cd Sources")
            try await Self.waitForPane(app, 2, at: home.path("Projects/app/Sources"), "pane 2 follows")
            #expect(try await Self.pane(app, 1).path == project)
            // ⌃` goes back to its pane, and from there to its terminal
            try await app.key("ctrl+`")
            try await app.waitUntil("pane 2") { $0.feature("split")["active"].int == 2 }
            try await app.key("ctrl+`")
            try await app.waitUntil("its terminal") { $0.feature("split")["active"].int == 4 }
            try await app.key("opt+cmd+1")
            try await app.key("ctrl+`")
            try await app.waitUntil("pane 1's terminal") { $0.feature("split")["active"].int == 3 }
            #expect(try await T.terminals(app).count == 2, "⌃` opens no third one")

            // one file pane fewer than terminals: the one left over follows nothing and says so
            try await app.click(identifier: "split.close:2")
            try await app.waitUntil("three panes") { $0.feature("split")["paneCount"].int == 3 }
            try await app.waitUntil("one follows nothing") {
                $0.feature("terminal")["terminals"].array.filter { $0["follows"].string == "" }.count == 1
            }
            #expect(try await app.element(identifier: "terminal.follow:3")?.enabled == false)
        }
    }

    // MARK: closing

    @Test("A busy terminal asks before its pane, a smaller split or its tab closes it; an idle one goes without a word")
    func closingPanesAndTabs() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            try await app.setFrame(CGRect(x: 80, y: 80, width: 1300, height: 760))
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "app")
            try await Self.startDevServer(app)
            let shell = try await T.terminal(app)["pid"].int ?? 0

            // ✕ asks; Esc keeps it running
            try await app.click(identifier: "split.close:2")
            try await Self.waitForQuestion(app, "“npm run dev” is still running in app.")
            #expect(try await Self.question(app)["title"].string == "Close the terminal?")
            #expect(try await Self.question(app)["buttons"].array.compactMap(\.string) == ["Close", "Cancel"])
            try await app.key("escape")
            try await Self.waitForNoQuestion(app)
            #expect(try await T.terminal(app)["busy"].string == "npm run dev" && T.alive(shell))

            // View ▸ Split ▸ Close Pane is no way around the question
            try await app.command("split.close-pane")
            try await Self.waitForQuestion(app, "npm run dev")
            try await app.key("escape")
            try await Self.waitForNoQuestion(app)
            #expect(try await T.terminal(app)["busy"].string == "npm run dev" && T.alive(shell))

            // the smaller split asks too; Cancel leaves the layout and the toolbar as they were
            try await app.key("ctrl+cmd+1")
            try await app.key("ctrl+`")
            try await app.waitUntil("the active pane is the files") { $0.feature("split")["active"].int == 1 }
            try await app.click(label: "Single Pane", role: "AXRadioButton")
            try await Self.waitForQuestion(app, "npm run dev")
            try await app.click(identifier: "terminal.close.cancel")
            try await Self.waitForNoQuestion(app)
            #expect(try await app.state().feature("split")["layout"].string == "right")
            let radios = try await app.elements().filter { $0.role == "AXRadioButton" && $0.label == "Split Right" }
            #expect(radios.first?.value == "1")

            // ⌘W asks for the tab; Return closes it
            try await app.key("cmd+t")
            try await app.waitUntil("a second tab") { $0.focusedWindow?.tabs.count == 2 }
            try await app.key("ctrl+shift+tab")
            try await app.waitUntil("back on the first") { $0.pane.path == project && $0.focusedWindow?.activeTab?.panes.count == 2 }
            try await app.key("cmd+w")
            try await Self.waitForQuestion(app, "npm run dev")
            #expect(try await app.state().focusedWindow?.tabs.count == 2, "nothing closed yet")
            try await app.key("return")
            try await app.waitUntil("the tab is closed") {
                $0.focusedWindow?.tabs.count == 1 && $0.feature("terminal")["terminals"].array.isEmpty
            }
            try await T.waitForExit(shell, "the shell of the closed tab")

            // an idle terminal closes without asking
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "app")
            try await app.click(identifier: "split.close:2")
            try await app.waitUntil("closed at once") { $0.feature("terminal")["terminals"].array.isEmpty }
            #expect(try await Self.question(app)["message"].string == nil)

            // a builtin runs in the shell itself (no program in the foreground) and asks all the same
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "app")
            try await Self.waitForShell(app, in: project, "at its prompt")
            try await T.run(app, "read answer")
            try await app.waitUntil("read waits") { $0.feature("terminal")["terminals"].array.first?["busy"].string == "read answer" }
            try await app.click(identifier: "split.close:2")
            try await Self.waitForQuestion(app, "“read answer” is still running in app.")
            try await app.key("escape")
            try await Self.waitForNoQuestion(app)
            try await app.click(identifier: "terminal.screen")
            try await app.key("return")
            try await Self.waitForShell(app, in: project, "read is done")
            // a shell that replaced itself never says "done" again, and is not busy for that
            try await T.run(app, "true && exec zsh")
            try await app.waitUntil("the new zsh is idle") {
                let terminal = $0.feature("terminal")["terminals"].array.first
                return terminal?["atPrompt"].bool == false && terminal?["busy"].string == ""
            }
            try await app.click(identifier: "split.close:2")
            try await app.waitUntil("closed at once") { $0.feature("terminal")["terminals"].array.isEmpty }

            // two busy terminals: one question, listing both; Close ends both
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "app")
            try await Self.startDevServer(app)
            #expect(try await app.menu(["View", "Open Terminal in New Pane"]).performed)
            try await app.waitUntil("the second at its prompt") {
                $0.feature("terminal")["terminals"].array.contains { $0["focused"].bool == true && $0["atPrompt"].bool == true }
            }
            try await T.run(app, "sleep 77")
            try await app.waitUntil("two busy") { $0.feature("terminal")["terminals"].array.filter { $0["busy"].string != "" }.count == 2 }
            let shells = try await T.terminals(app).compactMap { $0["pid"].int }
            try await app.key("opt+cmd+1")
            try await app.key("ctrl+cmd+1")
            try await Self.waitForQuestion(app, "2 terminals are still running commands.")
            let message = try await Self.question(app)["message"].string ?? ""
            #expect(message.contains("“npm run dev” in app") && message.contains("“sleep 77” in app"), "\(message)")
            try await app.click(identifier: "terminal.close.confirm")
            try await app.waitUntil("one pane, no terminal") {
                $0.feature("split")["layout"].string == "single" && $0.feature("terminal")["terminals"].array.isEmpty
            }
            for pid in shells { try await T.waitForExit(pid, "a shell") }
        }
    }

    @Test("Closing the window (the red button, ⇧⌘W) and quitting ask once; Cancel keeps every tab")
    func closingTheWindowAndQuitting() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        let env = Self.env.merging(["SE_E2E_CONFIRM_QUIT": "1"]) { a, _ in a }
        let app = try await SuperExplorerApp.launch(startPath: project, home: home.path, env: env)
        var shell = 0
        do {
            try await app.setFrame(CGRect(x: 80, y: 80, width: 1180, height: 640))
            // a busy terminal in the FIRST tab, an idle tab showing
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "app")
            try await Self.startDevServer(app)
            shell = try await T.terminal(app)["pid"].int ?? 0
            try await app.key("cmd+t")
            try await app.waitUntil("two tabs") { $0.focusedWindow?.tabs.count == 2 }

            // the red button: one question before the first tab goes; Cancel keeps both
            try await app.click(x: 16, y: 16)
            try await Self.waitForQuestion(app, "“npm run dev” is still running in app.")
            try await app.key("escape")
            try await Self.waitForNoQuestion(app)
            try await Task.sleep(for: .milliseconds(300))
            #expect(try await app.state().focusedWindow?.tabs.count == 2)

            // ⇧⌘W the same
            try await app.key("cmd+shift+w")
            try await Self.waitForQuestion(app, "npm run dev")
            try await app.key("escape")
            try await Self.waitForNoQuestion(app)
            #expect(try await app.state().focusedWindow?.tabs.count == 2)

            // ⌘Q asks; Cancel keeps the app and the command
            try await app.key("cmd+q")
            try await Self.waitForQuestion(app, "npm run dev")
            #expect(try await Self.question(app)["quit"].bool == true)
            try await app.key("escape")
            try await Self.waitForNoQuestion(app)
            #expect(try await app.state().focusedWindow?.tabs.count == 2 && T.alive(shell))

            // ⇧⌘W and Close: the whole window goes, the shell with it
            try await app.key("cmd+shift+w")
            try await Self.waitForQuestion(app, "npm run dev")
            try await app.key("return")
            try await app.waitUntil("no window") { $0.windows.isEmpty }
            try await T.waitForExit(shell, "the shell")

            // the red button and Close: a new window with a busy terminal and a second tab goes whole
            #expect(try await app.menu(["File", "New Window"]).performed)
            try await app.waitUntil("a window") { $0.windows.count == 1 }
            try await app.setFrame(CGRect(x: 80, y: 80, width: 1180, height: 640))
            try await app.key("ctrl+`")
            try await T.wait(app, "a shell at its prompt") { $0["atPrompt"].bool == true && $0["focused"].bool == true }
            try await Self.startDevServer(app)
            shell = try await T.terminal(app)["pid"].int ?? 0
            try await app.key("cmd+t")
            try await app.waitUntil("two tabs again") { $0.focusedWindow?.tabs.count == 2 }
            try await app.click(x: 16, y: 16)
            try await Self.waitForQuestion(app, "npm run dev")
            try await app.click(identifier: "terminal.close.confirm")
            try await app.waitUntil("the whole window is gone") { $0.windows.isEmpty }
            try await T.waitForExit(shell, "the shell")
        } catch {
            await app.quit()
            throw error
        }
        await app.quit()
    }

    @Test(
        "Quit while a command runs, then Close (or ⌘Q again): the app quits and the shell ends; the terminal is back after a relaunch",
        arguments: ["return", "cmd+q"])
    func quittingEndsTheShell(_ yes: String) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        let env = Self.env.merging(["SE_E2E_CONFIRM_QUIT": "1"]) { a, _ in a }
        let app = try await SuperExplorerApp.launch(startPath: project, home: home.path, userData: userData.path, env: env)
        var shell = 0
        do {
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "app")
            try await Self.startDevServer(app)
            shell = try await T.terminal(app)["pid"].int ?? 0
            try await app.key("cmd+q")
            try await Self.waitForQuestion(app, "npm run dev")
            // the app goes; a driver request after that cannot be answered
            try? await app.key(yes)
            try await T.waitForExit(shell, "the shell of the app that quit")
        } catch {
            await app.quit()
            throw error
        }
        await app.quit()

        // the pair comes back, still belonging together
        try await SuperExplorerApp.withApp(startPath: home.path, home: home.path, userData: userData.path, env: Self.env) { app in
            try await T.wait(app, "a fresh shell") { $0["atPrompt"].bool == true && $0["folder"].string == project }
            #expect(try await T.terminal(app)["follows"].string == Self.pane(app, 1).id)
            try await app.click(identifier: "sidebar:\(home.path("Documents"))")
        }
    }

    // MARK: screenshots

    @Test("screenshots", arguments: [E2EKit.Appearance.light, .dark])
    func screenshots(_ appearance: E2EKit.Appearance) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, appearance: appearance, env: Self.env) { app in
            try await app.setFrame(CGRect(x: 80, y: 80, width: 1180, height: 640))
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "app")
            try await T.run(app, "cd Sources")
            try await Self.waitForPane(app, 1, at: home.path("Projects/app/Sources"), "followed")
            try await Self.startDevServer(app)
            try await T.waitForText(app, "ready in 312 ms")
            if appearance == .light { try await SplitViewTests.shot(app, "TM2-terminal-follow") }
            try await app.click(identifier: "split.close:2")
            try await Self.waitForQuestion(app, "npm run dev")
            try await Task.sleep(for: .milliseconds(500))
            try await SplitViewTests.shot(app, appearance == .light ? "TM2-close-question" : "TM2-close-question-dark")
            try await app.key("return")
            try await app.waitUntil("closed") { $0.feature("terminal")["terminals"].array.isEmpty }
        }
    }
}
