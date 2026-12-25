import Foundation
import Testing

@testable import SuperExplorerCore

private func u(_ p: String) -> URL { PathUtil.url(p) }

/// The owner's example: a file pane on a project beside a terminal split into three shells (two columns, the right one split again).
private func projectTab() throws -> TabState {
    var files = PaneState(path: u("/work/mybenpapi"), viewMode: "icon", sort: SortSpec(.size, ascending: false), showHidden: true)
    files.navigate(to: u("/work/mybenpapi/app"))
    files.selection = [u("/work/mybenpapi/app/x.php")]
    var terminal = PaneState.terminal(in: u("/work/mybenpapi"), partner: files.id)
    let first = terminal.primaryShell
    let madeSecond = terminal.splitShell(first, along: .columns)
    let second = try #require(madeSecond)
    let madeThird = terminal.splitShell(second, along: .rows)
    let third = try #require(madeThird)
    terminal.setShellFolder(third, u("/work/mybenpapi/web"))
    terminal.setSplitShare(at: [], to: 0.3)
    terminal.focusShell(second)
    return TabState(panes: [files, terminal], activePaneID: terminal.id, layout: .right, split: SplitSizes(col: 0.35, row: 0.5))
}

/// Save `tab` and say which setup that made (a mutating call cannot sit inside `#require`).
private func added(_ setups: inout TerminalSetups, _ name: String, _ tab: TabState) throws -> TerminalSetup {
    let made = setups.add(name: name, tab: tab)
    return try #require(made)
}

@Suite("Terminal setups (TM5)")
struct TerminalSetupsTests {
    // MARK: the snapshot and the restore

    @Test func aSnapshotHoldsLayoutFoldersAndTheShellTreeButNothingAboutThisMoment() throws {
        var tab = try projectTab()
        tab.setupID = "abc"
        let saved = tab.setupSnapshot
        #expect(saved.layout == "right" && saved.panes.count == 2 && saved.split == SplitSizes(col: 0.35, row: 0.5))
        #expect(saved.setupID == nil, "the setup is not 'saved as itself'")
        let files = saved.panes[0]
        #expect(files.path == "/work/mybenpapi/app" && files.viewMode == "icon" && files.showHidden)
        #expect(files.sort == SortSpec(.size, ascending: false))
        #expect(files.history == ["/work/mybenpapi/app"] && files.selection.isEmpty && files.anchor == nil, "no history, no selection")
        let terminal = saved.panes[1]
        #expect(terminal.viewMode == PaneViewMode.terminal && terminal.partner == 0)
        let split = try #require(terminal.terminalSplit)
        #expect(split.tree.leaves.count == 3 && split.folders.count == 2)
        #expect(split.tree.share(at: []) == 0.3)
    }

    @Test func aSetupOpensWithNewIdsForEveryPaneAndEveryShell() throws {
        let original = try projectTab()
        var setups = TerminalSetups()
        let setup = try added(&setups, "mybenpapi", original)
        let a = try #require(TabState(restoringSetup: setup))
        let b = try #require(TabState(restoringSetup: setup))
        let oldPanes = Set(original.panes.map(\.id))
        #expect(Set(a.panes.map(\.id)).isDisjoint(with: oldPanes.union(b.panes.map(\.id))), "a setup can be open twice")
        #expect(a.setupID == setup.id && b.setupID == setup.id)
        let oldShells = Set(original.terminalPanes.flatMap(\.shells))
        let newShells = a.terminalPanes.flatMap(\.shells)
        #expect(newShells.count == 3 && Set(newShells).isDisjoint(with: oldShells), "fresh shells")
        #expect(Set(newShells).isDisjoint(with: Set(b.terminalPanes.flatMap(\.shells))))
        let terminal = try #require(a.terminalPanes.first)
        #expect(terminal.primaryShell == TerminalShellID(pane: terminal.id), "the primary shell is the pane's own")
        #expect(terminal.terminalSplit?.tree.share(at: []) == 0.3, "the divider keeps its share")
        #expect(a.layout == .right && a.split == original.split && a.activePaneID == terminal.id)
        #expect(a.filePanes[0].path == u("/work/mybenpapi/app") && a.filePanes[0].viewMode == "icon" && a.filePanes[0].showHidden)
        #expect(terminal.partner == a.filePanes[0].id, "the terminal follows the file pane it was beside")
        #expect(terminal.folder(ofShell: terminal.shells[2]) == u("/work/mybenpapi/web"), "each shell's folder")
        #expect(terminal.focusedShell == terminal.shells[1], "the shell that had the keyboard has it again")
    }

    /// X28 — the project's folder got another name: its setup opened the folder above it, with every shell there.
    @Test func aSetupFollowsAFolderThatGotAnotherName() throws {
        var setups = TerminalSetups()
        let setup = try added(&setups, "mybenpapi", projectTab())
        let other = try added(&setups, "other", TabState(panes: [PaneState(path: u("/work/mybenpapi2"))], activePaneID: nil))
        let moved = setups.followMoves([PathMove(from: u("/work/mybenpapi"), to: u("/work/api"))])
        #expect(moved && setups.setup(id: other.id) == other, "a folder whose name only starts the same is another one")
        let saved = try #require(setups.setup(id: setup.id)?.tab)
        #expect(saved.panes.map(\.path) == ["/work/api/app", "/work/api"] && saved.panes[0].history == ["/work/api/app"])
        let tab = try #require(setups.setup(id: setup.id).flatMap(TabState.init(restoringSetup:)))
        let terminal = try #require(tab.terminalPanes.first)
        #expect(terminal.shells.map { terminal.folder(ofShell: $0)?.path } == ["/work/api", "/work/api", "/work/api/web"])
        let again = setups.followMoves([PathMove(from: u("/work/mybenpapi"), to: u("/work/api"))])
        #expect(!again, "said twice (two windows): nothing changes")
    }

    @Test func aSetupSurvivesJSONAndAFileOfSetups() throws {
        var setups = TerminalSetups()
        setups.add(name: "mybenpapi", tab: try projectTab())
        setups.add(name: "docs", tab: TabState(panes: [PaneState(path: u("/docs"))]))
        let data = try JSONEncoder().encode(setups)
        #expect(TerminalSetups.read(data) == setups)
        #expect(TerminalSetups.read(data).items.map(\.name) == ["mybenpapi", "docs"])
    }

    // MARK: files that are not ours

    @Test func aDamagedFileReadsAsNoSetups() {
        #expect(TerminalSetups.read(nil).items.isEmpty)
        #expect(TerminalSetups.read(Data("not json".utf8)).items.isEmpty)
        #expect(TerminalSetups.read(Data("[1,2,3]".utf8)).items.isEmpty)
        #expect(TerminalSetups.read(Data("{\"version\":1,\"items\":\"nope\"}".utf8)).items.isEmpty)
        #expect(TerminalSetups.read(Data()).items.isEmpty)
    }

    @Test func aFileFromAnotherVersionReadsAsNoSetups() throws {
        var setups = TerminalSetups()
        setups.add(name: "a", tab: try projectTab())
        setups.version = 99
        #expect(TerminalSetups.read(try JSONEncoder().encode(setups)).items.isEmpty)
    }

    @Test func oneDamagedSetupIsSkippedAndTheOthersStay() throws {
        var setups = TerminalSetups()
        setups.add(name: "good", tab: try projectTab())
        setups.add(name: "also good", tab: TabState(panes: [PaneState(path: u("/x"))]))
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(setups)) as? [String: Any])
        var items = try #require(json["items"] as? [Any])
        items.insert(["id": "broken", "name": "no tab"], at: 1)  // a setup without its tab
        items.append("garbage")
        json["items"] = items
        let read = TerminalSetups.read(try JSONSerialization.data(withJSONObject: json))
        #expect(read.items.map(\.name) == ["good", "also good"])
    }

    @Test func aSetupWithoutPanesOrWithABlankNameIsNotKept() throws {
        let empty = TerminalSetup(name: "empty", tab: SessionTab(panes: []))
        let blank = TerminalSetup(name: "   ", tab: try projectTab().setupSnapshot)
        let data = try JSONEncoder().encode(TerminalSetups(items: [empty, blank]))
        #expect(TerminalSetups.read(data).items.isEmpty)
    }

    @Test func aDuplicatedIdIsKeptOnce() throws {
        let one = TerminalSetup(id: "same", name: "one", tab: try projectTab().setupSnapshot)
        let two = TerminalSetup(id: "same", name: "two", tab: try projectTab().setupSnapshot)
        #expect(TerminalSetups.read(try JSONEncoder().encode(TerminalSetups(items: [one, two]))).items.map(\.name) == ["one"])
    }

    @Test func aHugeFileKeepsTheFirstOnes() throws {
        let tab = try projectTab().setupSnapshot
        let many = (0..<(TerminalSetups.maxItems + 20)).map { TerminalSetup(name: "s\($0)", tab: tab) }
        let read = TerminalSetups.read(try JSONEncoder().encode(TerminalSetups(items: many)))
        #expect(read.items.count == TerminalSetups.maxItems && read.items.first?.name == "s0")
    }

    // MARK: names and changes

    @Test func namesAreCleanedAndTheSuggestionIsUnique() throws {
        #expect(TerminalSetups.cleaned("  my\n  bank   ") == "my bank")
        #expect(TerminalSetups.cleaned("   ") == nil)
        #expect(TerminalSetups.cleaned(String(repeating: "x", count: 200))?.count == TerminalSetups.maxNameLength)
        var setups = TerminalSetups()
        #expect(setups.suggestedName(for: "mybenpapi") == "mybenpapi")
        setups.add(name: "mybenpapi", tab: try projectTab())
        #expect(setups.suggestedName(for: "mybenpapi") == "mybenpapi 2")
        setups.add(name: "MyBenpapi 2", tab: try projectTab())
        #expect(setups.suggestedName(for: "mybenpapi") == "mybenpapi 3")
        #expect(setups.suggestedName(for: "  ") == "Setup")
    }

    @Test func addRenameUpdateRemove() throws {
        var setups = TerminalSetups()
        let refused = setups.add(name: "  ", tab: try projectTab())
        #expect(refused == nil, "a name is needed")
        let setup = try added(&setups, "one", try projectTab())
        #expect(setups.contains(id: setup.id) && setups.live(setup.id) == setup.id && setups.live("gone") == nil && setups.live(nil) == nil)
        let renamed = setups.rename(id: setup.id, to: " renamed ")
        #expect(renamed && setups.items[0].name == "renamed")
        let same = setups.rename(id: setup.id, to: "renamed")
        let blank = setups.rename(id: setup.id, to: " ")
        let unknown = setups.rename(id: "gone", to: "x")
        #expect(!same && !blank && !unknown, "same name, blank name, unknown id: no change")
        var changed = try projectTab()
        changed.layout = .single
        changed.panes.removeLast()
        changed.activePaneID = changed.panes[0].id
        let updated = setups.update(id: setup.id, from: changed)
        #expect(updated && setups.items[0].tab.panes.count == 1 && setups.items[0].name == "renamed")
        let again = setups.update(id: setup.id, from: changed)
        #expect(!again, "nothing new")
        let removed = setups.remove(id: setup.id)
        let removedTwice = setups.remove(id: setup.id)
        #expect(removed && setups.items.isEmpty && !removedTwice)
    }

    // MARK: the setup id on a tab and in the session

    @Test func theSetupIdSurvivesTheSession() throws {
        var tab = try projectTab()
        tab.setupID = "abc"
        let saved = tab.sessionSnapshot
        #expect(saved.setupID == "abc")
        let back = try JSONDecoder().decode(SessionTab.self, from: JSONEncoder().encode(saved))
        #expect(TabState(restoring: back)?.setupID == "abc")
    }

    @Test func aSessionFromBeforeTM5ReadsUnchanged() throws {
        let old = #"{"layout":"right","activePane":0,"panes":[{"path":"/a","viewMode":"list"}]}"#
        let tab = try JSONDecoder().decode(SessionTab.self, from: Data(old.utf8))
        #expect(tab.setupID == nil && tab.panes.count == 1)
        #expect(TabState(restoring: tab)?.setupID == nil)
        let blank = #"{"panes":[{"path":"/a"}],"setupID":""}"#
        #expect(try JSONDecoder().decode(SessionTab.self, from: Data(blank.utf8)).setupID == nil)
        let wrongType = #"{"panes":[{"path":"/a"}],"setupID":7}"#
        #expect(try JSONDecoder().decode(SessionTab.self, from: Data(wrongType.utf8)).setupID == nil)
    }

    // MARK: Open Here

    @Test func openHereKeepsTheFilePanesAndTheirHistoryAndReplacesTheTerminals() throws {
        var setups = TerminalSetups()
        let setup = try added(&setups, "mybenpapi", try projectTab())

        var files = PaneState(path: u("/elsewhere"), viewMode: "list")
        files.navigate(to: u("/elsewhere/deeper"))
        files.selection = [u("/elsewhere/deeper/n.txt")]
        var terminal = PaneState.terminal(in: u("/elsewhere"), partner: files.id)
        _ = terminal.splitShell(terminal.primaryShell, along: .rows)
        let tab = TabState(id: TabID("mine"), panes: [files, terminal], activePaneID: files.id, layout: .down)

        let next = try #require(tab.becoming(setup))
        #expect(next.id == tab.id && next.setupID == setup.id)
        #expect(next.layout == .right)
        let kept = try #require(next.filePanes.first)
        #expect(kept.id == files.id, "the file pane stays: its view and history carry on")
        #expect(kept.path == u("/work/mybenpapi/app") && kept.viewMode == "icon" && kept.showHidden && kept.selection.isEmpty)
        #expect(kept.history == [u("/elsewhere"), u("/elsewhere/deeper"), u("/work/mybenpapi/app")] && kept.canGoBack)
        let newTerminal = try #require(next.terminalPanes.first)
        #expect(newTerminal.id != terminal.id && newTerminal.shells.count == 3)
        #expect(Set(newTerminal.shells).isDisjoint(with: Set(terminal.shells)), "the old shells are not reused")
        #expect(newTerminal.partner == files.id, "the new terminal follows the kept file pane")
        #expect(next.activePaneID == newTerminal.id)
        #expect(tab.panesEnded(becoming: next) == [terminal.id])
    }

    @Test func openHereMakesRoomOrAddsFilePanesAsTheSetupNeeds() throws {
        var setups = TerminalSetups()
        let setup = try added(&setups, "mybenpapi", try projectTab())
        // a tab of two file panes becomes one file pane + a terminal: the second file pane goes
        let a = PaneState(path: u("/a"))
        let b = PaneState(path: u("/b"))
        let two = TabState(panes: [a, b], layout: .right)
        let next = try #require(two.becoming(setup))
        #expect(next.filePanes.map(\.id) == [a.id])
        #expect(two.panesEnded(becoming: next) == [b.id])
        // a tab of a lone terminal: the file pane of the setup is new
        let lone = TabState(panes: [PaneState.terminal(in: u("/t"))])
        let fresh = try #require(lone.becoming(setup))
        #expect(fresh.filePanes.count == 1 && fresh.terminalPanes.count == 1)
        #expect(lone.panesEnded(becoming: fresh) == lone.panes.map(\.id))
    }

    @Test func theModelReplacesTheActiveTabAndSaysWhichPanesCameAndWent() throws {
        var state = BrowserState(startPath: u("/a"))
        let old = state.activeTab.panes.map(\.id)
        var setups = TerminalSetups()
        let setup = try added(&setups, "s", try projectTab())
        let next = try #require(state.activeTab.becoming(setup))
        let change = state.replaceActiveTab(with: next)
        #expect(state.activeTab.setupID == setup.id && state.tabs.count == 1)
        #expect(change.removed.isEmpty && change.added.count == 1, "the file pane stayed, the terminal came")
        #expect(state.activeTab.panes.map(\.id).contains(old[0]))
        state.setSetupID(nil)
        #expect(state.activeTab.setupID == nil)
    }

    // MARK: the chips

    @Test func everyChipShownWhenTheyFit() {
        let shown = TerminalSetupChipFit.visible(widths: [60, 80, 70], available: 230, overflow: 20, gap: 0, selected: nil)
        #expect(shown == [0, 1, 2])
        #expect(TerminalSetupChipFit.visible(widths: [], available: 100, overflow: 20, gap: 4, selected: nil).isEmpty)
    }

    @Test func chipsThatDoNotFitGoBehindTheMenuAndTheSelectedOneStays() {
        let widths: [Double] = [60, 60, 60, 60]
        // 4 × 60 + 3 × 4 = 252 > 160: room for the » (20 + 4) leaves 136 = two chips and a gap
        #expect(TerminalSetupChipFit.visible(widths: widths, available: 160, overflow: 20, gap: 4, selected: nil) == [0, 1])
        #expect(TerminalSetupChipFit.visible(widths: widths, available: 160, overflow: 20, gap: 4, selected: 1) == [0, 1])
        #expect(TerminalSetupChipFit.visible(widths: widths, available: 160, overflow: 20, gap: 4, selected: 3) == [0, 3])
        #expect(TerminalSetupChipFit.visible(widths: widths, available: 100, overflow: 20, gap: 4, selected: 2) == [2], "only room for one")
        #expect(TerminalSetupChipFit.visible(widths: widths, available: 70, overflow: 20, gap: 4, selected: 2).isEmpty, "not even one next to the »")
    }
}

@Suite("Terminal setups: has the tab moved away from its setup (TM8)")
struct TerminalSetupDifferenceTests {
    @Test func aTabOpenedFromItsSetupDoesNotDifferEvenThoughEveryIdIsNew() throws {
        var setups = TerminalSetups()
        let setup = try added(&setups, "project", try projectTab())
        let opened = try #require(TabState(restoringSetup: setup))
        #expect(!setup.differs(from: opened))
        // the same tab again, with the keyboard somewhere else and some history of the file pane
        var other = try #require(TabState(restoringSetup: setup))
        let terminalIndex = try #require(other.panes.firstIndex { !$0.listsFolder })
        let leaves = other.panes[terminalIndex].shells
        other.panes[terminalIndex].focusShell(leaves[0])
        other.panes[0].selection = [u("/work/mybenpapi/app/y.php")]
        #expect(!setup.differs(from: other), "the focus and the selection are about this moment")
    }

    @Test func aTabThatWasSavedDoesNotDifferFromItsOwnSnapshotAfterJSON() throws {
        var setups = TerminalSetups()
        let tab = try projectTab()
        let setup = try added(&setups, "project", tab)
        let data = try JSONEncoder().encode(setups)
        let back = try JSONDecoder().decode(TerminalSetups.self, from: data)
        #expect(!back.items[0].differs(from: tab))
    }

    @Test func aSplitACloseADividerAndTheLayoutAreChanges() throws {
        var setups = TerminalSetups()
        let setup = try added(&setups, "project", try projectTab())
        func fresh() throws -> TabState { try #require(TabState(restoringSetup: setup)) }

        var split = try fresh()
        let t = try #require(split.panes.firstIndex { !$0.listsFolder })
        let last = try #require(split.panes[t].shells.last)
        _ = split.panes[t].splitShell(last, along: .columns)
        #expect(setup.differs(from: split), "a new shell")

        var closed = try fresh()
        let shells = closed.panes[t].shells
        _ = closed.panes[t].closeShell(shells[1])
        #expect(setup.differs(from: closed), "a closed shell")

        var divider = try fresh()
        divider.panes[t].setSplitShare(at: [], to: 0.6)
        #expect(setup.differs(from: divider), "a divider")

        var tiny = try fresh()
        tiny.panes[t].setSplitShare(at: [], to: 0.3004)
        #expect(!setup.differs(from: tiny), "less than a thousandth is no move")

        var panes = try fresh()
        panes.split = SplitSizes(col: 0.6, row: 0.5)
        #expect(setup.differs(from: panes), "the pane divider")

        var layout = try fresh()
        layout.layout = .down
        #expect(setup.differs(from: layout), "the layout")
    }

    @Test func foldersViewsSortsAndHiddenFlagsAreNoChange_updatingStillSavesThem() throws {
        var setups = TerminalSetups()
        let setup = try added(&setups, "project", try projectTab())
        var tab = try #require(TabState(restoringSetup: setup))
        let t = try #require(tab.panes.firstIndex { !$0.listsFolder })
        let f = try #require(tab.panes.firstIndex { $0.listsFolder })
        // browsing: the file pane goes elsewhere and the terminal follows it; another shell `cd`s
        tab.panes[f].navigate(to: u("/work/elsewhere"))
        tab.panes[t].path = u("/work/elsewhere")
        tab.panes[t].setShellFolder(tab.panes[t].shells[1], u("/work/other"))
        #expect(!setup.differs(from: tab), "a folder alone — a file pane's or a shell's — is no change")
        tab.panes[f].viewMode = "icon"
        tab.panes[f].sort = SortSpec(.size, ascending: false)
        tab.panes[f].showHidden.toggle()
        tab.panes[t].showHidden.toggle()
        #expect(!setup.differs(from: tab), "view, sort and the hidden flag are no change")
        // …and a structural change shows even with the folders elsewhere
        _ = tab.panes[t].splitShell(tab.panes[t].shells[0], along: .rows)
        #expect(setup.differs(from: tab))
        // Update Setup saves everything as it is, folders included
        var updated = setups
        let didUpdate = updated.update(id: setup.id, from: tab)
        #expect(didUpdate)
        let again = try #require(updated.setup(id: setup.id))
        #expect(!again.differs(from: tab))
        #expect(again.tab.panes[f].path == "/work/elsewhere")
    }

    @Test func aFilePaneTurnedIntoATerminalIsAChange() throws {
        var setups = TerminalSetups()
        let setup = try added(&setups, "project", try projectTab())
        var tab = try #require(TabState(restoringSetup: setup))
        let f = try #require(tab.panes.firstIndex { $0.listsFolder })
        tab.panes[f].viewMode = PaneViewMode.terminal
        #expect(setup.differs(from: tab))
    }

    @Test func aTerminalThatWasNeverSplitAndOneThatIsOneShellAreTheSame() throws {
        let terminal = PaneState.terminal(in: u("/work/a"))
        let tab = TabState(panes: [terminal], activePaneID: terminal.id, layout: .single)
        var setups = TerminalSetups()
        let setup = try added(&setups, "plain", tab)
        var again = try #require(TabState(restoringSetup: setup))
        #expect(!setup.differs(from: again))
        // split and closed again: back to the same arrangement
        let first = again.panes[0].primaryShell
        let made = again.panes[0].splitShell(first, along: .rows)
        #expect(setup.differs(from: again))
        _ = again.panes[0].closeShell(try #require(made))
        #expect(!setup.differs(from: again))
    }
}
