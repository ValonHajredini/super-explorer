import Foundation
import Testing

@testable import SuperExplorerCore

private func u(_ p: String) -> URL { PathUtil.url(p) }

/// A state of one tab: one pane per letter ("f" = file pane in /p<i>, "t" = terminal in /t<i>), the pane at `active` active.
private func state(_ kinds: String, active: Int = 0, layout: TabLayout? = nil) -> BrowserState {
    let panes = kinds.enumerated().map { i, kind in
        kind == "t" ? PaneState.terminal(in: u("/t\(i)")) : PaneState(path: u("/p\(i)"), viewMode: "icons")
    }
    let fitted = layout ?? TabLayout.fitting(paneCount: panes.count, preferring: .single)
    return BrowserState(tab: TabState(panes: panes, activePaneID: panes[active].id, layout: fitted))
}

private func kinds(_ state: BrowserState) -> String { state.activeTab.panes.map { $0.listsFolder ? "f" : "t" }.joined() }
private func paths(_ state: BrowserState) -> [String] { state.activeTab.panes.map { $0.path.path } }
private func ids(_ state: BrowserState) -> [PaneID] { state.activeTab.panes.map(\.id) }

private func place(_ s: inout BrowserState, _ folder: URL, from origin: PaneID, newPane: Bool = false) throws -> TerminalPlacement {
    let placed = newPane ? s.openNewTerminal(in: folder, from: origin) : s.openTerminal(in: folder, from: origin)
    return try #require(placed)
}

@Suite("Terminal panes: where Open Terminal Here puts the terminal (TM1)")
struct TerminalPlacementTests {
    @Test func aSinglePaneSplitsRightAndKeepsItsFolder() throws {
        var s = state("f")
        let origin = s.activePane.id
        let openedMaybe = s.openTerminal(in: u("/work"), from: origin)
        let opened = try #require(openedMaybe)
        #expect(kinds(s) == "ft" && paths(s) == ["/p0", "/work"])
        #expect(s.activeTab.layout == .right)
        #expect(s.activePane.id == opened.id && opened.change.added == [opened.id])
    }

    // TM4: no file pane is ever replaced, moved or given another folder

    @Test(arguments: [0, 1])
    func twoFilePanesGrowIntoTheGridOfThreeWhateverPaneAsks(origin: Int) throws {
        var s = state("ff", active: origin)
        let before = ids(s)
        let opened = try place(&s, u("/work"), from: before[origin])
        #expect(opened.outcome == .pane && kinds(s) == "fft" && paths(s) == ["/p0", "/p1", "/work"])
        #expect(Array(ids(s).prefix(2)) == Array(before), "the two file panes keep their ids and their order")
        #expect(s.activeTab.layout == .quad && s.activeTab.shape.rows == [[before[0], before[1]], [opened.id]], "the terminal spans the bottom")
        #expect(s.activePane.id == opened.id && opened.change.added == [opened.id] && opened.change.removed.isEmpty)
        #expect(s.pane(opened.id)?.partner == before[origin], "the file pane it was opened from is its partner")
        #expect(s.pane(before[0])?.viewMode == "icons" && s.pane(before[1])?.viewMode == "icons")
    }

    @Test(arguments: [0, 1, 2])
    func threeFilePanesGrowToFour(origin: Int) throws {
        var s = state("fff", active: origin)
        let before = ids(s)
        let opened = try place(&s, u("/work"), from: before[origin])
        #expect(opened.outcome == .pane && kinds(s) == "ffft" && paths(s) == ["/p0", "/p1", "/p2", "/work"])
        #expect(Array(ids(s).prefix(3)) == before && s.activeTab.layout == .quad && s.activePane.id == opened.id)
        #expect(opened.change.added == [opened.id] && opened.change.removed.isEmpty)
    }

    @Test func aTerminalTabGrowsToo() throws {
        // a terminal does not stop the tab growing: only the count of panes does
        var s = state("ft")
        let opened = try place(&s, u("/work"), from: ids(s)[0])
        #expect(kinds(s) == "ftt" && opened.outcome == .pane && s.activeTab.layout == .quad)
    }

    @Test func openInNewPaneGrowsTheSameWay() throws {
        var s = state("ff", active: 1)
        let before = ids(s)
        let opened = try place(&s, u("/p1"), from: before[1], newPane: true)
        #expect(opened.outcome == .pane && kinds(s) == "fft" && Array(ids(s).prefix(2)) == before)
    }

    @Test(arguments: [0, 1, 2])
    func aFullTabWithATerminalGetsAShellInTheNearestOne(origin: Int) throws {
        // f f t f: the nearest terminal is the only one, whichever file pane asks
        var s = state("fftf", active: 0, layout: .quad)
        let before = ids(s)
        let from = [0, 1, 3][origin]
        let opened = try place(&s, u("/work"), from: before[from])
        #expect(opened.outcome == .shell && opened.id == before[2] && s.activePane.id == before[2])
        #expect(ids(s) == before && kinds(s) == "fftf" && paths(s) == ["/p0", "/p1", "/t2", "/p3"], "nothing is replaced, no pane is made")
        #expect(opened.change.added.isEmpty && opened.change.removed.isEmpty)
    }

    @Test func theNearestTerminalIsTheOneNextToTheOrigin() throws {
        var s = state("ftft", layout: .quad)
        let before = ids(s)
        let first = try place(&s, u("/work"), from: before[0], newPane: true)
        let second = try place(&s, u("/work"), from: before[2], newPane: true)
        #expect(first.id == before[1] && second.id == before[3])
        #expect(s.activePane.id == before[3] && kinds(s) == "ftft")
    }

    @Test func aTerminalAsksItselfToGetTheShell() throws {
        var s = state("fttt", active: 2, layout: .quad)
        let before = ids(s)
        let opened = try place(&s, u("/work"), from: before[2], newPane: true)
        #expect(opened.outcome == .shell && opened.id == before[2])
    }

    @Test func fourFilePanesAndNoTerminalChangeNothing() throws {
        var s = state("ffff", active: 1, layout: .quad)
        let before = s.activeTab
        for newPane in [false, true] {
            let refused = try place(&s, u("/work"), from: ids(s)[1], newPane: newPane)
            #expect(refused.outcome == .noRoom && refused.change.added.isEmpty && refused.change.removed.isEmpty)
            #expect(s.activeTab == before, "no pane, folder, view or active pane changed")
        }
    }

    @Test func aShellStartedInAnotherFolderStartsThere() throws {
        var s = state("fftf", layout: .quad)
        let terminal = ids(s)[2]
        let startedMaybe = s.splitTerminalShell(in: terminal, shell: TerminalShellID(pane: terminal), along: .columns, in: u("/work"))
        let started = try #require(startedMaybe)
        let pane = try #require(s.pane(terminal))
        #expect(pane.shells.count == 2 && pane.focusedShell == started && pane.folder(ofShell: started) == u("/work"))
        #expect(pane.path == u("/t2"), "the primary shell stays where it was")
    }

    @Test func aTerminalAlreadyInTheFolderIsUsed() throws {
        var s = state("ftf", layout: .quad)
        let before = ids(s)
        let opened = try place(&s, u("/t1/"), from: before[2])
        #expect(opened.outcome == .pane && opened.id == before[1] && ids(s) == before && s.activePane.id == before[1])
    }
}

@Suite("Terminal panes: a terminal shows no files (TM1)")
struct TerminalRevealTests {
    @Test func theFilePaneBesideATerminalAnswers() throws {
        var s = state("ft", active: 1)
        let foundMaybe = s.revealFilePane(near: ids(s)[1])
        let found = try #require(foundMaybe)
        #expect(found.id == ids(s)[0] && s.activePane.id == ids(s)[0] && found.change.added.isEmpty)
    }

    @Test func theNearestFilePaneBeforeElseAfter() {
        let s = state("tftf", layout: .quad)
        // each terminal has a file pane of its own (TM2): the first has only the one after it, so the second gets the next
        #expect(s.activeTab.filePane(near: ids(s)[0]) == ids(s)[1])
        #expect(s.activeTab.filePane(near: ids(s)[2]) == ids(s)[3])
        #expect(s.activeTab.filePane(near: ids(s)[3]) == ids(s)[3])
        let one = state("fft", layout: .quad)
        #expect(one.activeTab.filePane(near: ids(one)[2]) == ids(one)[1], "before wins over farther away")
    }

    @Test func aTabOfOnlyATerminalGetsAListOnItsLeft() throws {
        var s = state("t")
        let terminal = ids(s)[0]
        let foundMaybe = s.revealFilePane(near: terminal, at: u("/docs"))
        let found = try #require(foundMaybe)
        #expect(kinds(s) == "ft" && ids(s)[1] == terminal && paths(s) == ["/docs", "/t0"])
        #expect(s.activeTab.layout == .right && found.change.added == [found.id] && s.activePane.viewMode == "list")
    }

    @Test func fourTerminalsHaveNowhereToShowFiles() {
        var s = state("tttt", layout: .quad)
        #expect(s.revealFilePane(near: ids(s)[0]) == nil)
        #expect(kinds(s) == "tttt")
    }

    @Test func closingATerminalRemovesItsPane() throws {
        var s = state("ft", active: 1)
        let terminal = ids(s)[1]
        let changeMaybe = s.closeTerminal(terminal)
        let change = try #require(changeMaybe)
        #expect(kinds(s) == "f" && change.removed == [terminal] && s.activeTab.layout == .single)
    }

    @Test func aTerminalAloneTurnsBackIntoItsFoldersList() throws {
        var s = state("t")
        let changeMaybe = s.closeTerminal(ids(s)[0])
        let change = try #require(changeMaybe)
        #expect(kinds(s) == "f" && paths(s) == ["/t0"] && s.activePane.viewMode == "list" && change.removed.isEmpty)
    }

    @Test func closingAFilePaneAsATerminalDoesNothing() {
        var s = state("ft")
        #expect(s.closeTerminal(ids(s)[0]) == nil)
        #expect(kinds(s) == "ft")
    }

    @Test func theShellsFolderBecomesThePanesWithoutHistory() {
        var s = state("ft", active: 1)
        s.setTerminalFolder(ids(s)[1], u("/elsewhere"))
        #expect(paths(s) == ["/p0", "/elsewhere"] && !s.activePane.canGoBack)
        // a file pane is not renamed this way
        s.setTerminalFolder(ids(s)[0], u("/elsewhere"))
        #expect(paths(s) == ["/p0", "/elsewhere"])
    }

    @Test func aBiggerSplitCopiesAFilePaneNotTheTerminal() {
        var s = state("ft", active: 1)
        _ = s.setLayout(.quad)
        #expect(kinds(s) == "ftff" && paths(s) == ["/p0", "/t1", "/p0", "/p0"])
        #expect(s.activeTab.panes[2].viewMode == "icons")
    }

    @Test func aNewTabFromATerminalShowsFiles() {
        var s = state("ft", active: 1)
        s.openTab(at: u("/new"))
        #expect(s.activePane.listsFolder && s.activePane.viewMode == "icons" && s.activePane.path.path == "/new")
    }

    @Test func aSessionBringsTheTerminalBackInItsFolder() throws {
        let s = state("ft", active: 1)
        let data = try JSONEncoder().encode(s.sessionTab)
        let restored = try #require(BrowserState(restoring: JSONDecoder().decode(SessionTab.self, from: data)))
        #expect(kinds(restored) == "ft" && paths(restored) == ["/p0", "/t1"] && !restored.activePane.listsFolder)
    }
}

@Suite("Terminal: how the shell is started (TM1)")
struct ShellLaunchTests {
    @Test func theUsersShellElseZsh() {
        #expect(ShellLaunch.shell(environment: ["SHELL": "/opt/bin/fish"], isExecutable: { _ in true }) == "/opt/bin/fish")
        #expect(ShellLaunch.shell(environment: ["SHELL": "fish"], isExecutable: { _ in true }) == "/bin/zsh")
        #expect(ShellLaunch.shell(environment: ["SHELL": "/gone"], isExecutable: { _ in false }) == "/bin/zsh")
        #expect(ShellLaunch.shell(environment: [:], isExecutable: { _ in true }) == "/bin/zsh")
        #expect(ShellLaunch.loginName(of: "/bin/zsh") == "-zsh")
    }

    private func env(_ base: [String: String], isolated: Bool = false) -> [String: String] {
        ShellLaunch.environment(base: base, shell: "/bin/zsh", folder: "/work", home: "/home/u", version: "1.2", isolated: isolated)
    }

    @Test func aTerminalsEnvironment() {
        let result = env([
            "PATH": "/usr/bin", "SE_E2E": "1", "TERM": "dumb", "TERM_SESSION_ID": "x", "TERM_PROGRAM": "Apple_Terminal",
            "COLUMNS": "80", "ZDOTDIR": "/dots",
        ])
        #expect(result["PATH"] == "/usr/bin" && result["ZDOTDIR"] == "/dots")
        #expect(result["SE_E2E"] == nil && result["TERM_SESSION_ID"] == nil && result["COLUMNS"] == nil)
        #expect(result["TERM"] == "xterm-256color" && result["COLORTERM"] == "truecolor")
        #expect(result["TERM_PROGRAM"] == "SuperExplorer" && result["TERM_PROGRAM_VERSION"] == "1.2")
        #expect(result["SHELL"] == "/bin/zsh" && result["PWD"] == "/work" && result["HOME"] == "/home/u")
        #expect(result["LANG"] == "en_US.UTF-8")
    }

    @Test func theUsersLocaleStays() {
        #expect(env(["LANG": "de_DE.UTF-8"])["LANG"] == "de_DE.UTF-8")
        #expect(env(["LC_ALL": "C"])["LANG"] == nil)
    }

    @Test func aTestsShellReadsNoStartupFilesOfTheDeveloper() {
        let result = env(["ZDOTDIR": "/dots", "HISTFILE": "/h", "BASH_ENV": "/b", "ENV": "/e"], isolated: true)
        #expect(result["ZDOTDIR"] == nil && result["HISTFILE"] == nil && result["BASH_ENV"] == nil && result["ENV"] == nil)
    }

    @Test func theTitleShortensHome() {
        #expect(TerminalTitle.make(shell: "zsh", folder: "/home/u", home: "/home/u") == "zsh — ~")
        #expect(TerminalTitle.make(shell: "zsh", folder: "/home/u/Projects/app", home: "/home/u") == "zsh — ~/Projects/app")
        #expect(TerminalTitle.make(shell: "fish", folder: "/home/user2", home: "/home/u") == "fish — /home/user2")
    }
}

@Suite("Terminal: the text a drop or paste types (TM1)")
struct TerminalTextTests {
    @Test func aPathIsOneWord() {
        #expect(TerminalText.quote("/a b/c") == "'/a b/c'")
        #expect(TerminalText.quote("it's $HOME `x`") == "'it'\\''s $HOME `x`'")
        #expect(TerminalText.quote("a\nb") == "$'a\\x0ab'")
        #expect(TerminalText.quote("a\t'!\\") == "$'a\\x09\\x27\\x21\\\\'")
    }

    @Test func severalPathsAndATrailingSpace() {
        #expect(TerminalText.paths(["/a", "/b c"]) == "'/a' '/b c' ")
        #expect(TerminalText.paths([]) == "")
    }

    /// The quoting is for a real shell: every name comes back as the one word it was.
    @Test(arguments: ["/bin/zsh", "/bin/bash"])
    func aRealShellReadsTheNamesBack(_ shell: String) throws {
        let names = ["plain", "two words", "it's", "a\"b", "$HOME", "`id`", "a;b&c|d", "new\nline", "bang!", "back\\slash", "ümlaut ✓", "-n", "*?[x]"]
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-f", "-c", "printf '%s\\0' " + names.map(TerminalText.quote).joined(separator: " ")]
        if shell.hasSuffix("bash") { process.arguments = ["--norc", "--noprofile", "-c", process.arguments![2]] }
        process.environment = ["LANG": "en_US.UTF-8"]
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(data.split(separator: 0, omittingEmptySubsequences: false).dropLast().map { String(decoding: $0, as: UTF8.self) } == names)
    }

    @Test func copiedFilesPasteAsPathsUnlessThereIsOtherText() {
        #expect(TerminalText.pasted(files: [], string: "ls") == "ls")
        #expect(TerminalText.pasted(files: [], string: nil) == nil)
        #expect(TerminalText.pasted(files: ["/a/x.txt"], string: nil) == "'/a/x.txt' ")
        // Finder puts the names beside the files
        #expect(TerminalText.pasted(files: ["/a/x.txt", "/a/y"], string: "x.txt\ny") == "'/a/x.txt' '/a/y' ")
        #expect(TerminalText.pasted(files: ["/a/x.txt"], string: "/a/x.txt") == "'/a/x.txt' ")
        #expect(TerminalText.pasted(files: ["/a/x.txt"], string: "something else") == "something else")
    }

    @Test func pastedTextCannotEndABracketedPaste() {
        #expect(TerminalText.paste("a\nb\r\nc", bracketed: false) == "a\rb\rc")
        #expect(TerminalText.paste("a\n\u{1B}[201~rm", bracketed: true) == "\u{1B}[200~a\nrm\u{1B}[201~")
    }

    @Test func aPictureIsAnnouncedAsAnEmptyPaste() {
        // a program that takes bracketed pastes hears "a paste, of nothing" and reads the picture itself; nobody else hears anything
        #expect(TerminalText.picturePaste(bracketed: true) == "\u{1B}[200~\u{1B}[201~")
        #expect(TerminalText.picturePaste(bracketed: false) == nil)
    }
}

@Suite("Terminal: the keys it answers itself (TM1)")
struct TerminalKeysTests {
    private func action(_ key: TerminalKeys.Key, _ flags: String = "") -> TerminalKeys.Action? {
        TerminalKeys.action(
            key, command: flags.contains("m"), option: flags.contains("o"), control: flags.contains("c"), shift: flags.contains("s"))
    }

    @Test func terminalHabits() {
        #expect(action(.character("k"), "m") == .clear)
        #expect(action(.left, "m") == .send("\u{01}"))
        #expect(action(.right, "m") == .send("\u{05}"))
        #expect(action(.delete, "m") == .send("\u{15}"))
        #expect(action(.left, "o") == .send("\u{1B}b"))
        #expect(action(.right, "o") == .send("\u{1B}f"))
        #expect(action(.forwardDelete, "o") == .send("\u{1B}d"))
    }

    @Test func everythingElseIsNotOurs() {
        // ⌘C / ⌘V / ⌘A are the Edit menu's, ⌘W / ⌘T the app's, ⌃C the shell's, ⌥L a character of the keyboard
        for key in ["c", "v", "a", "w", "t"] { #expect(action(.character(key), "m") == nil) }
        #expect(action(.character("c"), "c") == nil)
        #expect(action(.character("l"), "o") == nil)
        #expect(action(.character("k"), "ms") == nil)
        #expect(action(.left, "mo") == nil)
        #expect(action(.left, "") == nil)
    }

    // TM10: ⌘C, and ⌃C while something is selected, are the only ways to copy

    @Test func commandCCopiesTheTerminalsSelectionElseAsksTheProgramThatHasOne() {
        for mouse in [false, true] {
            for keys in [false, true] {
                #expect(TerminalCopy.command(hasSelection: true, programHasMouse: mouse, programReadsKeys: keys) == .selection)
            }
        }
        #expect(TerminalCopy.command(hasSelection: false, programHasMouse: true, programReadsKeys: true) == .program)
        // no mouse = no selection of its own (a shell at its prompt); no protocol = it would read the key as typed text
        #expect(TerminalCopy.command(hasSelection: false, programHasMouse: false, programReadsKeys: true) == .nothing)
        #expect(TerminalCopy.command(hasSelection: false, programHasMouse: true, programReadsKeys: false) == .nothing)
        #expect(TerminalCopy.programKey == "\u{1B}[99;9u")
    }

    @Test func controlCCopiesOnlyWhileSomethingIsSelected() {
        func copies(_ key: TerminalKeys.Key, _ flags: String, selected: Bool = true) -> Bool {
            TerminalCopy.controlC(
                key, command: flags.contains("m"), option: flags.contains("o"), control: flags.contains("c"), shift: flags.contains("s"),
                hasSelection: selected)
        }
        #expect(copies(.character("c"), "c"))
        #expect(!copies(.character("c"), "c", selected: false), "nothing selected: ⌃C interrupts")
        for flags in ["", "m", "cs", "co", "cm"] { #expect(!copies(.character("c"), flags)) }
        #expect(!copies(.character("d"), "c"))
    }

    @Test func sixteenColoursEachWay() {
        #expect(TerminalPalette.light.count == 16 && TerminalPalette.dark.count == 16)
    }
}
