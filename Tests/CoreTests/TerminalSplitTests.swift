import Foundation
import Testing

@testable import SuperExplorerCore

private func sh(_ n: String) -> TerminalShellID { TerminalShellID(n) }
private func u(_ p: String) -> URL { PathUtil.url(p) }

/// Leaves a, b, c, d …: `a` is the root; every split is made by `splitting`.
private func tree(_ steps: [(of: String, axis: TerminalSplitAxis, new: String)]) -> TerminalSplitTree {
    var tree = TerminalSplitTree.leaf(sh("a"))
    for step in steps { tree = tree.splitting(sh(step.of), along: step.axis, new: sh(step.new))! }
    return tree
}

/// Split `shell` of `pane` and say which shell is new (a mutating call cannot sit inside `#require`).
private func split(_ pane: inout PaneState, _ shell: TerminalShellID, _ axis: TerminalSplitAxis) throws -> TerminalShellID {
    let made = pane.splitShell(shell, along: axis)
    return try #require(made)
}

private func splitIn(_ state: inout BrowserState, _ pane: PaneID, _ shell: TerminalShellID, _ axis: TerminalSplitAxis) throws -> TerminalShellID {
    let made = state.splitTerminalShell(in: pane, shell: shell, along: axis)
    return try #require(made)
}

private func names(_ ids: [TerminalShellID]) -> [String] { ids.map(\.raw) }

@Suite("Terminal splits: the tree of shells (TM3)")
struct TerminalSplitTreeTests {
    @Test func aSplitMakesTheNewShellTheSecondHalf() {
        let t = TerminalSplitTree.leaf(sh("a")).splitting(sh("a"), along: .columns, new: sh("b"))
        #expect(t == .split(axis: .columns, share: 0.5, first: .leaf(sh("a")), second: .leaf(sh("b"))))
    }

    @Test func splitsNestAsOftenAsYouLike() {
        // right of a, below b, right of c, below a …
        let t = tree([("a", .columns, "b"), ("b", .rows, "c"), ("c", .columns, "d"), ("a", .rows, "e"), ("d", .rows, "f")])
        #expect(names(t.leaves) == ["a", "e", "b", "c", "d", "f"], "reading order: left to right, top to bottom")
        #expect(t.leafCount == 6 && t.depth == 4)
    }

    @Test func aSplitOfAnUnknownShellOrWithAnUsedIDChangesNothing() {
        let t = tree([("a", .columns, "b")])
        #expect(t.splitting(sh("zzz"), along: .rows, new: sh("c")) == nil)
        #expect(t.splitting(sh("a"), along: .rows, new: sh("b")) == nil, "a shell id is used once")
    }

    @Test func aSplitWithABrokenShareIsEven() {
        let t = TerminalSplitTree.leaf(sh("a")).splitting(sh("a"), along: .rows, new: sh("b"), share: .nan)
        #expect(t?.share(at: []) == 0.5)
    }

    // MARK: closing

    @Test func closingTheSecondShellGivesItsRoomToTheSibling() throws {
        let t = tree([("a", .columns, "b")])
        let closed = try #require(t.closing(sh("b")))
        #expect(closed.tree == .leaf(sh("a")) && closed.successor == sh("a"))
    }

    @Test func closingAShellInTheMiddleKeepsTheOthersWhereTheyAre() throws {
        let t = tree([("a", .columns, "b"), ("b", .rows, "c")])  // a | (b / c)
        let closed = try #require(t.closing(sh("b")))
        #expect(closed.tree == .split(axis: .columns, share: 0.5, first: .leaf(sh("a")), second: .leaf(sh("c"))))
        #expect(closed.successor == sh("c"), "the shell that lay next to it: its sibling")
        let other = try #require(t.closing(sh("c")))
        #expect(other.successor == sh("b"))
    }

    @Test func theSuccessorIsTheSiblingsNearestShell() throws {
        // (a / b) | c — closing c hands the room to the pair, and the keyboard to the pair's LAST shell (the one next to c)
        let t = tree([("a", .columns, "c"), ("a", .rows, "b")])
        #expect(names(t.leaves) == ["a", "b", "c"])
        #expect(try #require(t.closing(sh("c"))).successor == sh("b"))
        // closing the FIRST half hands the keyboard to the sibling's first shell
        #expect(try #require(t.closing(sh("a"))).successor == sh("b"))
    }

    @Test func theOnlyShellIsNeverClosedByTheTree() {
        #expect(TerminalSplitTree.leaf(sh("a")).closing(sh("a")) == nil, "the pane closes instead")
        #expect(tree([("a", .columns, "b")]).closing(sh("zzz")) == nil)
    }

    @Test func closingEveryShellButOneLeavesThatOne() throws {
        var t = tree([("a", .columns, "b"), ("b", .rows, "c"), ("c", .columns, "d"), ("a", .rows, "e")])
        for id in ["b", "e", "d", "a"] { t = try #require(t.closing(sh(id))).tree }
        #expect(t == .leaf(sh("c")))
    }

    // MARK: moving between shells

    @Test func nextAndPreviousWalkReadingOrderAndWrap() {
        let t = tree([("a", .columns, "b"), ("b", .rows, "c")])
        #expect(t.next(after: sh("a")) == sh("b") && t.next(after: sh("b")) == sh("c") && t.next(after: sh("c")) == sh("a"))
        #expect(t.previous(before: sh("a")) == sh("c") && t.previous(before: sh("c")) == sh("b"))
        #expect(TerminalSplitTree.leaf(sh("a")).next(after: sh("a")) == nil, "one shell: nowhere to go")
        #expect(t.next(after: sh("zzz")) == nil)
    }

    @Test func aNeighbourIsTheShellAcrossTheNearestBorder() {
        // a | (b / c)
        let t = tree([("a", .columns, "b"), ("b", .rows, "c")])
        #expect(t.neighbour(of: sh("a"), .right) == sh("b"), "a touches b and c: the one it overlaps most; b is first when they tie")
        #expect(t.neighbour(of: sh("b"), .left) == sh("a") && t.neighbour(of: sh("c"), .left) == sh("a"))
        #expect(t.neighbour(of: sh("b"), .down) == sh("c") && t.neighbour(of: sh("c"), .up) == sh("b"))
        #expect(t.neighbour(of: sh("a"), .left) == nil && t.neighbour(of: sh("a"), .up) == nil, "the edge: no wrapping")
        #expect(t.neighbour(of: sh("c"), .down) == nil && t.neighbour(of: sh("b"), .right) == nil)
    }

    @Test func theNeighbourFollowsTheShares() throws {
        // a | (b / c) with the b / c divider near the bottom: from a, the shell to the right that it overlaps MOST is b
        var t = tree([("a", .columns, "b"), ("b", .rows, "c")])
        t = try #require(t.settingShare(at: [1], to: 0.2))  // c is 80 %
        #expect(t.neighbour(of: sh("a"), .right) == sh("c"))
    }

    @Test func aGridHasNeighboursInEveryDirection() {
        // (a | b) / (c | d)
        let t = tree([("a", .rows, "c"), ("a", .columns, "b"), ("c", .columns, "d")])
        #expect(names(t.leaves) == ["a", "b", "c", "d"])
        #expect(t.neighbour(of: sh("a"), .right) == sh("b") && t.neighbour(of: sh("a"), .down) == sh("c"))
        #expect(t.neighbour(of: sh("d"), .left) == sh("c") && t.neighbour(of: sh("d"), .up) == sh("b"))
    }

    // MARK: shares

    @Test func aShareIsSetByItsPlaceInTheTree() throws {
        var t = tree([("a", .columns, "b"), ("b", .rows, "c")])
        t = try #require(t.settingShare(at: [], to: 0.3))
        t = try #require(t.settingShare(at: [1], to: 0.7))
        #expect(t.share(at: []) == 0.3 && t.share(at: [1]) == 0.7)
        #expect(t.settingShare(at: [0], to: 0.3) == nil, "no split there: a is a shell")
        #expect(t.share(at: [0, 0]) == nil)
    }

    @Test func aShareThatIsNoNumberReadsEven() throws {
        let t = tree([("a", .columns, "b")])
        for bad in [Double.nan, .infinity, -1, 0, 1, 7] {
            #expect(try #require(t.settingShare(at: [], to: bad)).share(at: []) == 0.5)
        }
    }

    @Test func equalizeOfARunOfThreeIsAThirdEach() {
        let t = tree([("a", .columns, "b"), ("b", .columns, "c")]).equalized()
        // a | (b | c): a gets 1 of 3, then b and c a half each of the rest
        #expect(abs((t.share(at: []) ?? 0) - 1.0 / 3) < 1e-9)
        #expect(t.share(at: [1]) == 0.5)
    }

    @Test func equalizeKeepsTheOtherAxisApart() {
        // a | (b / c / d): the stack is its own run of three
        let t = tree([("a", .columns, "b"), ("b", .rows, "c"), ("c", .rows, "d")]).equalized()
        #expect(t.share(at: []) == 0.5, "the columns: one run of two (a, and the stack as one)")
        #expect(abs((t.share(at: [1]) ?? 0) - 1.0 / 3) < 1e-9)
        #expect(t.share(at: [1, 1]) == 0.5)
    }

    // MARK: room

    @Test func theMinimumSizeAddsUpAlongTheAxis() {
        let leaf = TerminalSplitTree.leaf(sh("a"))
        #expect(leaf.minimumSize.width == 160 && leaf.minimumSize.height == 80)
        let two = tree([("a", .columns, "b")])
        #expect(two.minimumSize.width == 160 + 1 + 160 && two.minimumSize.height == 80)
        let grid = tree([("a", .columns, "b"), ("a", .rows, "c"), ("b", .rows, "d")])
        #expect(grid.minimumSize.width == 321 && grid.minimumSize.height == 161)
    }

    @Test func aShellIsSplitOnlyWhileBothHalvesKeepTheirMinimum() {
        #expect(TerminalSplitLimits.canSplit(width: 321, height: 80, axis: .columns))
        #expect(!TerminalSplitLimits.canSplit(width: 320, height: 500, axis: .columns))
        #expect(TerminalSplitLimits.canSplit(width: 160, height: 161, axis: .rows))
        #expect(!TerminalSplitLimits.canSplit(width: 900, height: 160, axis: .rows))
        #expect(!TerminalSplitLimits.canSplit(width: 100, height: 500, axis: .rows), "already narrower than a shell may be")
        #expect(!TerminalSplitLimits.canSplit(width: .nan, height: 500, axis: .columns))
    }

    @Test func aShareKeepsBothHalvesTheirRoom() {
        // 1,000 pt with a 160 pt minimum each: 16 %…84 %
        #expect(TerminalSplitTree.clampedShare(0.05, available: 1000, firstMinimum: 160, secondMinimum: 160) == 0.16)
        #expect(TerminalSplitTree.clampedShare(0.99, available: 1000, firstMinimum: 160, secondMinimum: 160) == 0.84)
        #expect(TerminalSplitTree.clampedShare(0.4123456, available: 1000, firstMinimum: 160, secondMinimum: 160) == 0.4123)
        // the first half is a run of three shells: it needs 482 pt
        #expect(TerminalSplitTree.clampedShare(0.1, available: 1000, firstMinimum: 482, secondMinimum: 160) == 0.482)
        // exactly enough room for both: each gets its minimum, not the middle (a window at its minimum size)
        #expect(TerminalSplitTree.clampedShare(0.5, available: 481, firstMinimum: 160, secondMinimum: 321) < 0.334)
        // no room for both: the middle
        #expect(TerminalSplitTree.clampedShare(0.1, available: 300, firstMinimum: 160, secondMinimum: 160) == 0.5)
        #expect(TerminalSplitTree.clampedShare(.nan, available: 1000, firstMinimum: 160, secondMinimum: 160) == 0.5)
    }

    // MARK: absurd input

    @Test func aVeryDeepTreeIsCountedWithoutGrowingTheStack() {
        var t = TerminalSplitTree.leaf(sh("0"))
        for i in 1...2_000 { t = .split(axis: i % 2 == 0 ? .columns : .rows, share: 0.5, first: .leaf(sh("\(i)")), second: t) }
        #expect(t.leafCount == 2_001 && t.depth == 2_000 && t.leaves.count == 2_001)
        #expect(t.splits.count == 2_000)
    }

    @Test func aDamagedTreeDoesNotDecode() {
        func decode(_ json: String) -> TerminalSplitTree? { try? JSONDecoder().decode(TerminalSplitTree.self, from: Data(json.utf8)) }
        #expect(decode(#"{"shell":"a"}"#) == .leaf(sh("a")))
        #expect(decode(#"{"axis":"columns","share":0.3,"first":{"shell":"a"},"second":{"shell":"b"}}"#)?.share(at: []) == 0.3)
        #expect(decode(#"{"axis":"columns","share":"x","first":{"shell":"a"},"second":{"shell":"b"}}"#)?.share(at: []) == 0.5, "a bad share is even")
        #expect(decode(#"{"axis":"columns","share":9,"first":{"shell":"a"},"second":{"shell":"b"}}"#)?.share(at: []) == 0.5)
        #expect(decode(#"{"axis":"diagonal","first":{"shell":"a"},"second":{"shell":"b"}}"#) == nil)
        #expect(decode(#"{"axis":"columns","first":{"shell":"a"}}"#) == nil, "one half")
        #expect(decode("{}") == nil && decode("[]") == nil && decode("null") == nil)
        // nested far deeper than any window holds
        var json = #"{"shell":"leaf"}"#
        for _ in 0..<300 { json = #"{"axis":"rows","first":{"shell":"x"},"second":"# + json + "}" }
        #expect(decode(json) == nil, "a tree deeper than \(TerminalSplitLimits.maxRestoredDepth) is damaged, not a crash")
    }

    @Test func aTreeSurvivesJSON() throws {
        let t = tree([("a", .columns, "b"), ("b", .rows, "c"), ("a", .rows, "d")])
        let data = try JSONEncoder().encode(t)
        #expect(try JSONDecoder().decode(TerminalSplitTree.self, from: data) == t)
    }
}

@Suite("Terminal splits: a terminal pane's shells (TM3)")
struct TerminalShellsTests {
    private func pane() -> PaneState { PaneState.terminal(in: u("/work")) }

    @Test func aPaneNeedsTheRoomOfItsShells() throws {
        var p = pane()
        #expect(p.minimumPaneSize.width == 240 && p.minimumPaneSize.height == 160, "one shell: SP1's own minimum")
        var last = p.primaryShell
        for _ in 0..<3 { last = try split(&p, last, .columns) }  // four side by side
        #expect(p.minimumPaneSize.width == 4 * 160 + 3 && p.minimumPaneSize.height == 160)
        for _ in 0..<2 { last = try split(&p, last, .rows) }  // the last one split twice, down
        #expect(p.minimumPaneSize.height == 3 * 80 + 2 + TerminalSplitLimits.paneStripHeight, "a strip above the shells")
        var files = PaneState(path: u("/f"))
        files.terminalSplit = p.terminalSplit
        #expect(files.minimumPaneSize.width == 240 && files.minimumPaneSize.height == 160, "a file pane has no shells")
    }

    @Test func theGridNeedsWhatItsWidestAndHighestPanesNeed() throws {
        var terminal = pane()
        _ = try split(&terminal, terminal.primaryShell, .columns)
        _ = try split(&terminal, terminal.shells[1], .columns)  // three side by side: 482 pt
        let files = PaneState(path: u("/f"))
        let tab = TabState(panes: [files, terminal], activePaneID: files.id, layout: .right)
        #expect(tab.hasRoomyPanes && tab.minimumSize(ofPane: terminal.id).width == 482 && tab.minimumSize(ofPane: files.id).width == 240)
        let grid = SplitMetrics.minimumSize(of: tab.shape, dividerThickness: 1, pane: { tab.minimumSize(ofPane: $0) })
        #expect(grid.width == 240 + 1 + 482 && grid.height == 160)
        let sides = SplitMetrics.sides(of: tab.shape, vertical: true, pane: { tab.minimumSize(ofPane: $0) })
        #expect(sides.first == 240 && sides.second == 482, "each side of the divider keeps what its pane needs")
        // a pane that spans the bottom of a grid needs its own width
        let ids = (0..<3).map { _ in PaneID() }
        let wide: (PaneID) -> (width: Double, height: Double) = { $0 == ids[2] ? (700, 300) : (240, 160) }
        let quad = SplitMetrics.minimumSize(of: SplitShape(layout: .quad, panes: ids), dividerThickness: 1, pane: wide)
        #expect(quad.width == 700 && quad.height == 160 + 1 + 300)
        #expect(!TabState(panes: [files], activePaneID: files.id, layout: .single).hasRoomyPanes)
    }

    @Test func aDividerKeepsEachSideItsOwnRoom() {
        #expect(SplitRatio.clamp(0.1, available: 1000, first: 482, second: 240) == 0.482)
        #expect(SplitRatio.clamp(0.9, available: 1000, first: 240, second: 482) == 0.518)
        #expect(SplitRatio.clamp(0.1, available: 700, first: 482, second: 240) == 0.5, "no room for both: the middle")
        #expect(SplitRatio.clamp(0.1, available: 1000, min: 240) == SplitRatio.clamp(0.1, available: 1000, first: 240, second: 240))
        #expect(SplitRatio.stepped(0.5, .smallest, available: 1000, first: 482, second: 240) == 0.482)
        #expect(SplitRatio.stepped(0.5, .largest, available: 1000, first: 482, second: 240) == 0.76)
    }

    @Test func aPaneThatWasNeverSplitHasOneShellWithItsOwnID() {
        let p = pane()
        #expect(p.shells == [TerminalShellID(pane: p.id)] && p.primaryShell == TerminalShellID(pane: p.id))
        #expect(p.focusedShell == p.primaryShell && !p.hasSplitShells && p.terminalSplit == nil)
        #expect(p.folder(ofShell: p.primaryShell) == u("/work") && p.folder(ofShell: sh("nobody")) == nil)
    }

    @Test func splittingMakesARealNewShellInTheFolderItWasSplitFrom() throws {
        var p = pane()
        let first = p.primaryShell
        let b = try split(&p, first, .columns)
        #expect(p.shells == [first, b] && p.focusedShell == b && p.hasSplitShells)
        #expect(b != first && p.folder(ofShell: b) == u("/work"))
        #expect(p.primaryShell == first, "the pane's own shell stays the primary one")
        // the new shell goes elsewhere; splitting IT starts in ITS folder
        p.setShellFolder(b, u("/elsewhere"))
        let c = try split(&p, b, .rows)
        #expect(p.folder(ofShell: c) == u("/elsewhere") && p.path == u("/work"), "the pane's folder is the primary shell's")
    }

    @Test func aFilePaneCannotBeSplit() {
        var file = PaneState(path: u("/work"))
        #expect(file.splitShell(TerminalShellID(pane: file.id), along: .columns) == nil && file.terminalSplit == nil)
    }

    @Test func theFirstShellsFolderIsThePanesAndTheOthersAreTheirOwn() throws {
        var p = pane()
        let b = try split(&p, p.primaryShell, .rows)
        p.setShellFolder(p.primaryShell, u("/one"))
        p.setShellFolder(b, u("/two"))
        #expect(p.path == u("/one") && p.folder(ofShell: b) == u("/two"))
    }

    @Test func closingAShellGivesItsRoomBackAndTheLastOneClosesThePane() throws {
        var p = pane()
        let a = p.primaryShell
        let b = try split(&p, a, .columns)
        #expect(p.closeShell(b) == .shell(promoted: nil))
        #expect(p.terminalSplit == nil, "back to one shell: exactly today's pane")
        #expect(p.focusedShell == a)
        guard case .pane = p.closeShell(a) else { Issue.record("the last shell closes the pane"); return }
        #expect(p.closeShell(sh("nobody")) == .none)
    }

    @Test func closingTheFocusedShellMovesTheFocusToItsNeighbour() throws {
        var p = pane()
        let a = p.primaryShell
        let b = try split(&p, a, .columns)
        let c = try split(&p, b, .rows)
        #expect(p.focusedShell == c)
        _ = p.closeShell(c)
        #expect(p.focusedShell == b)
        p.focusShell(a)
        _ = p.closeShell(b)
        #expect(p.focusedShell == a)
    }

    @Test func closingThePrimaryShellMakesTheFirstRemainingOneThePrimary() throws {
        var p = pane()
        let a = p.primaryShell
        let b = try split(&p, a, .columns)
        let c = try split(&p, b, .rows)
        p.setShellFolder(b, u("/b-folder"))
        p.setShellFolder(c, u("/c-folder"))
        #expect(p.closeShell(a) == .shell(promoted: b), "b is first in reading order")
        #expect(p.primaryShell == b && p.path == u("/b-folder"), "the pane's folder is the new primary's")
        #expect(p.shells == [b, c] && p.terminalSplit?.folders[b.raw] == nil)
        // and again: down to one shell that is not the pane's own id — still one shell, the primary one
        #expect(p.closeShell(b) == .shell(promoted: c))
        #expect(p.primaryShell == c && p.path == u("/c-folder") && p.shells == [c] && !p.hasSplitShells)
        guard case .pane = p.closeShell(c) else { Issue.record("the last shell closes the pane"); return }
    }

    @Test func theKeyboardCannotGoToAShellThatIsNotThere() throws {
        var p = pane()
        let b = try split(&p, p.primaryShell, .columns)
        p.focusShell(sh("nobody"))
        #expect(p.focusedShell == b)
        p.focusShell(p.primaryShell)
        #expect(p.focusedShell == p.primaryShell)
    }

    @Test func dividersAreKeptWithThePane() throws {
        var p = pane()
        _ = try split(&p, p.primaryShell, .columns)
        p.setSplitShare(at: [], to: 0.3)
        #expect(p.terminalSplit?.tree.share(at: []) == 0.3)
        p.setSplitShare(at: [], to: 0.5)
        p.splitShell(p.focusedShell, along: .columns)
        p.setSplitShare(at: [], to: 0.2)
        p.equalizeShells()
        #expect(abs((p.terminalSplit?.tree.share(at: []) ?? 0) - 1.0 / 3) < 1e-9)
    }

    @Test func aTerminalThatTurnsIntoAListLosesItsShells() throws {
        var state = BrowserState(startPath: u("/work"))
        let pane = state.activePane.id
        state.mutatePane(pane) { $0.viewMode = PaneViewMode.terminal }
        _ = try splitIn(&state, pane, TerminalShellID(pane: pane), .rows)
        #expect(state.shells(ofPane: pane).count == 2)
        _ = state.closeTerminal(pane)
        #expect(state.pane(pane)?.terminalSplit == nil && state.pane(pane)?.viewMode == "list")
        #expect(state.shells(ofPane: pane).isEmpty, "a file pane has no shells")
    }

    @Test func theLastShellsExitClosesThePaneAsToday() throws {
        var state = BrowserState(startPath: u("/work"))
        let file = state.activePane.id
        _ = state.openTerminal(in: u("/work"), from: file)
        let terminal = state.activePane.id
        let a = TerminalShellID(pane: terminal)
        let b = try splitIn(&state, terminal, a, .columns)
        #expect(state.closeTerminalShell(in: terminal, shell: b) == .shell(promoted: nil))
        #expect(state.activeTab.panes.count == 2, "one shell left: the pane stays")
        guard case .pane = state.closeTerminalShell(in: terminal, shell: a) else { Issue.record("the pane closes"); return }
        #expect(state.activeTab.panes.map(\.id) == [file])
    }
}

@Suite("Terminal splits: the saved session (TM3)")
struct TerminalSplitSessionTests {
    private func splitPane() throws -> PaneState {
        var p = PaneState.terminal(in: u("/work"))
        let a = p.primaryShell
        let b = try split(&p, a, .columns)
        let c = try split(&p, b, .rows)
        p.setShellFolder(b, u("/b"))
        p.setShellFolder(c, u("/c"))
        p.setSplitShare(at: [], to: 0.3)
        p.focusShell(b)
        return p
    }

    @Test func theShapeTheSharesTheFoldersAndTheFocusComeBack() throws {
        let p = try splitPane()
        let data = try JSONEncoder().encode(p.sessionSnapshot)
        let back = PaneState(restoring: try JSONDecoder().decode(SessionPane.self, from: data))
        #expect(back.viewMode == PaneViewMode.terminal && back.shells.count == 3 && back.hasSplitShells)
        #expect(back.primaryShell == TerminalShellID(pane: back.id), "the first shell has the (new) pane's id again")
        #expect(back.terminalSplit?.tree.share(at: []) == 0.3)
        #expect(back.terminalSplit?.tree.splits.map(\.axis) == [.columns, .rows])
        #expect(back.shells.map { back.folder(ofShell: $0)?.path } == ["/work", "/b", "/c"])
        #expect(back.focusedShell == back.shells[1])
        #expect(Set(back.shells).count == 3 && back.shells.contains(back.primaryShell))
        #expect(Set(back.shells).isDisjoint(with: Set(p.shells).subtracting([p.primaryShell])), "the other shells have ids of their own")
    }

    @Test func aTabWithASplitTerminalSurvivesTheSession() throws {
        let p = try splitPane()
        let tab = TabState(panes: [PaneState(path: u("/f")), p], activePaneID: p.id, layout: .right)
        let saved = tab.sessionSnapshot
        let restored = try #require(TabState(restoring: saved))
        #expect(restored.panes[1].shells.count == 3 && restored.panes[0].terminalSplit == nil)
    }

    @Test func aFileFromBeforeSplitsReadsAsOneShell() throws {
        let json = #"{"path":"/work","viewMode":"terminal"}"#
        let saved = try JSONDecoder().decode(SessionPane.self, from: Data(json.utf8))
        #expect(saved.terminalSplit == nil)
        let pane = PaneState(restoring: saved)
        #expect(pane.shells == [TerminalShellID(pane: pane.id)] && pane.terminalSplit == nil)
    }

    @Test func aDamagedSplitReadsAsOneShellAndKeepsTheRest() throws {
        for damaged in [
            #""terminalSplit":{"tree":{"axis":"sideways"}}"#, #""terminalSplit":42"#, #""terminalSplit":{}"#,
            #""terminalSplit":{"tree":{"shell":"x"},"primary":7}"#,
        ] {
            let json = #"{"path":"/work","viewMode":"terminal",\#(damaged)}"#
            let saved = try JSONDecoder().decode(SessionPane.self, from: Data(json.utf8))
            let pane = PaneState(restoring: saved)
            #expect(pane.path == u("/work") && pane.shells.count == 1 && pane.terminalSplit == nil, "\(damaged)")
        }
    }

    @Test func aTreeWithAShellTwiceIsDamaged() throws {
        let split = TerminalSplit(
            tree: .split(axis: .columns, share: 0.5, first: .leaf(sh("x")), second: .leaf(sh("x"))), focused: sh("x"), primary: sh("x"))
        #expect(TerminalSplit.restoring(split, paneID: PaneID()) == nil)
    }

    @Test func aFocusOrPrimaryThatIsNotInTheTreeIsTheFirstShell() throws {
        let json = #"{"tree":{"axis":"rows","first":{"shell":"p"},"second":{"shell":"q"}},"focused":"ghost","primary":"ghost"}"#
        let split = try JSONDecoder().decode(TerminalSplit.self, from: Data(json.utf8))
        #expect(split.primary == sh("p") && split.focused == sh("p"))
        let pane = PaneID()
        let restored = try #require(TerminalSplit.restoring(split, paneID: pane))
        #expect(restored.primary == TerminalShellID(pane: pane) && restored.focused == restored.primary)
    }

    @Test func tooManyShellsAreNotRestored() {
        var tree = TerminalSplitTree.leaf(sh("0"))
        // a balanced pile of shells beyond the limit, built without deep nesting
        var leaves: [TerminalSplitTree] = (0...TerminalSplitLimits.maxRestoredLeaves).map { .leaf(sh("n\($0)")) }
        while leaves.count > 1 {
            var next: [TerminalSplitTree] = []
            var i = 0
            while i < leaves.count {
                next.append(i + 1 < leaves.count ? .split(axis: .columns, share: 0.5, first: leaves[i], second: leaves[i + 1]) : leaves[i])
                i += 2
            }
            leaves = next
        }
        tree = leaves[0]
        let split = TerminalSplit(tree: tree, focused: sh("n0"), primary: sh("n0"))
        #expect(split.tree.leafCount > TerminalSplitLimits.maxRestoredLeaves)
        #expect(TerminalSplit.restoring(split, paneID: PaneID()) == nil)
        // as JSON it is refused while decoding
        let data = try? JSONEncoder().encode(split)
        #expect(data.flatMap { try? JSONDecoder().decode(TerminalSplit.self, from: $0) } == nil)
    }

    @Test func aFilePaneNeverSavesShells() throws {
        var p = try splitPane()
        p.viewMode = "list"
        #expect(p.sessionSnapshot.terminalSplit == nil)
    }
}

@Suite("Terminal splits: closing asks about every shell (TM3)")
struct TerminalSplitGuardTests {
    private func tab() throws -> (TabState, PaneID, PaneID) {
        var file = PaneState(path: u("/f"))
        var terminal = PaneState.terminal(in: u("/t"))
        let a = terminal.primaryShell
        let b = try split(&terminal, a, .columns)
        _ = try split(&terminal, b, .rows)
        file.viewMode = "list"
        return (TabState(panes: [file, terminal], activePaneID: terminal.id, layout: .right), file.id, terminal.id)
    }

    @Test func closingAPaneEndsEveryShellOfIt() throws {
        let (tab, file, terminal) = try tab()
        #expect(tab.shells(ofPanes: [terminal]).count == 3)
        #expect(tab.shells(ofPanes: [file]).isEmpty, "a file pane has no shells")
        #expect(tab.shells(ofPanes: [file, terminal]) == tab.panes[1].shells)
    }

    @Test func aSmallerLayoutEndsEveryShellOfTheTerminalItLetsGo() throws {
        var (tab, _, terminal) = try tab()
        tab.activePaneID = tab.panes[0].id
        #expect(tab.shellsEnded(by: .single).count == 3, "Single keeps the file pane: the terminal's three shells end")
        #expect(tab.terminalsEnded(by: .single) == [terminal])
        #expect(tab.shellsEnded(by: .right).isEmpty)
    }

    @Test func theQuestionNamesHowManyAreBusy() {
        let one = [BusyTerminal(command: "sleep 100", folder: "app")]
        #expect(CloseTerminalQuestion.title(one) == "Close the terminal?")
        #expect(CloseTerminalQuestion.message(one).contains("sleep 100") && CloseTerminalQuestion.message(one).contains("app"))
        let many = one + [BusyTerminal(command: "npm run dev", folder: "web"), BusyTerminal(command: "tail -f log", folder: "logs")]
        #expect(CloseTerminalQuestion.title(many) == "Close the terminals?")
        #expect(CloseTerminalQuestion.message(many).hasPrefix("3 terminals are still running commands."))
        #expect(CloseTerminalQuestion.message(many).contains("“npm run dev” in web"))
    }
}
