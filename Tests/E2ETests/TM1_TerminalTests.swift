import CoreGraphics
import Darwin
import E2EKit
import Foundation
import Testing

/// TM1 — A terminal inside the window. Every test launches the real `dist/Super Explorer.app` with a fixture `SE_HOME` that is
/// also the shell's `HOME` (its `.zshrc` sets a prompt with no user or host name), `SHELL=/bin/zsh`, and reads the terminal from
/// `state.features.terminal`: a real login shell runs, keys go to it through the window, files are dropped through the drag seam.
@Suite("TM1 · Terminal pane", .serialized)
struct TerminalPaneE2ETests {
    static let zshrc = """
        PROMPT='%B%F{green}se%f%b %F{blue}%1~%f %# '
        unset RPROMPT
        export CLICOLOR=1
        unsetopt BEEP
        """

    static func makeHome() throws -> Fixture {
        try Fixture.makeHome([
            ".zshrc": .file(zshrc + "\n"),
            "Projects/app/README.md": "# app",
            "Projects/app/it's a file.txt": "one",
            "Projects/app/two words.txt": "two",
            "Projects/app/Sources/main.swift": "print(1)",
            "Documents/notes.txt": "notes",
        ])
    }

    static let env = ["SHELL": "/bin/zsh"]

    // MARK: helpers

    static func terminals(_ app: SuperExplorerApp) async throws -> [JSONValue] { try await app.state().feature("terminal")["terminals"].array }
    static func terminal(_ app: SuperExplorerApp) async throws -> JSONValue { try await terminals(app).first ?? .null }

    /// Wait until the only terminal satisfies `predicate`.
    static func wait(
        _ app: SuperExplorerApp, _ what: String, timeout: TimeInterval = 10, _ predicate: @Sendable (JSONValue) -> Bool
    ) async throws {
        do {
            try await app.waitUntil(timeout: timeout, what) { predicate($0.feature("terminal")["terminals"].array.first ?? .null) }
        } catch {
            let now = (try? await terminal(app)) ?? .null
            Issue.record("\(what): the terminal says \(now)")
            throw error
        }
    }

    static func waitForText(_ app: SuperExplorerApp, _ text: String) async throws {
        try await wait(app, "the terminal shows \(text)") { $0["text"].string?.contains(text) == true }
    }

    /// The shell is up and at its prompt, with the keyboard.
    static func waitForPrompt(_ app: SuperExplorerApp, _ folderName: String) async throws {
        try await wait(app, "a prompt in \(folderName), with the keyboard") {
            $0["running"].bool == true && $0["focused"].bool == true && $0["text"].string?.contains("se \(folderName) %") == true
        }
    }

    /// Type a command line and press Return.
    static func run(_ app: SuperExplorerApp, _ command: String) async throws {
        try await app.type(command)
        try await app.key("return")
    }

    static func alive(_ pid: Int) -> Bool { pid > 1 && kill(pid_t(pid), 0) == 0 }

    static func waitForExit(_ pid: Int, _ what: String) async throws {
        for _ in 0..<100 {
            if !alive(pid) { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("\(what) (pid \(pid)) is still running")
    }

    static func drop(_ app: SuperExplorerApp, userData: URL, paths: [String]) async throws {
        let screen = try #require(try await app.element(identifier: "terminal.screen"))
        let job: [String: Any] = [
            "urls": paths, "source": "foreign", "modifiers": [String](), "phase": "drop", "target": ["point": [screen.frame.midX, screen.frame.midY]],
        ]
        try JSONSerialization.data(withJSONObject: job).write(to: userData.appendingPathComponent("e2e-drop.json"))
        #expect(try await app.command("dragdrop.e2e-drop"))
        let outcome = try await app.state().feature("dragdrop")["e2e"]
        #expect(outcome["error"].string == nil, "the seam failed: \(outcome)")
    }

    // MARK: the shell

    @Test("⌃` opens your shell beside the list in the same folder; it runs commands, the title follows cd, exit closes the pane")
    func openTypeAndExit() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            #expect(try await Self.terminals(app).isEmpty)
            try await app.key("ctrl+`")
            try await app.waitUntil("split right") { $0.feature("split")["layout"].string == "right" }
            try await Self.waitForPrompt(app, "app")
            let opened = try await Self.terminal(app)
            #expect(opened["title"].string == "zsh — ~/Projects/app")
            #expect(opened["folder"].string == project)
            #expect((opened["columns"].int ?? 0) > 20 && (opened["rows"].int ?? 0) > 5)
            #expect(try await app.state().pane.viewMode == "terminal", "the terminal is the active pane")
            #expect(try await app.state().focusedWindow?.activeTab?.panes.first?.path == project, "the file pane stays")

            // a real login shell with the environment of a terminal, started in the folder
            try await Self.run(app, "echo sum-$((6*7)) $TERM $TERM_PROGRAM login-$options[login]")
            try await Self.waitForText(app, "sum-42 xterm-256color SuperExplorer login-on")
            try await Self.run(app, "[[ $HOME == \(home.path) && $PWD == \(project) ]] && echo at-hom''e")
            try await Self.waitForText(app, "at-home")

            // the title (and the pane's folder) follow the shell
            try await Self.run(app, "cd Sources")
            try await Self.wait(app, "the title follows cd") { $0["title"].string == "zsh — ~/Projects/app/Sources" }
            #expect(try await app.state().pane.path == home.path("Projects/app/Sources"))
            // …and so does the file pane beside it (TM2, "Follow folder")
            try await app.waitUntil("the file pane followed") {
                $0.focusedWindow?.activeTab?.panes.first?.path == home.path("Projects/app/Sources")
            }

            // a wider window is a wider terminal, and the shell knows it
            try await app.setFrame(CGRect(x: 80, y: 80, width: 900, height: 600))
            try await Self.wait(app, "settled at 900") { $0["columns"].int != nil }
            try await Task.sleep(for: .milliseconds(200))
            let narrow = try await Self.terminal(app)["columns"].int ?? 0
            try await app.setFrame(CGRect(x: 80, y: 80, width: 1300, height: 600))
            try await Self.wait(app, "more columns") { ($0["columns"].int ?? 0) > narrow }
            try await Task.sleep(for: .milliseconds(300))
            let wide = try await Self.terminal(app)["columns"].int ?? 0
            try await Self.run(app, "clear; echo cols-$COLUMNS")
            try await Self.waitForText(app, "cols-\(wide)")

            // ⌃` goes back to the files, and again to the terminal
            try await app.key("ctrl+`")
            try await app.waitUntil("back in the list") { $0.feature("split")["active"].int == 1 }
            try await Self.wait(app, "the keyboard left the terminal") { $0["focused"].bool == false }
            try await app.key("ctrl+`")
            try await Self.wait(app, "and came back") { $0["focused"].bool == true }
            #expect(try await Self.terminals(app).count == 1, "⌃` does not open a second one")

            // a click gives it the keyboard too, and makes its pane the active one
            try await app.key("ctrl+`")
            try await Self.wait(app, "back in the list") { $0["focused"].bool == false }
            try await app.click(identifier: "terminal.screen")
            try await Self.wait(app, "the clicked terminal has the keyboard") { $0["focused"].bool == true }
            #expect(try await app.state().feature("split")["active"].int == 2)

            // `exit` closes the pane
            let pid = try await Self.terminal(app)["pid"].int ?? 0
            #expect(Self.alive(pid))
            try await Self.run(app, "exit")
            try await app.waitUntil("one pane again") {
                $0.feature("split")["layout"].string == "single" && $0.feature("terminal")["terminals"].array.isEmpty
            }
            try await Self.waitForExit(pid, "the shell")
            #expect(try await app.state().pane.viewMode == "list")
            #expect(try await app.state().pane.path == home.path("Projects/app/Sources"))
            try await app.key("down")
            try await app.waitUntil("the keyboard is back in the list") { $0.pane.selection.count == 1 }
        }
    }

    @Test("Right-click a folder ▸ Open Terminal Here; closing the pane ends the shell and what runs in it")
    func openFromAFolderAndClose() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, env: Self.env) { app in
            let onFile = try await C1_ContextMenuTests.rightClick(app, identifier: "entry:\(project)/README.md")
            #expect(onFile.contains("Open") && !onFile.contains("Open Terminal Here"), "not on a file")
            try await app.rightClick(identifier: "entry:\(project)/Sources")
            #expect(try await app.menu(["Context Menu", "Open Terminal Here"]).performed)
            try await Self.waitForPrompt(app, "Sources")
            #expect(try await Self.terminal(app)["title"].string == "zsh — ~/Projects/app/Sources")
            let shell = try await Self.terminal(app)["pid"].int ?? 0

            // a program running in the foreground of the shell (bounded, in case the test fails before it is ended)
            try await Self.run(app, "sh -c 'echo $$ > ../child.pid; exec sleep 90'")
            var child = 0
            for _ in 0..<100 where child == 0 {
                child = (try? String(contentsOfFile: home.path("Projects/app/child.pid"), encoding: .utf8))
                    .flatMap { Int($0.trimmingCharacters(in: .whitespacesAndNewlines)) } ?? 0
                if child == 0 { try await Task.sleep(for: .milliseconds(50)) }
            }
            #expect(Self.alive(child))

            try await app.click(identifier: "split.close:2")
            try await app.waitUntil("asked first (TM2)") { $0.feature("terminal")["question"]["message"].string != nil }
            try await app.key("return")
            try await app.waitUntil("one pane again") {
                $0.feature("split")["layout"].string == "single" && $0.feature("terminal")["terminals"].array.isEmpty
            }
            try await Self.waitForExit(child, "the program in the terminal")
            try await Self.waitForExit(shell, "the shell")

            // the path bar's crumb menu offers it for its folder too (Finder's "Open in Terminal")
            let crumb = try await N1_PathBarTests.crumb(app, "Projects")
            let lines = try #require(try await app.contextMenu(x: crumb.frame.midX, y: crumb.frame.midY))
            try await app.contextMenu(x: crumb.frame.midX, y: crumb.frame.midY, pick: lines.firstIndex(of: "Open Terminal Here"))
            try await Self.waitForPrompt(app, "Projects")
        }
    }

    @Test("Files dropped or pasted type their quoted paths; ⌘C / ⌘V / ⌘K / ⌘⌫ work like Terminal")
    func dropPasteAndKeys() async throws {
        let home = try Self.makeHome()
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { home.delete(); try? FileManager.default.removeItem(at: userData) }
        let project = home.path("Projects/app")
        let first = "\(project)/it's a file.txt"
        let second = "\(project)/two words.txt"
        let quoted = "'\(project)/it'\\''s a file.txt' '\(project)/two words.txt' "
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, userData: userData.path, env: Self.env) { app in
            try await app.key("ctrl+`")
            try await Self.waitForPrompt(app, "app")
            try await app.key("ctrl+`")
            try await Self.wait(app, "the keyboard is in the list") { $0["focused"].bool == false }

            // a drop types the paths, without Return, and takes the keyboard; nothing is moved
            try await Self.drop(app, userData: userData, paths: [first, second])
            try await Self.wait(app, "the paths are typed") { $0["insertion"].string == quoted && $0["focused"].bool == true }
            #expect(FileManager.default.fileExists(atPath: first) && FileManager.default.fileExists(atPath: second))
            // ⌘⌫ deletes the line; with `cat` the quoting is proven by the shell itself
            try await app.key("cmd+delete")
            try await app.type("cat ")
            try await Self.drop(app, userData: userData, paths: [first, second])
            try await app.key("return")
            try await Self.waitForText(app, "onetwo")

            // ⌘K clears the screen and the scrollback
            try await app.key("cmd+k")
            try await Self.wait(app, "cleared") { $0["text"].string?.contains("onetwo") == false && $0["text"].string?.contains("se app %") == true }

            // ⌘V with a file copied in the list types its path
            try await app.key("ctrl+`")
            try await app.click(identifier: "entry:\(second)")
            try await app.key("cmd+c")
            try await app.key("ctrl+`")
            try await Self.wait(app, "back in the terminal") { $0["focused"].bool == true }
            try await app.type("echo ")
            try await app.key("cmd+v")
            try await Self.wait(app, "the copied file is typed as a path") { $0["insertion"].string == "'\(second)' " }
            try await app.key("return")
            try await Self.waitForText(app, "\n\(second)")

            // select all + ⌘C copies the terminal's text (to the test's own pasteboard), ⌘V types it
            try await app.key("cmd+k")
            try await app.type("echo marker-77")
            try await app.key("cmd+a")
            try await app.key("cmd+c")
            try await app.key("ctrl+c")
            try await app.key("cmd+k")
            try await app.key("cmd+v")
            try await Self.wait(app, "the copied text is pasted") { $0["insertion"].string?.contains("echo marker-77") == true }
            try await app.key("ctrl+c")

            // the space bar is a space here, not Quick Look; ⌘⌫ never reaches the files
            try await app.type("echo a  b")
            try await app.key("return")
            try await Self.waitForText(app, "\na b")
            #expect(try await app.state().feature("quicklook")["visible"].bool != true)
        }
    }

    @Test("Beside a terminal the sidebar moves the files, the preview steps aside, and the terminal is back after a relaunch")
    func besideTheFiles() async throws {
        let home = try Self.makeHome()
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { home.delete(); try? FileManager.default.removeItem(at: userData) }
        let project = home.path("Projects/app")

        var firstShell = 0
        let first = try await SuperExplorerApp.launch(startPath: project, home: home.path, userData: userData.path, env: Self.env)
        do {
            #expect(try await first.state().feature("preview")["shown"].bool == true)
            try await first.key("ctrl+`")
            try await Self.waitForPrompt(first, "app")
            try await first.waitUntil("the preview stepped aside") { $0.feature("preview")["shown"].bool == false }
            #expect(try await first.state().feature("preview")["userWants"].bool == true, "the wish is kept")
            try await first.key("cmd+shift+p")
            try await first.waitUntil("⇧⌘P asks for it here") { $0.feature("preview")["shown"].bool == true }
            try await first.key("cmd+shift+p")
            try await first.waitUntil("and away again") { $0.feature("preview")["shown"].bool == false }

            // nothing that makes files works on the terminal
            #expect(try await first.menu(["File", "New Folder"], perform: false).enabled == false)

            // the sidebar is clicked while the terminal has the keyboard: the file pane goes there, the shell stays
            try await first.click(identifier: "sidebar:\(home.path("Documents"))")
            try await first.waitUntil("the file pane is in Documents") {
                $0.feature("split")["active"].int == 1 && $0.pane.path == home.path("Documents")
            }
            try await Self.wait(first, "the shell follows the file pane (TM2)") {
                $0["folder"].string == home.path("Documents") && $0["focused"].bool == false
            }
            // back to the project, which the pair then keeps
            try await first.key("cmd+[")
            try await Self.wait(first, "and back") { $0["folder"].string == project }

            // a new tab from the terminal pane shows files
            try await first.key("ctrl+`")
            try await Self.wait(first, "in the terminal") { $0["focused"].bool == true }
            try await first.key("cmd+t")
            try await first.waitUntil("a second tab with a list") { $0.focusedWindow?.tabs.count == 2 && $0.pane.viewMode == "list" }
            #expect(try await Self.terminals(first).count == 1)
            firstShell = try await Self.terminal(first)["pid"].int ?? 0

            // a terminal of its own in the new tab: closing the tab ends that shell and no other
            try await first.key("ctrl+`")
            try await first.waitUntil("two shells") { state in
                let all = state.feature("terminal")["terminals"].array
                return all.count == 2 && all.allSatisfy { $0["running"].bool == true }
            }
            let secondShell = try await Self.terminals(first).compactMap { $0["pid"].int }.first { $0 != firstShell } ?? 0
            #expect(Self.alive(secondShell))
            try await first.key("cmd+w")
            try await first.waitUntil("the tab is closed") {
                $0.focusedWindow?.tabs.count == 1 && $0.feature("terminal")["terminals"].array.count == 1
            }
            try await Self.waitForExit(secondShell, "the closed tab's shell")
            #expect(Self.alive(firstShell), "closing the other tab left this shell alone")
            try await N2_TabsAndWindowsTests.waitForSession(userData, "the terminal pane is saved") { file in
                let tabs = N2_TabsAndWindowsTests.sessionWindows(file).first.map(N2_TabsAndWindowsTests.sessionTabs) ?? []
                let panes = tabs.first?["panes"] as? [[String: Any]] ?? []
                return panes.map { $0["viewMode"] as? String ?? "" } == ["list", "terminal"]
            }
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()
        try await Self.waitForExit(firstShell, "the shell of the app that quit")

        try await SuperExplorerApp.withApp(startPath: home.path, home: home.path, userData: userData.path, env: Self.env) { app in
            try await Self.wait(app, "a fresh shell in the same folder") {
                $0["running"].bool == true && $0["folder"].string == project && $0["text"].string?.contains("se app %") == true
            }
            #expect(try await Self.terminal(app)["pid"].int != firstShell)

            // the terminal alone: it says so, and ✕ turns it back into the folder's list
            try await app.click(identifier: "terminal.screen")
            try await app.key("ctrl+cmd+1")
            try await app.waitUntil("one pane, the terminal") { $0.feature("split")["paneCount"].int == 1 && $0.pane.viewMode == "terminal" }
            let shell = try await Self.terminal(app)["pid"].int ?? 0
            try await app.click(identifier: "split.close:1")
            try await app.waitUntil("the list of its folder") {
                $0.pane.viewMode == "list" && $0.pane.path == project && $0.feature("terminal")["terminals"].array.isEmpty
            }
            try await Self.waitForExit(shell, "the shell")
        }
    }

    @Test("A sidebar tag or group clicked from the terminal opens in the files beside it")
    func tagsAndGroupsFromTheTerminal() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = home.path("Projects/app")
        try Tagging.set(["Red"], on: "\(project)/README.md")
        let env = Self.env.merging(["SE_SPOTLIGHT_ROOT": home.path]) { a, _ in a }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects"), home: home.path, env: env) { app in
            // a group in Projects/app, then away from it, with the terminal holding the keyboard
            try await app.doubleClick(identifier: "entry:\(project)")
            try await app.waitUntil("in app") { $0.pane.path == project }
            try await app.click(identifier: "entry:\(project)/Sources")
            try await app.waitUntil("Sources selected") { $0.pane.selectedNames == ["Sources"] }
            try await app.key("ctrl+cmd+g")
            try await app.waitUntil("the group and its popover") {
                $0.feature("groups")["groups"].array.count == 1 && $0.feature("groups")["popover"]["windowNumber"].int != nil
            }
            let group = try #require(try await app.state().feature("groups")["groups"][0]["id"].string)
            try await app.command("groups.test.close-popover")
            try await app.waitUntil("the popover is gone") { $0.feature("groups")["popover"]["windowNumber"].int == nil }
            try await app.key("ctrl+`")
            try await Self.waitForPrompt(app, "app")

            try await app.click(identifier: "sidebar.group:\(group)")
            try await app.waitUntil("the group is open over the file pane") {
                $0.feature("split")["active"].int == 1 && $0.feature("groups")["popover"]["windowNumber"].int != nil
            }
            try await app.command("groups.test.close-popover")
            try await app.waitUntil("the popover is gone again") { $0.feature("groups")["popover"]["windowNumber"].int == nil }

            try await app.key("ctrl+`")
            try await Self.wait(app, "in the terminal") { $0["focused"].bool == true }
            _ = try await app.setWindowHeight(1000)  // NB1's Super Drop row pushed the first tags below a default-sized window's sidebar
            try await app.click(identifier: "sidebar.tag:Red")
            try await app.waitUntil("the tagged file is listed in the file pane") {
                $0.feature("split")["active"].int == 1 && $0.pane.visibleNames == ["README.md"]
            }
            #expect(try await Self.terminals(app).count == 1, "the terminal stays")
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
            try await Self.waitForPrompt(app, "app")
            try await Self.run(app, "ls -G")
            try await Self.waitForText(app, "README.md")
            try await Self.run(app, #"print -P "%F{red}red %F{green}green %F{yellow}yellow %F{blue}blue %F{magenta}magenta %F{cyan}cyan%f""#)
            try await Self.waitForText(app, "magenta cyan")
            try await app.type("cat ")
            try await app.key("cmd+a")
            try await Self.wait(app, "everything is selected") { $0["selection"].string?.contains("magenta cyan") == true }
            try await app.click(identifier: "terminal.screen")
            try await Self.wait(app, "a click drops the selection") { $0["selection"].string == "" }
            try await Task.sleep(for: .milliseconds(300))
            try await SplitViewTests.shot(app, appearance == .light ? "TM1-terminal" : "TM1-terminal-dark")
        }
    }
}
