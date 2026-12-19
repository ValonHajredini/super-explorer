import E2EKit
import Foundation
import Testing

/// TM9 · A running program survives closing its window. With Claude Code (here a stand-in that prints a numbered line every 0.2 s and
/// reports its state the way Claude Code does) working in a terminal, the red button, ⇧⌘W and ⌘W on a window's only tab put the
/// window AWAY — ordered out, nothing ends, no question — and the Dock icon (or its menu) brings it back with the same shell, screen
/// and scrollback, plus whatever was printed meanwhile. A Dock click cannot be made by a test: `windows.e2e-dock-reopen` calls
/// `applicationShouldHandleReopen` exactly as AppKit does, `windows.e2e-dock-pick-N` chooses the Nth line of the Dock menu.
///
/// The stand-in takes its orders from `~/tools/ctl` (the test writes one letter there while the window is away: a hidden window takes
/// no keys): `w` working (prints `work line 0007`), `b` blocked on a question, `d` done, `q` leaves.
@Suite("TM9 · A running program outlives its window", .serialized)
struct TerminalsOutliveWindowE2ETests {
    typealias T = TerminalPaneE2ETests
    typealias Setups = TerminalSetupsE2ETests
    typealias A = TerminalActivityE2ETests
    typealias F = TerminalFollowE2ETests

    static let agent = #"""
        stty raw -echo
        printf '\033]7501;?\033\\'
        reply=""
        while read -u 0 -t 2 -k 1 c; do
          reply+="$c"
          [[ "$c" == '\' ]] && break
        done
        if [[ "$reply" == *'7501;?'* ]]; then
          say() { printf '\033]7501;%s\033\\' "$1" }
        else
          say() { : }
        fi
        n=0
        mode=w
        say 'state=working:app=test-agent'
        printf 'agent ready\r\n'
        while true; do
          if [[ -s ~/tools/ctl ]]; then
            mode=$(<~/tools/ctl)
            : > ~/tools/ctl
            case "$mode" in
              w) say 'state=working:app=test-agent' ;;
              b) say 'state=blocked:app=test-agent:kind=question:msg=RG8geW91IHByZWZlciB0ZWEgb3IgY29mZmVlPw==' ;;
              d) say 'state=done:app=test-agent' ;;
              q) say 'state=clear'; break ;;
            esac
            printf 'agent mode %s\r\n' "$mode"
          fi
          if [[ "$mode" == w ]]; then
            n=$((n+1))
            printf 'work line %04d\r\n' $n
          fi
          sleep 0.2
        done
        stty sane
        """#

    static func makeHome() throws -> Fixture {
        try Fixture.makeHome([
            ".zshrc": .file(T.zshrc + "\n"),
            "tools/agent.zsh": .file(agent + "\n"),
            "tools/ctl": .file(""),
            "Projects/mybenpapi/README.md": "# mybenpapi",
            "Projects/mybenpapi/Sources/main.swift": "print(1)",
            "Documents/notes.txt": "notes",
        ])
    }

    static let env = T.env
    static let confirmQuit = T.env.merging(["SE_E2E_CONFIRM_QUIT": "1"]) { a, _ in a }

    // MARK: helpers

    static func shell(_ state: AppState) -> JSONValue { state.feature("terminal")["terminals"].array.first ?? .null }
    static func keeper(_ state: AppState) -> JSONValue { state.feature("windowkeeper") }
    static func putAway(_ state: AppState) -> [JSONValue] { keeper(state)["putAway"].array }

    /// The number of the last "work line NNNN" on the terminal's screen and scrollback (0 = none yet).
    static func lastLine(_ state: AppState) -> Int {
        let text = shell(state)["text"].string ?? ""
        guard let range = text.range(of: "work line ", options: .backwards) else { return 0 }
        return Int(text[range.upperBound...].prefix(4)) ?? 0
    }

    /// A terminal pane beside the files, the stand-in running in it, printing.
    static func startAgent(_ app: SuperExplorerApp) async throws {
        try await app.setFrame(Setups.big)
        try await app.key("ctrl+`")
        try await app.waitUntil("split right with a terminal") { $0.feature("split")["layout"].string == "right" }
        try await T.waitForPrompt(app, "mybenpapi")
        try await launchAgent(app)
    }

    /// Type the command; on a busy Mac the first keys can land while zsh still sets its line editor up and come out garbled
    /// (seen in TM6 too) — then clear the line and type it once more.
    static func launchAgent(_ app: SuperExplorerApp) async throws {
        for attempt in 1...2 {
            try await T.run(app, "zsh ~/tools/agent.zsh")
            do {
                try await app.waitUntil(timeout: attempt == 1 ? 8 : 15, "the agent prints") { lastLine($0) >= 3 }
                return
            } catch {
                if attempt == 2 { Issue.record("the terminal shows: \(shell(try await app.state()))"); throw error }
                try await app.key("ctrl+c")
                try await app.key("ctrl+u")
                try await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    static func order(_ home: Fixture, _ letter: String) throws { try home.write("tools/ctl", letter) }

    static func redButton(_ app: SuperExplorerApp) async throws { try await app.click(x: 16, y: 16) }

    static func waitForPutAway(_ app: SuperExplorerApp, _ count: Int = 1) async throws {
        do {
            try await app.waitUntil("\(count) window put away and none on screen") {
                putAway($0).count == count && $0.windows.isEmpty
            }
        } catch {
            let state = try await app.state()
            Issue.record("keeper: \(keeper(state)) windows: \(state.windows.count) tabs: \(state.focusedWindow?.tabs.count ?? -1) question: \(state.feature("terminal")["question"]) log: \(await app.logTail())")
            throw error
        }
    }

    static func windowsInSession(_ file: String) throws -> Int {
        let data = try Data(contentsOf: URL(fileURLWithPath: file))
        return ((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["windows"] as? [Any])?.count ?? 0
    }

    static func dockReopen(_ app: SuperExplorerApp) async throws {
        #expect(try await app.command("windows.e2e-dock-reopen"))
    }

    // MARK: the request

    @Test("The red button puts the window away: the shell lives and keeps printing; the Dock icon brings back the same session")
    func theRedButtonKeepsTheSession() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            try await Self.startAgent(app)
            let before = try await app.state()
            let pid = try #require(Self.shell(before)["pid"].int)
            let frame = try #require(before.focusedWindow?.frame)
            let seen = Self.lastLine(before)

            try await Self.redButton(app)
            try await Self.waitForPutAway(app)
            // not closed: no question, the same shell, the program in the foreground, output still arriving
            var away = try await app.state()
            #expect(Self.keeper(away)["puts"].int == 1)
            #expect(Self.putAway(away)[0]["visible"].bool == false && Self.putAway(away)[0]["running"].int == 1)
            #expect(away.feature("terminal")["question"]["message"].string == nil)
            #expect(T.alive(pid) && Self.shell(away)["pid"].int == pid && Self.shell(away)["running"].bool == true)
            try await app.waitUntil(timeout: 15, "output keeps arriving with no window") { Self.lastLine($0) >= seen + 8 }
            away = try await app.state()
            #expect(Self.putAway(away)[0]["activity"].string == "working", "\(Self.putAway(away)[0])")

            // it asks a question while nobody looks: yellow in the put-away window's tab
            try Self.order(home, "b")
            try await app.waitUntil(timeout: 15, "waiting for an answer, no window on screen") { Self.putAway($0).first?["activity"].string == "waiting" }
            let stalled = Self.lastLine(try await app.state())
            try Self.order(home, "w")
            try await app.waitUntil(timeout: 15, "working again") { Self.lastLine($0) >= stalled + 6 }
            try Self.order(home, "d")
            try await app.waitUntil(timeout: 15, "finished, and green until somebody looks") { Self.putAway($0).first?["activity"].string == "finished" }
            let finishedAt = Self.lastLine(try await app.state())

            // the Dock icon: the same window comes back — frame, tab, the same shell with the screen it printed meanwhile
            try await Self.dockReopen(app)
            try await app.waitUntil("the window is back") { $0.windows.count == 1 && Self.putAway($0).isEmpty }
            let back = try await app.state()
            #expect(Self.keeper(back)["reopened"].int == 1)
            #expect(back.windows.count == 1 && Self.shell(back)["pid"].int == pid && T.alive(pid))
            #expect(Self.shell(back)["running"].bool == true)
            let text = Self.shell(back)["text"].string ?? ""
            #expect(text.contains("work line 0001"), "the scrollback is intact")
            #expect(text.contains("work line \(String(format: "%04d", finishedAt))"), "what it printed while the window was away is there")
            #expect(text.contains("agent mode b") && text.contains("agent mode d"))
            let backFrame = try #require(back.focusedWindow?.frame)
            #expect(abs(backFrame.minX - frame.minX) < 1 && abs(backFrame.width - frame.width) < 1 && abs(backFrame.height - frame.height) < 1)
            #expect(back.focusedWindow?.onScreen == true)
        }
    }

    @Test("The tab and the setup chip show the real state after the window comes back: working, then waiting for an answer")
    func activityAfterReopening() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            try await app.setFrame(Setups.big)
            try await app.key("ctrl+`")
            try await app.waitUntil("split right with a terminal") { $0.feature("split")["layout"].string == "right" }
            try await T.waitForPrompt(app, "mybenpapi")
            _ = try await Setups.save(app)
            try await app.waitUntil("the shell has the keyboard back") { Self.shell($0)["focused"].bool == true }
            try await Self.launchAgent(app)
            try await app.waitUntil(timeout: 15, "the agent works") { A.chip($0)["activity"].string == "working" }

            // working: away and back, the chip and the tab still spin
            try await Self.redButton(app)
            try await Self.waitForPutAway(app)
            try await Self.dockReopen(app)
            try await app.waitUntil("window back") { $0.windows.count == 1 }
            try await app.waitUntil(timeout: 15, "the chip and the tab say working") { state in
                A.chip(state)["activity"].string == "working" && state.feature("terminalSetups")["tabs"][0]["activity"].string == "working"
            }

            // waiting: it asks while the window is away; back, the chip and the tab are yellow
            try await Self.redButton(app)
            try await Self.waitForPutAway(app)
            try Self.order(home, "b")
            try await app.waitUntil(timeout: 15, "a question, no window on screen") { Self.putAway($0).first?["activity"].string == "waiting" }
            // the setup's chip knows too (it lives in the put-away window's own footer, and the registry answers for it)
            #expect(try await app.state().feature("terminalSetups")["items"][0]["activity"].string == "waiting")
            try await Self.dockReopen(app)
            try await app.waitUntil("window back") { $0.windows.count == 1 }
            try await app.waitUntil(timeout: 15, "yellow after reopening") { state in
                A.chip(state)["activity"].string == "waiting" && A.chip(state)["tint"].string == "yellow"
                    && state.feature("terminalSetups")["tabs"][0]["tint"].string == "yellow"
            }
            #expect(try await app.state().feature("terminalSetups")["tabs"][0]["tooltip"].string?.contains("Do you prefer tea or coffee?") == true)
        }
    }

    // MARK: what still closes

    @Test("A window whose terminal only rests at its prompt really closes, with its shell")
    func aShellAtItsPromptCloses() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "mybenpapi")
            let pid = try await T.terminal(app)["pid"].int ?? 0
            try await Self.redButton(app)
            try await app.waitUntil("the window is closed") { $0.windows.isEmpty }
            try await T.waitForExit(pid, "the shell of the closed window")
            let state = try await app.state()
            #expect(Self.putAway(state).isEmpty && Self.keeper(state)["puts"].int == 0)
            // the Dock icon has nothing to bring back: a new window
            try await Self.dockReopen(app)
            try await app.waitUntil("a new window") { $0.windows.count == 1 }
            #expect(try await app.state().feature("windowkeeper")["reopened"].int == 0)
        }
    }

    @Test("⇧⌘W puts the window away too, with every tab; ⌘W on a window's only tab as well")
    func shiftCommandWAndCommandW() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            try await Self.startAgent(app)
            let pid = try #require(Self.shell(try await app.state())["pid"].int)
            // a second tab with the files, so ⇧⌘W has something to close with it
            try await app.key("cmd+t")
            try await app.waitUntil("two tabs") { $0.focusedWindow?.tabs.count == 2 }
            try await app.key("cmd+shift+w")
            try await Self.waitForPutAway(app)
            #expect(try await app.state().feature("windowkeeper")["putAway"][0]["tabs"].int == 2)
            #expect(T.alive(pid))
            try await Self.dockReopen(app)
            try await app.waitUntil("window back with both tabs") { $0.focusedWindow?.tabs.count == 2 }
            let back = try await app.state()
            #expect(Self.shell(back)["pid"].int == pid)
            #expect(back.focusedWindow?.tabs[1].isActive == true, "the tab that was showing shows")

            // close the second tab: the window has one tab again, and ⌘W puts it away
            try await app.key("cmd+w")
            try await app.waitUntil("one tab") { $0.focusedWindow?.tabs.count == 1 }
            try await app.waitUntil("the first tab shows") { $0.focusedWindow?.activeTab?.panes.count == 2 }
            try await app.key("cmd+w")
            try await Self.waitForPutAway(app)
            #expect(T.alive(pid))
        }
    }

    @Test("A chip in another window whose setup is in a put-away window brings that window back (TM7's switch), same shell, no question")
    func aChipBringsAPutAwayWindowBack() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            try await app.setFrame(Setups.big)
            try await app.key("ctrl+`")
            try await app.waitUntil("split right with a terminal") { $0.feature("split")["layout"].string == "right" }
            try await T.waitForPrompt(app, "mybenpapi")
            let id = try await Setups.save(app)
            try await app.waitUntil("the shell has the keyboard back") { Self.shell($0)["focused"].bool == true }
            try await Self.launchAgent(app)
            let pid = try #require(Self.shell(try await app.state())["pid"].int)

            // a second window; the first (the setup's) is put away with its red button
            #expect(try await app.command("window.new"))
            try await app.waitUntil(timeout: 15, "a second window") { $0.windows.count == 2 }
            try await app.click(x: 16, y: 16, window: 0)
            try await app.waitUntil("the setup's window is away, the second one stays") { state in
                Self.putAway(state).count == 1 && state.windows.count == 1
            }
            try await app.waitUntil("the chip in the visible window") { state in
                state.feature("terminalSetups")["strip"]["chips"].array.contains { $0["id"].string == id }
            }

            try await app.click(identifier: "terminal-setup:\(id)", window: 0)
            try await app.waitUntil(timeout: 15, "the put-away window is back") { state in
                Self.putAway(state).isEmpty && state.windows.count == 2
            }
            try await app.waitForNoSheet()
            let back = try await app.state()
            #expect(T.alive(pid) && back.feature("terminal")["terminals"].array.contains { $0["pid"].int == pid && $0["running"].bool == true })
            #expect(back.feature("terminalSetups")["lastQuestion"]["kind"].string != "open", "nothing was asked")
            try await app.waitUntil(timeout: 10, "it keeps printing") { Self.lastLine($0) > 10 }
        }
    }

    @Test("A put-away window of two tabs keeps the tab that showed in the session; Merge All Windows leaves it away; the Dock brings it back whole")
    func tabsAndMerge() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, userData: userData.path, env: Self.env) { app in
            try await Self.startAgent(app)
            let pid = try #require(Self.shell(try await app.state())["pid"].int)
            try await app.key("cmd+t")
            try await app.waitUntil("two tabs, the new one shows") { $0.focusedWindow?.tabs.count == 2 && $0.focusedWindow?.tabs[1].isActive == true }
            try await Self.redButton(app)
            try await Self.waitForPutAway(app)
            let sessionFile = try #require(try await app.state().feature("session")["file"].string)
            // two more windows, then Merge All Windows: they become one window of two tabs, the put-away one is not taken into it
            #expect(try await app.menu(["File", "New Window"]).performed)
            try await app.waitUntil("a new window, the other still put away") { $0.windows.count == 1 && Self.putAway($0).count == 1 }
            #expect(try await app.menu(["File", "New Window"]).performed)
            try await app.waitUntil("two windows on screen") { $0.windows.count == 2 && Self.putAway($0).count == 1 }
            // the session, written again with the put-away window in it, knows the second tab was the one showing
            try await app.waitUntil("three windows in the session") { _ in (try? Self.windowsInSession(sessionFile)) == 3 }
            #expect(try Self.selectedTabInSession(sessionFile) == 1)
            #expect(try await app.menu(["Window", "Merge All Windows"]).performed)
            try await app.waitUntil("merged into one window of two tabs") { $0.windows.count == 1 && $0.focusedWindow?.tabs.count == 2 }
            let merged = try await app.state()
            #expect(Self.putAway(merged).count == 1 && Self.putAway(merged)[0]["tabs"].int == 2, "\(Self.keeper(merged))")
            try await Self.redButton(app)
            try await app.waitUntil("the plain window is gone") { $0.windows.isEmpty }
            try await Self.dockReopen(app)
            try await app.waitUntil("two tabs back") { $0.focusedWindow?.tabs.count == 2 && Self.putAway($0).isEmpty }
            let back = try await app.state()
            #expect(back.focusedWindow?.tabs[1].isActive == true)
            #expect(Self.shell(back)["pid"].int == pid)
        }
    }

    /// The `selectedTab` of the session's window that has two tabs (the put-away one).
    static func selectedTabInSession(_ file: String) throws -> Int {
        let data = try Data(contentsOf: URL(fileURLWithPath: file))
        let windows = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["windows"] as? [[String: Any]]
        return windows?.first { ($0["tabs"] as? [Any])?.count == 2 }?["selectedTab"] as? Int ?? -1
    }

    @Test("⌘W on one tab of two still asks when that tab runs a program; Close ends it, Cancel keeps it")
    func closingOneTabStillAsks() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            try await Self.startAgent(app)
            let pid = try #require(Self.shell(try await app.state())["pid"].int)
            try await app.key("cmd+t")
            try await app.waitUntil("two tabs") { $0.focusedWindow?.tabs.count == 2 }
            try await app.key("cmd+shift+]")  // back to the first tab
            try await app.waitUntil("the first tab shows") { $0.focusedWindow?.tabs[0].isActive == true }
            try await app.key("cmd+w")
            try await F.waitForQuestion(app, "agent.zsh")
            try await app.key("escape")
            try await F.waitForNoQuestion(app)
            #expect(try await app.state().focusedWindow?.tabs.count == 2 && T.alive(pid))
            #expect(Self.putAway(try await app.state()).isEmpty)
            try await app.key("cmd+w")
            try await F.waitForQuestion(app, "agent.zsh")
            try await app.key("return")
            try await app.waitUntil("the tab is closed") { $0.focusedWindow?.tabs.count == 1 }
            try await T.waitForExit(pid, "the shell of the closed tab")
        }
    }

    // MARK: the Dock, the session, quitting

    @Test("The Dock icon's menu lists the put-away window by its title above New Window; choosing it brings the window back")
    func theDockMenu() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.env) { app in
            try await Self.startAgent(app)
            let pid = try #require(Self.shell(try await app.state())["pid"].int)
            #expect(Self.keeper(try await app.state())["dockMenu"].array.isEmpty)
            try await Self.redButton(app)
            try await Self.waitForPutAway(app)
            let state = try await app.state()
            #expect(Self.keeper(state)["dockMenu"].array.map { $0.string ?? "" } == ["mybenpapi"], "\(Self.keeper(state))")
            #expect(try await app.command("windows.e2e-dock-pick-1"))
            try await app.waitUntil("the window is back") { $0.windows.count == 1 && Self.putAway($0).isEmpty }
            #expect(Self.shell(try await app.state())["pid"].int == pid)
            #expect(Self.keeper(try await app.state())["dockMenu"].array.isEmpty)
        }
    }

    @Test("A put-away window stays in the session; closing the last window on screen never empties it; ⌘N opens a NEW window")
    func sessionAndNewWindow() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, userData: userData.path, env: Self.env) { app in
            try await Self.startAgent(app)
            try await Self.redButton(app)
            try await Self.waitForPutAway(app)
            // ⌘N with only a put-away window on hand: a NEW window (the put-away one is not "the window")
            #expect(try await app.menu(["File", "New Window"]).performed)
            try await app.waitUntil("a new window, the other still put away") { $0.windows.count == 1 && Self.putAway($0).count == 1 }
            let state = try await app.state()
            #expect(Self.shell(state)["running"].bool == true && state.focusedWindow?.activeTab?.panes.count == 1)
            let sessionFile = try #require(state.feature("session")["file"].string)
            try await app.waitUntil("both windows are in the session") { _ in (try? Self.windowsInSession(sessionFile)) == 2 }
            // the new window (a plain one) closes: what is left in the file is the put-away window, never nothing
            try await Self.redButton(app)
            try await app.waitUntil("the plain window is gone") { $0.windows.isEmpty }
            try await app.waitUntil("one window in the session") { _ in (try? Self.windowsInSession(sessionFile)) == 1 }
            try await Task.sleep(for: .milliseconds(600))
            #expect(try Self.windowsInSession(sessionFile) == 1)
            // the Dock icon brings the put-away one back, not a new one
            try await Self.dockReopen(app)
            try await app.waitUntil("the put-away window is back") { $0.windows.count == 1 && Self.putAway($0).isEmpty }
            #expect(Self.lastLine(try await app.state()) >= 1)
        }
    }

    @Test("Quit asks about a put-away window's program too: Cancel keeps everything, Close quits and ends the shell")
    func quitAsksAboutPutAwayWindows() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let app = try await SuperExplorerApp.launch(startPath: home.path("Projects/mybenpapi"), home: home.path, env: Self.confirmQuit)
        var pid = 0
        do {
            try await Self.startAgent(app)
            pid = try #require(Self.shell(try await app.state())["pid"].int)
            try await Self.redButton(app)
            try await Self.waitForPutAway(app)
            #expect(try await app.menu(["Super Explorer", "Quit Super Explorer"]).performed)
            try await F.waitForQuestion(app, "agent.zsh")
            #expect(try await F.question(app)["quit"].bool == true)
            // the window came back to show the question
            try await app.waitUntil("the window is on screen for the question") { $0.windows.count == 1 }
            try await app.key("escape")
            try await F.waitForNoQuestion(app)
            #expect(T.alive(pid))
            #expect(try await app.menu(["Super Explorer", "Quit Super Explorer"]).performed)
            try await F.waitForQuestion(app, "agent.zsh")
            try? await app.key("return")
            try await T.waitForExit(pid, "the shell of the app that quit")
        } catch {
            await app.quit()
            throw error
        }
        await app.quit()
    }

    // MARK: screenshots

    @Test("screenshots: the window that came back, with what the program printed while it was away", arguments: [Appearance.light, .dark])
    func screenshots(_ appearance: Appearance) async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, appearance: appearance, env: Self.env) { app in
            try await Self.startAgent(app)
            try await Self.redButton(app)
            try await Self.waitForPutAway(app)
            try await app.waitUntil(timeout: 15, "it printed while away") { Self.lastLine($0) >= 40 }
            try await Self.dockReopen(app)
            try await app.waitUntil("the window is back") { $0.windows.count == 1 && Self.putAway($0).isEmpty }
            try await app.waitUntil("the chip and tab have settled") { $0.focusedWindow?.onScreen == true }
            try await SplitViewTests.shot(app, appearance == .light ? "TM9-session-back" : "TM9-session-back-dark")
        }
    }
}
