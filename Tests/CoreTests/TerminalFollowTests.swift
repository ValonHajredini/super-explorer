import Foundation
import Testing

@testable import SuperExplorerCore

private func u(_ p: String) -> URL { PathUtil.url(p) }

/// One tab: one pane per letter ("f" = file pane in /p<i>, "t" = terminal in /t<i>).
private func tab(_ kinds: String, partners: [Int: Int] = [:], active: Int = 0) -> TabState {
    var panes = kinds.enumerated().map { i, kind in
        kind == "t" ? PaneState.terminal(in: u("/t\(i)")) : PaneState(path: u("/p\(i)"))
    }
    for (terminal, partner) in partners { panes[terminal].partner = panes[partner].id }
    return TabState(panes: panes, activePaneID: panes[active].id, layout: TabLayout.fitting(paneCount: panes.count, preferring: .single))
}

private func followed(_ tab: TabState) -> [Int?] {
    tab.terminalPanes.map { terminal in tab.followTarget(of: terminal.id).flatMap { id in tab.panes.firstIndex { $0.id == id } } }
}

@Suite("Terminal follow: which file pane a terminal belongs to (TM2)")
struct TerminalPartnerTests {
    @Test func thePartnerWinsElseTheNearestFreeFilePane() {
        #expect(followed(tab("fft", partners: [2: 0])) == [0])
        #expect(followed(tab("fft")) == [1], "no partner: the nearest before it")
        #expect(followed(tab("tff")) == [1], "nothing before: the first after")
    }

    @Test func twoTerminalsNeverFollowOnePane() {
        // the second terminal's partner is gone (or it never had one): pane 0 is taken
        #expect(followed(tab("ftt", partners: [1: 0])) == [0, nil])
        #expect(followed(tab("fftt", partners: [2: 1])) == [1, 0])
    }

    @Test func aPartnerThatIsNoFilePaneDoesNotCount() {
        // a terminal as a partner is none: both look for a file pane, the first gets the only one
        #expect(followed(tab("ftt", partners: [2: 1])) == [0, nil])
        // neither has a partner: still one pane each, and a partner is served before a terminal that has none
        #expect(followed(tab("fftt")) == [1, 0])
        #expect(followed(tab("ftt")) == [0, nil])
        #expect(followed(tab("fftt", partners: [3: 1])) == [0, 1])
        var t = tab("ft", partners: [1: 0])
        t.closePane(t.panes[0].id)
        #expect(followed(t) == [nil])
    }

    @Test func theSidebarOfATerminalMeansThePaneItFollows() {
        let t = tab("fft", partners: [2: 0])
        #expect(t.filePane(near: t.panes[2].id) == t.panes[0].id)
        #expect(t.terminal(following: t.panes[0].id) == t.panes[2].id)
        #expect(t.terminal(following: t.panes[1].id) == nil)
    }

    @Test func openingGivesTheNewTerminalThePaneItCameFrom() throws {
        var s = BrowserState(startPath: u("/work"))
        let files = s.activePane.id
        let openedMaybe = s.openTerminal(in: u("/work"), from: files)
        let first = try #require(openedMaybe).id
        #expect(s.pane(first)?.partner == files)
        // a second one opened from the same pane does not steal it
        let secondMaybe = s.openTerminal(in: u("/other"), from: files)
        let second = try #require(secondMaybe).id
        #expect(second != first && s.pane(second)?.partner == nil)
        #expect(s.activeTab.followTarget(of: second) == nil)
        #expect(s.activeTab.followTarget(of: first) == files)
    }

    @Test func aFilePaneWithATerminalIsNotTurnedIntoAnother() throws {
        // f t f, the terminal follows the first: opening from the third takes neither of them
        var s = BrowserState(tab: tab("ftf", partners: [1: 0], active: 2))
        let ids = s.activeTab.panes.map(\.id)
        let openedMaybe = s.openTerminal(in: u("/work"), from: ids[2])
        let opened = try #require(openedMaybe)
        #expect(s.activeTab.panes.count == 4 && opened.change.added == [opened.id])
        #expect(s.pane(ids[0])?.listsFolder == true)
    }

    @Test func openInNewPaneGrowsTheTabFirst() throws {
        var s = BrowserState(tab: tab("ff"))
        let ids = s.activeTab.panes.map(\.id)
        let openedMaybe = s.openNewTerminal(in: u("/p0"), from: ids[0])
        let opened = try #require(openedMaybe)
        #expect(s.activeTab.panes.count == 3 && opened.change.added == [opened.id])
        #expect(s.pane(opened.id)?.partner == ids[0])
        // the same folder again: still another terminal, unlike "Open Terminal Here"
        let againMaybe = s.openNewTerminal(in: u("/p0"), from: ids[0])
        let again = try #require(againMaybe)
        #expect(again.id != opened.id && s.activeTab.terminalPanes.count == 2)
    }

    @Test func thePartnerComesBackWithTheSession() throws {
        let saved = tab("fft", partners: [2: 0]).sessionSnapshot
        #expect(saved.panes.map(\.partner) == [nil, nil, 0])
        let data = try JSONEncoder().encode(saved)
        let restored = try #require(TabState(restoring: try JSONDecoder().decode(SessionTab.self, from: data)))
        #expect(restored.panes[2].partner == restored.panes[0].id)
    }

    @Test func onlyTheTerminalsASmallerLayoutLetsGo() {
        var t = tab("ftft", active: 0)
        #expect(t.terminalsEnded(by: .single) == [t.panes[1].id, t.panes[3].id])
        #expect(t.terminalsEnded(by: .right) == [t.panes[3].id])
        #expect(t.terminalsEnded(by: .quad).isEmpty)
        t.activePaneID = t.panes[3].id
        #expect(t.terminalsEnded(by: .right) == [t.panes[1].id], "the active one is kept")
    }
}

@Suite("Terminal follow: who moves (TM2)")
struct TerminalFollowStateTests {
    private let pane = PaneID()

    private func start() -> TerminalFollow {
        var follow = TerminalFollow(shellFolder: "/a")
        let first = follow.paneShows(pane, folder: "/a", follow: true)
        #expect(first == nil)
        return follow
    }

    @Test func aTypedCdMovesThePaneOnceAndItsMoveIsNotSentBack() {
        var f = start()
        let got2 = f.shellMoved(to: "/a/b", paneIsAt: "/a", follow: true, userActed: true)
        #expect(got2)
        let got3 = f.shellMoved(to: "/a/b", paneIsAt: "/a/b", follow: true, userActed: true)
        #expect(!got3)
        let got4 = f.paneShows(pane, folder: "/a/b", follow: true)
        #expect(got4 == nil)
    }

    @Test func thePaneMovingAsksTheShellAndItsArrivalMovesNothing() {
        var f = start()
        let got5 = f.paneShows(pane, folder: "/a/b", follow: true)
        #expect(got5 == "/a/b")
        f.asked("/a/b")
        let got6 = f.shellMoved(to: "/a/b", paneIsAt: "/a/b", follow: true, userActed: true)
        #expect(!got6)
        #expect(f.requested == nil)
    }

    @Test func theStartupFilesMoveNothing() {
        var f = start()
        let got7 = f.shellMoved(to: "/elsewhere", paneIsAt: "/a", follow: true, userActed: false)
        #expect(!got7)
        #expect(f.shellFolder == "/elsewhere")
    }

    @Test func switchedOffNothingMovesAndSwitchingOnDoesNotCatchUp() {
        var f = start()
        let got8 = f.paneShows(pane, folder: "/a/b", follow: false)
        #expect(got8 == nil)
        let got9 = f.shellMoved(to: "/c", paneIsAt: "/a/b", follow: false, userActed: true)
        #expect(!got9)
        let got10 = f.paneShows(pane, folder: "/a/b", follow: true)
        #expect(got10 == nil, "the same folder again is no move")
    }

    @Test func anotherPaneTakingOverIsNotAMove() {
        var f = start()
        let got11 = f.paneShows(PaneID(), folder: "/z", follow: true)
        #expect(got11 == nil)
        let got12 = f.paneShows(nil, folder: nil, follow: true)
        #expect(got12 == nil)
    }

    @Test func movesWhileARequestIsOnItsWayEndUpAtTheLast() {
        var f = start()
        let got13 = f.paneShows(pane, folder: "/b", follow: true)
        #expect(got13 == "/b")
        f.asked("/b")
        let got14 = f.paneShows(pane, folder: "/c", follow: true)
        #expect(got14 == "/c")
        f.askLater("/c")
        // the first arrives: the pane stays where the user put it
        let got15 = f.shellMoved(to: "/b", paneIsAt: "/c", follow: true, userActed: true)
        #expect(!got15)
        let got16 = f.takePending()
        #expect(got16 == "/c")
    }

    @Test func goingBackBeforeTheRequestArrivedIsStillSent() {
        var f = start()
        let got17 = f.paneShows(pane, folder: "/b", follow: true)
        #expect(got17 == "/b")
        f.asked("/b")
        let got18 = f.paneShows(pane, folder: "/a", follow: true)
        #expect(got18 == "/a")
    }

    @Test func aRefusedRequestIsNotMadeUpFor() {
        var f = start()
        _ = f.paneShows(pane, folder: "/b", follow: true)
        f.asked("/b")
        f.refused()
        let got19 = f.takePending()
        #expect(got19 == nil && f.shellFolder == "/a")
    }

    @Test func theShellsFolderIsSpelledAsTheAppSpellsIt() {
        // /link/... stands for /real/...
        let real: (URL) -> String = { $0.path.replacingOccurrences(of: "/link", with: "/real") }
        func spelled(_ cwd: String) -> String {
            TerminalFolder.spelled(cwd: cwd, known: [u("/link/work/app"), u("/home/me")], realPath: real).path
        }
        #expect(spelled("/real/work/app") == "/link/work/app")
        #expect(spelled("/real/work/app/src/x") == "/link/work/app/src/x")
        #expect(spelled("/real/work") == "/link/work", "an ancestor (cd ..)")
        #expect(spelled("/real/work/other") == "/link/work/other")
        #expect(spelled("/opt/tool") == "/opt/tool")
    }
}

@Suite("Shell integration: the marks, the request and the scripts (TM2)")
struct ShellIntegrationTests {
    @Test func onlyTheShellsOwnSecretCounts() {
        #expect(ShellIntegration.mark("s1;P", secret: "s1") == .prompt)
        #expect(ShellIntegration.mark("s1;R", secret: "s1") == .refused)
        #expect(ShellIntegration.mark("s1;C;npm%20run%20dev%3B%20x", secret: "s1") == .command("npm run dev; x"))
        #expect(ShellIntegration.mark("other;P", secret: "s1") == nil)
        #expect(ShellIntegration.mark("P", secret: "s1") == nil)
        #expect(ShellIntegration.mark(";P", secret: "") == nil)
    }

    @Test func zshIsGivenAKeyAndBashALine() throws {
        #expect(ShellIntegration.request(folder: "/a b", kind: .zsh) == Array("\u{1B}[5733~/a b\u{1B}[201~".utf8))
        #expect(ShellIntegration.request(folder: "/a b", kind: .bash) == Array("\u{15} cd -- '/a b'\r".utf8))
        #expect(ShellIntegration.request(folder: "/a\nrm -rf ~", kind: .zsh) == nil)
        #expect(ShellIntegration.request(folder: "relative", kind: .bash) == nil)
    }

    @Test(arguments: [
        "/tmp/plain name", "/tmp/it's", "/tmp/x\"; echo pwned; \"", "/tmp/$(echo pwned)", "/tmp/`echo pwned`", "/tmp/a!b", "/tmp/Ünïcode ✓",
        "/tmp/back\\slash", "/tmp/a;b&c|d",
    ])
    func aFolderNameIsOneWordWhateverItHolds(_ folder: String) throws {
        let word = ShellIntegration.word(folder)
        let bash = Process()
        bash.executableURL = URL(fileURLWithPath: "/bin/bash")
        bash.arguments = ["--noprofile", "--norc", "-c", "printf '%s' \(word)"]
        let out = Pipe()
        bash.standardOutput = out
        try bash.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        bash.waitUntilExit()
        #expect(String(decoding: data, as: UTF8.self) == folder)
        // nothing of a hostile name stands in the line as itself: inside a quote the user left open it cannot close it
        #expect(word.unicodeScalars.allSatisfy { $0.isASCII }, "a line editor reads other bytes as meta keys in a C locale")
        if !word.hasPrefix("'") { #expect(!word.dropFirst(2).dropLast().contains { "'\"`$;&|!()".contains($0) }) }
    }

    @Test func eachShellGetsItsHooks() {
        let zsh = ShellIntegration.setup(shell: "/bin/zsh", root: "/r", userZDOTDIR: "/me/zsh", secret: "s")
        #expect(zsh?.argv == ["-zsh"])
        #expect(zsh?.environment == ["ZDOTDIR": "/r/zsh", "SUPEREXPLORER_SECRET": "s", "SUPEREXPLORER_ZDOTDIR": "/me/zsh"])
        let bash = ShellIntegration.setup(shell: "/opt/homebrew/bin/bash", root: "/r", userZDOTDIR: nil, secret: "s")
        #expect(bash?.argv == ["bash", "--rcfile", "/r/bash/bashrc", "-i"])
        #expect(ShellIntegration.setup(shell: "/opt/homebrew/bin/fish", root: "/r", userZDOTDIR: nil, secret: "s") == nil)
    }

    @Test func theScriptsAreWrittenForTheUserAloneAndLinksAreReplaced() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("se-hooks-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("shell-integration")
        try ShellIntegration.write(to: root)
        let hooks = root.appendingPathComponent("zsh/hooks.zsh")
        let victim = base.appendingPathComponent("victim")
        try Data("mine".utf8).write(to: victim)
        try FileManager.default.removeItem(at: hooks)
        try FileManager.default.createSymbolicLink(at: hooks, withDestinationURL: victim)
        try ShellIntegration.write(to: root)
        #expect(try String(contentsOf: victim, encoding: .utf8) == "mine")
        let attributes = try FileManager.default.attributesOfItem(atPath: hooks.path)
        #expect(attributes[.type] as? FileAttributeType == .typeRegular)
        #expect(attributes[.posixPermissions] as? Int == 0o600)
        let folder = try FileManager.default.attributesOfItem(atPath: root.path)
        #expect(folder[.posixPermissions] as? Int == 0o700)
    }
}

@Suite("Closing a busy terminal: the words (TM2)")
struct CloseTerminalQuestionTests {
    @Test func oneAndSeveral() {
        let one = [BusyTerminal(command: "npm run dev", folder: "Projects")]
        #expect(CloseTerminalQuestion.title(one) == "Close the terminal?")
        #expect(CloseTerminalQuestion.message(one) == "“npm run dev” is still running in Projects.")
        let two = one + [BusyTerminal(command: "sleep 3", folder: "app")]
        #expect(CloseTerminalQuestion.title(two) == "Close the terminals?")
        #expect(
            CloseTerminalQuestion.message(two)
                == "2 terminals are still running commands.\n\n“npm run dev” in Projects\n“sleep 3” in app")
    }

    @Test func aLongCommandIsOneShortLine() {
        let long = CloseTerminalQuestion.shortened("echo\n" + String(repeating: "x", count: 200))
        #expect(long.hasPrefix("echo xxx") && long.hasSuffix("…") && long.count == CloseTerminalQuestion.commandLimit)
    }

    @Test func theArgumentsOfAProcess() {
        var data: [UInt8] = [2, 0, 0, 0]
        data += Array("/bin/sleep".utf8) + [0, 0, 0]
        data += Array("/bin/sleep".utf8) + [0] + Array("30".utf8) + [0] + Array("HOME=/x".utf8) + [0]
        #expect(ProcessArguments.parse(data) == ["/bin/sleep", "30"])
        #expect(ProcessArguments.commandLine(ProcessArguments.parse(data)) == "sleep 30")
        #expect(ProcessArguments.parse([1, 0]) == [] && ProcessArguments.commandLine([]) == nil)
    }

    @Test func quitAsksUnlessATestSaysNot() {
        #expect(AppEnvironment(env: [:]).confirmsQuit)
        #expect(!AppEnvironment(env: ["SE_E2E": "1"]).confirmsQuit)
        #expect(AppEnvironment(env: ["SE_E2E": "1", "SE_E2E_CONFIRM_QUIT": "1"]).confirmsQuit)
    }
}
