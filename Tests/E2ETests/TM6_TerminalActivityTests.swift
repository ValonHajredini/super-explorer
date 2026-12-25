import E2EKit
import Foundation
import Testing

/// TM6 · A setup's chip says what its terminal is doing: it spins only while something works, is yellow while a program waits for an
/// answer, and green when work ended in a tab nobody was looking at — until that tab is opened.
///
/// The "agent" is a stand-in script that reports its status the way Claude Code does (OSC 7501: it asks `7501;?`, and to a terminal that
/// answers it reports `state=idle|working|blocked|done|clear`; recorded off Claude Code 2.1.352). One key each: `w` working, `b` blocked
/// on a question, `d` done, `i` idle, `t` works three seconds and is done, `q` leaves. `quiet.zsh` is a program that takes the keys and
/// reports nothing (an editor, a pager): `s` makes it print for four seconds.
@Suite("TM6 · A chip says what its terminal is doing", .serialized)
struct TerminalActivityE2ETests {
    typealias T = TerminalPaneE2ETests
    typealias Setups = TerminalSetupsE2ETests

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
          printf 'agent: reports on\r\n'
        else
          say() { : }
          printf 'agent: no answer\r\n'
        fi
        say 'state=idle:app=test-agent'
        printf 'agent ready\r\n'
        while read -u 0 -k 1 c; do
          case "$c" in
            w) say 'state=working:app=test-agent' ;;
            b) say 'state=blocked:app=test-agent:kind=question:msg=RG8geW91IHByZWZlciB0ZWEgb3IgY29mZmVlPw==' ;;
            d) say 'state=done:app=test-agent' ;;
            i) say 'state=idle:app=test-agent' ;;
            t) say 'state=working:app=test-agent'; sleep 3; say 'state=done:app=test-agent' ;;
            q) say 'state=clear'; break ;;
          esac
          printf 'agent got %s\r\n' "$c"
        done
        stty sane
        """#

    static let quiet = #"""
        stty raw -echo
        printf 'quiet ready\r\n'
        while read -u 0 -k 1 c; do
          case "$c" in
            s) for i in {1..40}; do printf '.'; sleep 0.1; done; printf '\r\nquiet again\r\n' ;;
            q) break ;;
          esac
        done
        stty sane
        """#

    /// A dev server (X28): it builds for two seconds, waits for requests — one comes when a file `request` appears in its folder and is a
    /// line in its log —, and builds for four seconds when a file `rebuild` appears.
    static let server = #"""
        build() { for i in {1..$1}; do printf '.'; sleep 0.1; done; }
        build 20
        printf '\nlistening on 4200\n'
        while true; do
          [[ -f request ]] && { rm request; printf 'GET / 200\n'; }
          [[ -f rebuild ]] && { rm rebuild; build 40; printf '\nbuilt again\n'; }
          [[ -f stop ]] && { rm stop; break; }
          sleep 0.25
        done
        printf 'server stopped\n'
        """#

    static func makeHome() throws -> Fixture {
        try Fixture.makeHome([
            ".zshrc": .file(T.zshrc + "\n"),
            "tools/agent.zsh": .file(agent + "\n"),
            "tools/quiet.zsh": .file(quiet + "\n"),
            "tools/server.zsh": .file(server + "\n"),
            "Projects/mybenpapi/README.md": "# mybenpapi",
            "Projects/mybenpapi/Sources/main.swift": "print(1)",
            "Documents/notes.txt": "notes",
        ])
    }

    // MARK: helpers

    /// Files on the project and a terminal beside them, saved as the setup "mybenpapi"; the shell has the keyboard.
    static func arrange(_ app: SuperExplorerApp) async throws -> String {
        try await app.setFrame(Setups.big)
        try await app.key("ctrl+`")
        try await app.waitUntil("split right with a terminal") { $0.feature("split")["layout"].string == "right" }
        try await T.waitForPrompt(app, "mybenpapi")
        let id = try await Setups.save(app)
        // the sheet is gone and the shell has the keyboard again: only then is a key the shell's
        try await app.waitUntil("the shell has the keyboard back") { shell($0)["focused"].bool == true }
        return id
    }

    static func item(_ state: AppState) -> JSONValue { state.feature("terminalSetups")["items"].array.first ?? .null }
    static func chip(_ state: AppState) -> JSONValue { state.feature("terminalSetups")["strip"]["chips"][0] }
    static func shell(_ state: AppState) -> JSONValue { state.feature("terminal")["terminals"].array.first ?? .null }

    static func waitForText(_ app: SuperExplorerApp, _ text: String) async throws {
        do {
            try await app.waitUntil(timeout: 15, "“\(text)” on the terminal") { shell($0)["text"].string?.contains(text) == true }
        } catch {
            let state = try await app.state()
            Issue.record("the terminal shows: \(shell(state)["text"].string ?? "nothing") — focused: \(shell(state)["focused"]), terminals: \(state.feature("terminal")["terminals"].array.count)")
            throw error
        }
    }

    /// Start the stand-in agent and wait until it rests at its own prompt.
    static func startAgent(_ app: SuperExplorerApp) async throws {
        try await T.run(app, "zsh ~/tools/agent.zsh")
        try await waitForText(app, "agent ready")
        try await app.waitUntil("the agent says it is idle") { shell($0)["status"]["state"].string == "idle" }
    }

    /// One key to the agent, and wait until it has taken it.
    static func tell(_ app: SuperExplorerApp, _ key: String, state: String) async throws {
        try await app.type(key)
        try await app.waitUntil(timeout: 10, "the agent reports \(state)") { shell($0)["status"]["state"].string == state }
    }

    /// `predicate` holds now and keeps holding for `seconds` (a thing that must NOT happen needs time to not happen in).
    static func holds(_ app: SuperExplorerApp, for seconds: Double, _ what: String, _ predicate: @Sendable (AppState) -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        var failed = false
        while ContinuousClock.now < end, !failed {
            let state = try await app.state()
            if !predicate(state) {
                failed = true
                Issue.record("\(what) — chip: \(chip(state)), shell: \(shell(state)["status"]) \(shell(state)["activity"])")
            }
            try await Task.sleep(for: .milliseconds(150))
        }
    }

    // MARK: the complaint

    @Test("An agent that rests at its own prompt does not spin; it spins while it works and is yellow while it asks")
    func anAgentAtItsPromptDoesNotSpin() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: T.env) { app in
            let id = try await Self.arrange(app)
            try await Self.startAgent(app)
            let start = try await app.state()
            #expect(Self.shell(start)["text"].string?.contains("agent: reports on") == true, "the terminal answered the agent's query")
            #expect(Self.shell(start)["status"]["replies"].int == 1)
            #expect(Self.shell(start)["status"]["app"].string == "test-agent")
            #expect(Self.shell(start)["busy"].string?.contains("agent.zsh") == true, "it still runs: closing the terminal asks first")

            // resting: no spinner, for as long as it rests
            try await Self.holds(app, for: 3, "a resting agent never spins") { state in
                Self.item(state)["activity"].string == "idle" && Self.item(state)["busy"].bool == false
                    && Self.chip(state)["spinner"].bool == false && Self.chip(state)["tint"].string == ""
            }
            #expect(try await app.element(identifier: "terminal-setup:\(id)")?.label == "mybenpapi")

            // working
            try await Self.tell(app, "w", state: "working")
            try await app.waitUntil("the chip spins") { Self.chip($0)["spinner"].bool == true && Self.item($0)["activity"].string == "working" }
            #expect(try await app.element(identifier: "terminal-setup:\(id)")?.label == "mybenpapi, running a command")

            // asking
            try await Self.tell(app, "b", state: "blocked")
            try await app.waitUntil("the chip is yellow") { state in
                Self.chip(state)["tint"].string == "yellow" && Self.chip(state)["spinner"].bool == false
                    && Self.item(state)["activity"].string == "waiting"
            }
            let asking = try await app.state()
            #expect(Self.chip(asking)["glyph"].string == "questionmark.circle.fill")
            #expect(Self.chip(asking)["tooltip"].string == "mybenpapi — a terminal is waiting for your answer: Do you prefer tea or coffee?")
            #expect(Self.item(asking)["note"].string == "Do you prefer tea or coffee?")
            #expect(Self.shell(asking)["status"]["kind"].string == "question")
            #expect(try await app.element(identifier: "terminal-setup:\(id)")?.label == "mybenpapi, waiting for your answer")
            // it waits although the tab is in front: a question is a state, not a notice
            try await Self.holds(app, for: 2, "a question stays yellow") { Self.chip($0)["tint"].string == "yellow" }
            try await app.screenshot("TM6-chip-waiting")

            // answered, working again, done under the user's eyes: nothing to announce
            try await Self.tell(app, "w", state: "working")
            try await app.waitUntil("spinning again, no tint") { Self.chip($0)["spinner"].bool == true && Self.chip($0)["tint"].string == "" }
            try await Self.tell(app, "d", state: "done")
            try await app.waitUntil("back to nothing") { state in
                Self.item(state)["activity"].string == "idle" && Self.chip(state)["spinner"].bool == false && Self.chip(state)["tint"].string == ""
            }
            try await Self.holds(app, for: 2, "done in the tab in front is never green") { Self.chip($0)["tint"].string == "" }

            // it leaves: the shell has the terminal back
            try await app.type("q")
            try await app.waitUntil(timeout: 10, "the shell is at its prompt") { Self.shell($0)["busy"].string == "" && Self.shell($0)["status"]["state"].string == "" }
            #expect(Self.item(try await app.state())["activity"].string == "idle")
        }
    }

    @Test("Work that ends while another tab is in front turns the chip green — until its tab is opened")
    func finishedStaysGreenUntilTheTabIsOpened() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: T.env) { app in
            let id = try await Self.arrange(app)
            try await Self.startAgent(app)
            // three seconds of work, and the user goes to another tab meanwhile
            try await Self.tell(app, "t", state: "working")
            try await app.key("cmd+t")
            try await app.waitUntil("a second tab showing") { $0.windows[0].tabs.count == 2 && $0.windows[0].tabs[1].isActive }
            try await app.waitUntil("the other tab's footer shows the chip spinning") { Self.chip($0)["spinner"].bool == true }

            try await app.waitUntil(timeout: 12, "the chip is green") { state in
                Self.chip(state)["tint"].string == "green" && Self.chip(state)["spinner"].bool == false
                    && Self.item(state)["activity"].string == "finished"
            }
            let finished = try await app.state()
            #expect(Self.chip(finished)["glyph"].string == "checkmark.circle.fill")
            #expect(Self.chip(finished)["tooltip"].string == "mybenpapi — a terminal has finished")
            #expect(try await app.element(identifier: "terminal-setup:\(id)")?.label == "mybenpapi, finished")
            try await Self.holds(app, for: 3, "it stays green while its tab is not opened") { Self.chip($0)["tint"].string == "green" }
            try await app.screenshot("TM6-chip-finished")

            // the chip leads to its tab (TM7: with no question); there the green is over
            try await app.click(identifier: "terminal-setup:\(id)")
            try await app.waitForNoSheet()
            try await app.waitUntil("the setup's tab is showing") { $0.windows[0].tabs[0].isActive }
            try await app.waitUntil("the green is gone") { Self.chip($0)["tint"].string == "" && Self.item($0)["activity"].string == "idle" }
            // and it does not come back when the user leaves again
            try await app.click(identifier: "tab:1")
            try await app.waitUntil("the plain tab shows") { $0.windows[0].tabs[1].isActive }
            try await Self.holds(app, for: 2, "seen is seen") { Self.chip($0)["tint"].string == "" }
        }
    }

    /// The focused window's tab `index` in the title bar.
    static func tab(_ state: AppState, _ index: Int) -> JSONValue { state.feature("terminalSetups")["tabs"][index] }

    @Test("The tab in the title bar says it too, saved setup or not: a spinner while it works, yellow while it asks, green when it finished behind")
    func theTitleBarTab() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: T.env) { app in
            try await app.setFrame(Setups.big)
            try await app.key("ctrl+`")
            try await app.waitUntil("split right with a terminal") { $0.feature("split")["layout"].string == "right" }
            try await T.waitForPrompt(app, "mybenpapi")
            #expect(try await app.state().feature("terminalSetups")["items"].array.isEmpty, "no setup is saved: there is no chip to say anything")
            try await Self.startAgent(app)
            try await app.waitUntil("the tab has heard that it rests") { Self.tab($0, 0)["activity"].string == "idle" }  // (0.15 s after the terminal)
            try await Self.holds(app, for: 2, "an agent resting at its prompt leaves its tab plain") { state in
                Self.tab(state, 0)["activity"].string == "idle" && Self.tab(state, 0)["spinner"].bool == false && Self.tab(state, 0)["tint"].string == ""
            }

            try await Self.tell(app, "w", state: "working")
            try await app.waitUntil("the tab spins") { Self.tab($0, 0)["spinner"].bool == true && Self.tab($0, 0)["tint"].string == "" }
            #expect(try await app.element(identifier: "tab:0")?.label.hasSuffix(", A terminal is running a command") == true)

            try await Self.tell(app, "b", state: "blocked")
            try await app.waitUntil("the tab is yellow, also while it is the one in front") { state in
                Self.tab(state, 0)["tint"].string == "yellow" && Self.tab(state, 0)["spinner"].bool == false
            }
            let asking = Self.tab(try await app.state(), 0)
            #expect(asking["glyph"].string == "questionmark.circle.fill")
            #expect(asking["tooltip"].string?.contains("A terminal is waiting for your answer: Do you prefer tea or coffee?") == true)
            #expect(try await app.element(identifier: "tab:0")?.label.hasSuffix(", A terminal is waiting for your answer") == true)
            try await app.screenshot("TM6-tab-waiting")

            // three seconds of work, and the user goes to another tab meanwhile
            try await Self.tell(app, "t", state: "working")
            try await app.key("cmd+t")
            try await app.waitUntil("a second tab showing") { $0.windows[0].tabs.count == 2 && $0.windows[0].tabs[1].isActive }
            try await app.waitUntil(timeout: 12, "the tab behind is green") { state in
                Self.tab(state, 0)["tint"].string == "green" && Self.tab(state, 0)["spinner"].bool == false
            }
            #expect(Self.tab(try await app.state(), 0)["glyph"].string == "checkmark.circle.fill")
            #expect(Self.tab(try await app.state(), 1)["activity"].string == "idle", "the plain tab says nothing")
            try await Self.holds(app, for: 3, "it stays green while its tab is not opened") { Self.tab($0, 0)["tint"].string == "green" }
            try await app.screenshot("TM6-tab-finished")

            // opening the tab is seeing it
            try await app.click(identifier: "tab:0")
            try await app.waitUntil("the terminal's tab is showing") { $0.windows[0].tabs[0].isActive }
            try await app.waitUntil("the green is gone") { Self.tab($0, 0)["tint"].string == "" && Self.tab($0, 0)["activity"].string == "idle" }
            try await app.click(identifier: "tab:1")
            try await app.waitUntil("the plain tab shows") { $0.windows[0].tabs[1].isActive }
            try await Self.holds(app, for: 2, "seen is seen") { Self.tab($0, 0)["tint"].string == "" }
        }
    }

    @Test("A question asked in a tab behind turns the chip yellow in the tab in front, and stays until it is answered")
    func aQuestionInATabBehind() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: T.env) { app in
            _ = try await Self.arrange(app)
            try await Self.startAgent(app)
            try await Self.tell(app, "b", state: "blocked")
            try await app.key("cmd+t")
            try await app.waitUntil("a second tab showing") { $0.windows[0].tabs.count == 2 && $0.windows[0].tabs[1].isActive }
            try await app.waitUntil("yellow in the other tab's footer") { Self.chip($0)["tint"].string == "yellow" }
            // opening its tab does not answer the question
            try await app.click(identifier: "tab:0")
            try await app.waitUntil("the setup's tab shows") { $0.windows[0].tabs[0].isActive }
            try await Self.holds(app, for: 2, "still yellow: nobody answered") { Self.chip($0)["tint"].string == "yellow" }
        }
    }

    // MARK: programs that report nothing

    @Test("A plain command spins while it runs, and is green when it ends behind the user's back")
    func aCommandThatEndsUnseen() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: T.env) { app in
            _ = try await Self.arrange(app)
            try await T.run(app, "sleep 5")
            try await app.waitUntil("the chip spins") { Self.chip($0)["spinner"].bool == true }
            try await app.key("cmd+t")
            try await app.waitUntil("a second tab showing") { $0.windows[0].tabs.count == 2 && $0.windows[0].tabs[1].isActive }
            try await app.waitUntil(timeout: 15, "green when sleep is over") { Self.chip($0)["tint"].string == "green" && Self.chip($0)["spinner"].bool == false }
            try await app.click(identifier: "tab:0")
            try await app.waitUntil("the setup's tab shows") { $0.windows[0].tabs[0].isActive }
            try await app.waitUntil("seen") { Self.chip($0)["tint"].string == "" && Self.item($0)["activity"].string == "idle" }
        }
    }

    @Test("A dev server spins while it builds and rests while it waits for requests, in the chip and in its tab; a rebuild spins again")
    func aDevServerThatWaits() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let project = "Projects/mybenpapi"
        try await SuperExplorerApp.withApp(startPath: home.path(project), home: home.path, env: T.env) { app in
            _ = try await Self.arrange(app)
            try await T.run(app, "zsh ~/tools/server.zsh")
            try await app.waitUntil("it spins while it builds") { Self.chip($0)["spinner"].bool == true && Self.tab($0, 0)["spinner"].bool == true }
            try await Self.waitForText(app, "listening on 4200")
            try await app.waitUntil(timeout: 16, "it rests: no spinner, and nothing to announce") { state in
                Self.chip(state)["spinner"].bool == false && Self.chip(state)["tint"].string == "" && Self.item(state)["activity"].string == "idle"
                    && Self.tab(state, 0)["spinner"].bool == false && Self.tab(state, 0)["tint"].string == ""
            }
            // …but it runs: closing its terminal still asks first
            #expect(Self.shell(try await app.state())["busy"].string?.contains("server.zsh") == true)
            try await SplitViewTests.shot(app, "X28-server-at-rest")

            // a request is a line in its log, not work
            try home.write("\(project)/request", "x")
            try await Self.waitForText(app, "GET / 200")
            try await Self.holds(app, for: 3, "a request does not wake the spinner") { state in
                Self.chip(state)["spinner"].bool == false && Self.tab(state, 0)["spinner"].bool == false
            }

            try home.write("\(project)/rebuild", "x")
            try await app.waitUntil(timeout: 8, "it spins while it builds again") { Self.chip($0)["spinner"].bool == true && Self.tab($0, 0)["spinner"].bool == true }
            try await Self.waitForText(app, "built again")
            try await app.waitUntil(timeout: 16, "and rests again") { Self.chip($0)["spinner"].bool == false && Self.tab($0, 0)["spinner"].bool == false }

            // it ends while another tab is in front: that is worth a green chip, however quiet it was
            try await app.key("cmd+t")
            try await app.waitUntil("a second tab showing") { $0.windows[0].tabs.count == 2 && $0.windows[0].tabs[1].isActive }
            try home.write("\(project)/stop", "x")
            try await app.waitUntil(timeout: 10, "green when it ended") { Self.chip($0)["tint"].string == "green" && Self.chip($0)["spinner"].bool == false }
        }
    }

    @Test("A program that takes the keys and sits there (an editor, a pager) does not spin; it does while it prints on its own")
    func aQuietScreenProgram() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: T.env) { app in
            _ = try await Self.arrange(app)
            try await T.run(app, "zsh ~/tools/quiet.zsh")
            try await Self.waitForText(app, "quiet ready")
            #expect(Self.shell(try await app.state())["busy"].string?.contains("quiet.zsh") == true)
            try await Self.holds(app, for: 3, "a program that only waits for keys never spins") { state in
                Self.chip(state)["spinner"].bool == false && Self.chip(state)["tint"].string == "" && Self.item(state)["activity"].string == "idle"
            }
            // four seconds of dots
            try await app.type("s")
            try await app.waitUntil(timeout: 8, "it spins while it prints") { Self.chip($0)["spinner"].bool == true }
            try await Self.waitForText(app, "quiet again")
            try await app.waitUntil(timeout: 8, "quiet again: no spinner, and nothing to announce in the tab in front") { state in
                Self.chip(state)["spinner"].bool == false && Self.chip(state)["tint"].string == "" && Self.item(state)["activity"].string == "idle"
            }
            try await app.type("q")
            try await app.waitUntil(timeout: 10, "the shell is back") { Self.shell($0)["busy"].string == "" }
        }
    }

    // MARK: a terminal is not to be talked into things

    @Test("The status query is answered only for a program that has the terminal — printing it at the prompt leaves the command line alone")
    func theQueryAtThePromptIsNotAnswered() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/mybenpapi"), home: home.path, env: T.env) { app in
            _ = try await Self.arrange(app)
            // `printf` is the shell's own: nothing but the shell has the terminal
            try await T.run(app, #"printf '\033]7501;?\033\\'; echo marker-$((6*7))"#)
            try await Self.waitForText(app, "marker-42")
            try await app.waitUntil("back at the prompt") { Self.shell($0)["atPrompt"].bool == true }
            let state = try await app.state()
            #expect(Self.shell(state)["status"]["replies"].int == 0)
            let lastLine = Self.shell(state)["text"].string?.split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            #expect(lastLine == "se mybenpapi %", "nothing was typed onto the command line: \(lastLine)")
        }
    }
}
