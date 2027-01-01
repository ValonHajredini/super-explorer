import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("TM12 · What a saved setup starts again")
struct ShellProgramTests {
    static let id = "bfd74af3-5486-4517-8913-ed35452d9c67"

    @Test(arguments: [
        ("ng s", "ng s"), ("ng serve --port 4300", "ng serve --port 4300"), ("npm start", "npm start"), ("npm run dev", "npm run dev"),
        ("pnpm --filter web dev", "pnpm --filter web dev"), ("yarn start:web", "yarn start:web"), ("PORT=4201 npx ng s", "PORT=4201 npx ng s"),
        ("cd app && ng s", "ng s"), ("php artisan serve", "php artisan serve"), ("vite", "vite"), ("docker compose up", "docker compose up"),
    ])
    func servers(line: String, kept: String) { #expect(ShellProgram.server(line: line) == .server(kept)) }

    @Test(arguments: [
        "rm -rf build", "make deploy", "npm run deploy", "npm run start:deploy", "npm install", "npm publish", "ng build", "vite build", "git push",
        "sleep 600", "ng s; rm -rf x", "ng s && rm x", "rm x && ng s", "ng s | tee log", "ng s > log", "ng s $(rm x)", "ng s `rm x`", "ng s &",
        "ng s\nrm x", "sudo ng s", "", "./deploy.sh", "ng s " + String(repeating: "x", count: 200),
    ])
    func nothingElse(line: String) { #expect(ShellProgram.server(line: line) == nil) }

    @Test func claude() {
        let started = ShellProgram.agent(arguments: ["claude", "--chrome", "--dangerously-skip-permissions", "--model", "opus", "fix the bug"])
        #expect(started == .agent(.claude, conversation: nil, options: ["--chrome", "--dangerously-skip-permissions", "--model", "opus"]))
        let resumed = ShellProgram.agent(arguments: ["/opt/bin/claude", "--resume", Self.id, "--chrome"])
        #expect(resumed?.commandLine() == "claude --resume \(Self.id) --chrome", "the prompt is not said again, the conversation is kept once")
        #expect(resumed?.commandLine(resumes: false) == "claude --chrome")
        #expect(ShellProgram.agent(arguments: ["claude", "-p", "hi"]) == nil && ShellProgram.agent(arguments: ["claude", "mcp", "list"]) == nil)
        #expect(ShellProgram.agent(arguments: ["vim", "claude"]) == nil)
        let odd = ShellProgram.agent(arguments: ["claude", "--add-dir", "/a b/it's; rm x"])
        #expect(odd?.commandLine() == #"claude --add-dir '/a b/it'\''s; rm x'"#)
    }

    @Test func codex() {
        let codex = ShellProgram.agent(arguments: ["node", "/x/bin/codex", "resume", Self.id, "--search", "-m", "gpt"])
        #expect(codex?.commandLine() == "codex resume \(Self.id) --search -m gpt")
        #expect(ShellProgram.agent(arguments: ["codex", "exec", "x"]) == nil)
        func line(_ cwd: String, _ by: String) -> Data {
            Data(#"{"type":"session_meta","payload":{"id":"\#(Self.id)","cwd":"\#(cwd)","originator":"\#(by)"}}"#.utf8)
        }
        #expect(CodexRecord.conversation(firstLine: line("/p", "codex_cli_rs"), folder: "/p") == Self.id)
        #expect(CodexRecord.conversation(firstLine: line("/q", "codex_cli_rs"), folder: "/p") == nil)
        #expect(CodexRecord.conversation(firstLine: line("/p", "codex_exec"), folder: "/p") == nil)
    }

    @Test("A saved pane keeps them in order; a command somebody wrote into the file is dropped, alone")
    func file() throws {
        var pane = SessionPane(path: "/p", viewMode: PaneViewMode.terminal)
        pane.programs = [.server("ng s"), nil, .agent(.claude, conversation: Self.id, options: ["--chrome"])]
        let data = try JSONEncoder().encode(pane)
        #expect(try JSONDecoder().decode(SessionPane.self, from: data) == pane)
        let edited = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "ng s", with: "rm -rf x")
        #expect(try JSONDecoder().decode(SessionPane.self, from: Data(edited.utf8)).programs == [nil, nil, pane.programs![2]])
        #expect(PaneState(restoring: pane).programs.values.contains(.server("ng s")))
    }

    @Test("A server that stopped is still the setup's, until the setup is saved without it")
    func remember() throws {
        let tab = try #require(TabState(restoring: SessionTab(layout: "single", activePane: 0, panes: [SessionPane(path: "/p", viewMode: PaneViewMode.terminal)])))
        var setups = TerminalSetups()
        let made = setups.add(name: "x", tab: tab)
        let id = try #require(made).id
        var running = tab.setupSnapshot
        running.panes[0].programs = [.server("ng s")]
        let changed1 = setups.remember(id: id, running: running, forgets: false)
        #expect(changed1)
        let changed2 = setups.remember(id: id, running: running.withoutPrograms(), forgets: false)
        #expect(!changed2)
        #expect(setups.setup(id: id)?.tab.programs == [.server("ng s")])
        let changed3 = setups.remember(id: id, running: running.withoutPrograms(), forgets: true)
        #expect(changed3)
        #expect(setups.setup(id: id)?.tab.programs == [])
    }
}
