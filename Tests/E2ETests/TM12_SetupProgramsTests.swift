import E2EKit
import Foundation
import Testing

/// TM12 — a saved setup with a dev server and Claude Code comes back with both running, Claude in the conversation it was in. `ng` and
/// `claude` are stand-ins in the fixture home; the stand-in Claude keeps the records the real one does (`~/.claude/sessions/<pid>.json`).
@Suite("TM12 · A setup starts its server and its agent again", .serialized)
struct SetupProgramsTests {
    typealias T = TerminalPaneE2ETests
    typealias S = TerminalSplitE2ETests
    typealias U = TerminalSetupsE2ETests

    static let claude = """
        #!/bin/zsh
        id=$(uuidgen | tr A-Z a-z)
        [[ $1 == --resume ]] && id=$2
        mkdir -p ~/.claude/sessions ~/.claude/projects/p
        print -r -- "{\\"pid\\":$$,\\"sessionId\\":\\"$id\\"}" > ~/.claude/sessions/$$.json
        : >> ~/.claude/projects/p/$id.jsonl
        trap 'trap "" HUP; [[ -f ~/slow ]] && sleep 8; rm -f ~/.claude/sessions/$$.json; exit 0' HUP TERM INT
        print -r -- "$id $*" >> ~/claude.log
        print "claude is here"
        while true; do sleep 0.2; done
        """

    static func makeHome() throws -> Fixture {
        let home = try Fixture.makeHome([
            ".zshrc": .file(T.zshrc + "\nexport PATH=$HOME/bin:$PATH\n"),
            "bin/ng": .file("#!/bin/zsh\nprint \"serving $*\"\nwhile true; do sleep 0.2; done\n"),
            "bin/claude": .file(claude + "\n"),
            "Projects/mybenpapi/README.md": "# mybenpapi",
        ])
        for tool in ["ng", "claude"] {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.path("bin/\(tool)"))
        }
        return home
    }

    static func programs(_ state: AppState) -> [String] {
        state.feature("terminalSetups")["items"].array.first?["programs"].array.compactMap(\.string) ?? []
    }

    static func shows(_ state: AppState, _ text: String) -> Bool {
        state.feature("terminal")["terminals"].array.contains { $0["text"].string?.contains(text) == true }
    }

    /// A line for every start of the stand-in Claude: its conversation and its arguments.
    static func log(_ home: Fixture) -> [String] {
        ((try? String(contentsOfFile: home.path("claude.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    /// Files beside two shells: `ng s` in the first, Claude in the second. Returns the conversation.
    static func arrange(_ app: SuperExplorerApp, home: Fixture) async throws -> String {
        try await app.setFrame(U.big)
        try await app.key("ctrl+`")
        try await T.waitForPrompt(app, "mybenpapi")
        try await T.run(app, "ng s")
        try await app.waitUntil("the server runs") { shows($0, "serving s") }
        try await S.splitPane(app, "ctrl+cmd+\\", expecting: 2)
        try await T.run(app, "claude --chrome")
        try await app.waitUntil("claude runs") { shows($0, "claude is here") }
        let id = String(try #require(log(home).first).prefix(36))
        try #require(UUID(uuidString: id) != nil)
        return id
    }

    @Test("Saved, quit, reopened: both run again, and again after the window was closed and the chip clicked")
    func quitAndReopen() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let data = try Fixture.make([:])
        defer { data.delete() }
        let project = home.path("Projects/mybenpapi")
        let first = try await SuperExplorerApp.launch(startPath: project, home: home.path, userData: data.path, env: T.env)
        let id: String
        do {
            id = try await Self.arrange(first, home: home)
            try await U.save(first)
            try await first.waitUntil("the setup knows both") { Self.programs($0) == ["ng s", "claude --resume \(id) --chrome"] }
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()

        try await SuperExplorerApp.withApp(startPath: project, home: home.path, userData: data.path, env: T.env) { app in
            try await app.waitUntil(timeout: 25, "both run again") {
                Self.shows($0, "serving s") && Self.shows($0, "claude is here")
            }
            #expect(Self.log(home) == ["\(id) --chrome", "\(id) --resume \(id) --chrome"], "the same conversation, the same options")
            try await app.screenshot("TM12-setup-programs")

            // both are stopped and the window goes: the setup is open nowhere, and its chip starts them again
            for _ in 0..<2 {
                try await app.key("ctrl+c")
                try await app.key("ctrl+cmd+]")
            }
            try await app.waitUntil("nothing runs") { state in
                state.feature("terminal")["terminals"].array.allSatisfy { ($0["busy"].string ?? "") == "" }
            }
            try await app.key("cmd+n")
            try await app.waitUntil("a second window") { $0.windows.count == 2 }
            try await app.key("cmd+w", window: 0)
            try await app.waitUntil("the first window is gone") { $0.windows.count == 1 }
            let chip = try await U.chipID(app, "mybenpapi")
            try await app.click(identifier: "terminal-setup:\(chip)")
            _ = try await app.waitForSheetElement(timeout: 8, "the question") { $0.identifier == "terminal-setup.open-tab" }
            #expect(try await U.question(app)["message"].string?.contains("starts ng s and Claude Code again") == true)
            try await app.click(identifier: "terminal-setup.open-tab")
            try await app.waitUntil(timeout: 25, "the chip starts both") { Self.shows($0, "serving s") && Self.shows($0, "claude is here") }
            #expect(Self.log(home).last == "\(id) --resume \(id) --chrome")

            // a second copy beside the running one starts nothing
            let lines = try #require(try await app.contextMenu(identifier: "terminal-setup:\(chip)"))
            _ = try await app.contextMenu(identifier: "terminal-setup:\(chip)", pick: try #require(lines.firstIndex(of: "Open in New Tab")))
            try await app.waitUntil(timeout: 25, "a second copy") { $0.feature("terminalSetups")["items"].array.first?["openCount"].int == 2 }
            try await U.waitForShells(app, 2, tab: 2)
            try await Task.sleep(for: .seconds(2))
            #expect(try await U.shells(app, tab: 2).allSatisfy { ($0["busy"].string ?? "") == "" })
        }
    }

    @Test("TM13: a tab that is no setup brings Claude back in its conversation, also when the old one is slow to leave; not its server")
    func claudeInAnyTab() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let data = try Fixture.make([:])
        defer { data.delete() }
        let project = home.path("Projects/mybenpapi")
        try home.write("slow", "")  // leaves eight seconds after it is hung up, as one whose hooks still run
        let first = try await SuperExplorerApp.launch(startPath: project, home: home.path, userData: data.path, env: T.env)
        let id: String
        do {
            id = try await Self.arrange(first, home: home)
            // kept without a quit, too: a crash brings it back
            let file = data.path("settings/session.json")
            let deadline = ContinuousClock.now + .seconds(15)
            while (try? String(contentsOfFile: file, encoding: .utf8))?.contains(id) != true, .now < deadline {
                try await Task.sleep(for: .milliseconds(200))
            }
            #expect(try String(contentsOfFile: file, encoding: .utf8).contains(id))
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()

        try await SuperExplorerApp.withApp(startPath: project, home: home.path, userData: data.path, env: T.env) { app in
            try await app.waitUntil(timeout: 40, "Claude is back") { Self.shows($0, "claude is here") }
            #expect(Self.log(home) == ["\(id) --chrome", "\(id) --resume \(id) --chrome"], "the same conversation, the same options")
            #expect(!Self.shows(try await app.state(), "serving s"), "a server belongs to a saved setup")
        }
    }

    @Test("Any other command that runs at the quit is not run again")
    func otherCommandsStayAway() async throws {
        let home = try Self.makeHome()
        defer { home.delete() }
        let data = try Fixture.make([:])
        defer { data.delete() }
        let project = home.path("Projects/mybenpapi")
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, userData: data.path, env: T.env) { app in
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "mybenpapi")
            try await U.save(app)
            try await T.run(app, "sleep 300")
            try await U.waitForBusyShell(app, "sleep 300")
        }
        try await SuperExplorerApp.withApp(startPath: project, home: home.path, userData: data.path, env: T.env) { app in
            try await app.waitUntil(timeout: 25, "a prompt") { Self.shows($0, " %") }
            try await Task.sleep(for: .seconds(2))
            #expect(try await app.state().feature("terminal")["terminals"].array.allSatisfy { ($0["busy"].string ?? "") == "" })
        }
    }
}
