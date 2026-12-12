import Foundation
import Testing

@testable import SuperExplorerCore

private func u(_ p: String) -> URL { PathUtil.url(p) }

/// A tab with `count` panes, each in its own folder (`/p0`, `/p1`…), in layout `layout`, the pane at `active` active.
private func tab(_ layout: TabLayout, panes count: Int, active: Int = 0) -> TabState {
    let panes = (0..<count).map { PaneState(path: u("/p\($0)")) }
    return TabState(panes: panes, activePaneID: panes[active].id, layout: layout)
}

private func paths(_ tab: TabState) -> [String] { tab.panes.map { $0.path.path } }

@Suite("Split layouts: how many panes, which fit")
struct SplitLayoutBasicsTests {
    @Test func eachLayoutShowsItsPanes() {
        #expect(TabLayout.allCases.map(\.paneCount) == [1, 2, 2, 4])
    }

    @Test func aLayoutThatDoesNotFitItsPanesBecomesOneThatDoes() {
        #expect(TabLayout.fitting(paneCount: 1, preferring: .quad) == .single)
        #expect(TabLayout.fitting(paneCount: 2, preferring: .down) == .down)
        #expect(TabLayout.fitting(paneCount: 2, preferring: .right) == .right)
        #expect(TabLayout.fitting(paneCount: 2, preferring: .single) == .right)
        #expect(TabLayout.fitting(paneCount: 2, preferring: .quad) == .right)
        #expect(TabLayout.fitting(paneCount: 3, preferring: .right) == .quad)
        #expect(TabLayout.fitting(paneCount: 4, preferring: .single) == .quad)
    }

    @Test func dividerSharesAreSane() {
        #expect(SplitSizes.equal == SplitSizes(col: 0.5, row: 0.5))
        #expect(SplitSizes(col: 0.3, row: 0.7).col == 0.3)
        // a share outside the open range, or not a number, is the middle: never a pane of no width
        for bad in [0.0, 1.0, -0.2, 1.7, .nan, .infinity] { #expect(SplitSizes(col: bad, row: bad) == .equal) }
    }

    @Test func dividerSharesDecodeLeniently() throws {
        let decoder = JSONDecoder()
        #expect(try decoder.decode(SplitSizes.self, from: Data(#"{"col":0.25,"row":0.6}"#.utf8)) == SplitSizes(col: 0.25, row: 0.6))
        #expect(try decoder.decode(SplitSizes.self, from: Data(#"{"col":0.25}"#.utf8)) == SplitSizes(col: 0.25, row: 0.5))
        #expect(try decoder.decode(SplitSizes.self, from: Data(#"{"col":"wide","row":9}"#.utf8)) == .equal)
        #expect(try decoder.decode(SplitSizes.self, from: Data("{}".utf8)) == .equal)
    }
}

@Suite("Split layouts: where the panes lie")
struct SplitShapeTests {
    private let ids = (0..<4).map { _ in PaneID() }

    @Test func eachLayoutIsAGrid() {
        #expect(SplitShape(layout: .single, panes: [ids[0]]).rows == [[ids[0]]])
        #expect(SplitShape(layout: .right, panes: Array(ids[0..<2])).rows == [[ids[0], ids[1]]])
        #expect(SplitShape(layout: .down, panes: Array(ids[0..<2])).rows == [[ids[0]], [ids[1]]])
        #expect(SplitShape(layout: .quad, panes: ids).rows == [[ids[0], ids[1]], [ids[2], ids[3]]])
    }

    @Test func aGridOfThreeHasTwoOnTopAndOneSpanningTheBottom() {
        let shape = SplitShape(layout: .quad, panes: Array(ids[0..<3]))
        #expect(shape.rows == [[ids[0], ids[1]], [ids[2]]])
        #expect(shape.hasColumnDivider && shape.hasRowDivider)
    }

    @Test func whichDividersALayoutHas() {
        let single = SplitShape(layout: .single, panes: [ids[0]])
        #expect(!single.hasColumnDivider && !single.hasRowDivider)
        let right = SplitShape(layout: .right, panes: Array(ids[0..<2]))
        #expect(right.hasColumnDivider && !right.hasRowDivider)
        let down = SplitShape(layout: .down, panes: Array(ids[0..<2]))
        #expect(!down.hasColumnDivider && down.hasRowDivider)
        let quad = SplitShape(layout: .quad, panes: ids)
        #expect(quad.hasColumnDivider && quad.hasRowDivider && quad.columnCount == 2 && quad.rowCount == 2)
    }

    @Test func aLayoutThatDisagreesWithItsPanesIsDrawnForThePanesThereAre() {
        // never a crash on a damaged tab: the panes that exist are laid out, at most four
        #expect(SplitShape(layout: .quad, panes: [ids[0]]).rows == [[ids[0]]])
        #expect(SplitShape(layout: .quad, panes: Array(ids[0..<2])).rows == [[ids[0], ids[1]]])
        #expect(SplitShape(layout: .single, panes: Array(ids[0..<2])).rows == [[ids[0], ids[1]]])
        #expect(SplitShape(layout: .down, panes: ids).rows == [[ids[0]], [ids[1]]])
        #expect(SplitShape(layout: .quad, panes: ids + [PaneID()]).ids == ids)
        #expect(SplitShape(layout: .single, panes: []).rows.isEmpty)
    }

    @Test func readingOrderIsThePaneNumbers() {
        #expect(SplitShape(layout: .quad, panes: ids).ids == ids)
    }

    @Test func nextAndPreviousWrapAround() {
        let q = SplitShape(layout: .quad, panes: ids)
        #expect(q.next(after: ids[0]) == ids[1] && q.next(after: ids[3]) == ids[0])
        #expect(q.previous(before: ids[1]) == ids[0] && q.previous(before: ids[0]) == ids[3])
        let one = SplitShape(layout: .single, panes: [ids[0]])
        #expect(one.next(after: ids[0]) == nil && one.previous(before: ids[0]) == nil)
        #expect(q.next(after: PaneID()) == nil)
    }
}

@Suite("Split layouts: changing the layout")
struct SplitSwitchTests {
    @Test func aNewPaneCopiesTheActivePane() {
        var t = tab(.single, panes: 1)
        t.panes[0].navigate(to: u("/p0/inner"))
        t.panes[0].navigate(to: u("/p0/inner/deep"), select: [u("/p0/inner/deep/a.txt")])
        t.panes[0].viewMode = "icon"
        t.panes[0].sort = SortSpec(.size, ascending: false)
        t.panes[0].showHidden = true
        let change = t.setLayout(.right)
        #expect(t.layout == .right && t.panes.count == 2 && change.added == [t.panes[1].id] && change.removed.isEmpty)
        let copy = t.panes[1]
        #expect(copy.path == u("/p0/inner/deep") && copy.viewMode == "icon" && copy.showHidden)
        #expect(copy.sort == SortSpec(.size, ascending: false))
        // …but it starts its own life: no history, no selection
        #expect(copy.history == [u("/p0/inner/deep")] && !copy.canGoBack && copy.selection.isEmpty && copy.search == nil)
        #expect(copy.id != t.panes[0].id)
        #expect(t.activePaneID == t.panes[0].id)  // splitting does not move the keyboard
    }

    @Test func aNewPaneCopiesTheActivePaneNotTheFirstOne() {
        var t = tab(.right, panes: 2, active: 1)
        t.panes[1].viewMode = "column"
        t.setLayout(.quad)
        #expect(paths(t) == ["/p0", "/p1", "/p1", "/p1"])
        #expect(t.panes[2].viewMode == "column" && t.panes[3].viewMode == "column")
    }

    @Test func goingToFourPanesAddsThreeFromSingleAndTwoFromASplit() {
        var t = tab(.single, panes: 1)
        #expect(t.setLayout(.quad).added.count == 3 && t.panes.count == 4 && t.layout == .quad)
        var s = tab(.down, panes: 2)
        #expect(s.setLayout(.quad).added.count == 2 && s.panes.count == 4)
    }

    @Test func rightAndDownKeepTheSamePanes() {
        var t = tab(.right, panes: 2, active: 1)
        let ids = t.panes.map(\.id)
        let change = t.setLayout(.down)
        #expect(change.isEmpty && t.layout == .down && t.panes.map(\.id) == ids && t.activePaneID == ids[1])
    }

    @Test func aGridOfThreePanesGrowsBackToFour() {
        var t = tab(.quad, panes: 4)
        t.closePane(t.panes[3].id)
        #expect(t.layout == .quad && t.panes.count == 3)
        #expect(t.setLayout(.quad).added.count == 1 && t.panes.count == 4)
    }

    @Test func goingBackToSingleKeepsTheActivePane() {
        var t = tab(.quad, panes: 4, active: 2)
        let keep = t.panes[2].id
        let change = t.setLayout(.single)
        #expect(t.layout == .single && t.panes.map(\.id) == [keep] && t.activePaneID == keep)
        #expect(change.removed.count == 3 && change.added.isEmpty)
    }

    @Test func shrinkingKeepsTheActivePaneAndTheEarliestOthersInOrder() {
        var t = tab(.quad, panes: 4, active: 3)
        t.setLayout(.right)
        #expect(paths(t) == ["/p0", "/p3"] && t.activePaneID == t.panes[1].id)
        var u2 = tab(.quad, panes: 4, active: 1)
        u2.setLayout(.down)
        #expect(paths(u2) == ["/p0", "/p1"])
        var u3 = tab(.quad, panes: 4, active: 0)
        u3.setLayout(.right)
        #expect(paths(u3) == ["/p0", "/p1"])
    }

    @Test func keptPanesIsTheSameRuleForAnyoneWhoNeedsToKnowBeforehand() {
        let ids = (0..<4).map { _ in PaneID() }
        #expect(TabState.keptPanes(ids, active: ids[2], target: 2) == [ids[0], ids[2]])
        #expect(TabState.keptPanes(ids, active: ids[0], target: 1) == [ids[0]])
        #expect(TabState.keptPanes(ids, active: ids[3], target: 4) == ids)
    }

    @Test func theSameLayoutAgainChangesNothing() {
        var t = tab(.quad, panes: 4, active: 1)
        let before = t
        #expect(t.setLayout(.quad).isEmpty)
        #expect(t == before)
    }

    @Test func switchingThroughEveryLayoutNeverLosesTheActivePane() {
        var t = tab(.single, panes: 1)
        let first = t.activePaneID
        for layout in [TabLayout.quad, .right, .down, .quad, .single, .down, .single] {
            t.setLayout(layout)
            #expect(t.panes.count == layout.paneCount && t.panes.contains { $0.id == t.activePaneID })
        }
        #expect(t.activePaneID == first)
    }
}

@Suite("Split layouts: closing a pane")
struct SplitCloseTests {
    @Test func closingOneOfTwoMakesItSingle() {
        var t = tab(.right, panes: 2)
        let (gone, other) = (t.panes[0].id, t.panes[1].id)
        let change = t.closePane(gone)
        #expect(change == TabState.PaneChange(added: [], removed: [gone]))
        #expect(t.layout == .single && t.panes.map(\.id) == [other] && t.activePaneID == other)
    }

    @Test func theLastPaneIsNeverClosed() {
        var t = tab(.single, panes: 1)
        #expect(t.closePane(t.panes[0].id) == nil && t.panes.count == 1)
    }

    @Test func aPaneThatIsNotInTheTabIsNotClosed() {
        var t = tab(.right, panes: 2)
        #expect(t.closePane(PaneID()) == nil && t.panes.count == 2)
    }

    @Test func aGridOfFourKeepsItsGridWithThreePanes() {
        for index in 0..<4 {
            var t = tab(.quad, panes: 4)
            t.closePane(t.panes[index].id)
            #expect(t.layout == .quad && t.panes.count == 3)
        }
    }

    @Test func aGridOfThreeBecomesASplitRightWhenTheSpanningPaneGoes() {
        var t = tab(.quad, panes: 4)
        t.closePane(t.panes[3].id)  // three panes: two on top, [2] spanning the bottom
        t.closePane(t.panes[2].id)  // the one that spanned the bottom is gone: the top row is left
        #expect(t.layout == .right && paths(t) == ["/p0", "/p1"])
    }

    @Test func aGridOfThreeBecomesASplitDownWhenATopPaneGoes() {
        for gone in 0..<2 {
            var t = tab(.quad, panes: 4)
            t.closePane(t.panes[3].id)
            let survivors = t.panes.map(\.id).enumerated().filter { $0.offset != gone }.map(\.element)
            t.closePane(t.panes[gone].id)
            #expect(t.layout == .down && t.panes.map(\.id) == survivors)
        }
    }

    @Test func closingTheActivePaneActivatesTheOneBeforeIt() {
        var t = tab(.quad, panes: 4, active: 2)
        let before = t.panes[1].id
        t.closePane(t.panes[2].id)
        #expect(t.activePaneID == before)
    }

    @Test func closingTheFirstActivePaneActivatesTheNewFirst() {
        var t = tab(.right, panes: 2, active: 0)
        let second = t.panes[1].id
        t.closePane(t.panes[0].id)
        #expect(t.activePaneID == second)
    }

    @Test func closingAnotherPaneKeepsTheActiveOne() {
        var t = tab(.quad, panes: 4, active: 3)
        let active = t.activePaneID
        t.closePane(t.panes[0].id)
        #expect(t.activePaneID == active)
    }

    @Test func theSplitSizesSurviveAClose() {
        var t = tab(.right, panes: 2)
        t.split = SplitSizes(col: 0.3, row: 0.5)
        t.closePane(t.panes[1].id)
        #expect(t.split == SplitSizes(col: 0.3, row: 0.5))
    }
}

@Suite("Split layouts: the browser state")
struct SplitBrowserStateTests {
    @Test func theActiveTabIsSplitAndItsDividersRemembered() {
        var state = BrowserState(startPath: u("/a"))
        let change = state.setLayout(.quad)
        #expect(change.added.count == 3 && state.activeTab.layout == .quad && state.activeTab.panes.count == 4)
        state.setSplitSizes(SplitSizes(col: 0.7, row: 0.4))
        #expect(state.activeTab.split == SplitSizes(col: 0.7, row: 0.4))
        let gone = state.activeTab.panes[3].id
        #expect(state.closePane(gone)?.removed == [gone] && state.pane(gone) == nil)
    }

    @Test func eachPaneNavigatesOnItsOwn() {
        var state = BrowserState(startPath: u("/a"))
        state.setLayout(.right)
        let (p0, p1) = (state.activeTab.panes[0].id, state.activeTab.panes[1].id)
        state.navigate(p1, to: u("/b"))
        state.navigate(p1, to: u("/b/c"))
        #expect(state.pane(p0)!.path == u("/a") && state.pane(p1)!.path == u("/b/c"))
        state.goBack(p1)
        #expect(state.pane(p1)!.path == u("/b") && state.pane(p0)!.history == [u("/a")])
    }

    @Test func closingAPaneOfAnUnknownIdChangesNothing() {
        var state = BrowserState(startPath: u("/a"))
        state.setLayout(.right)
        let before = state
        #expect(state.closePane(PaneID()) == nil && state == before)
    }
}

@Suite("Split layouts: the session")
struct SplitSessionTests {
    @Test func theLayoutTheDividersAndTheActivePaneComeBack() {
        var t = tab(.quad, panes: 4, active: 2)
        t.split = SplitSizes(col: 0.35, row: 0.62)
        let saved = t.sessionSnapshot
        #expect(saved.layout == "quad" && saved.activePane == 2 && saved.split == SplitSizes(col: 0.35, row: 0.62))
        let restored = TabState(restoring: saved)!
        #expect(restored.layout == .quad && restored.panes.count == 4 && restored.split == t.split)
        #expect(restored.activePaneID == restored.panes[2].id)
        #expect(restored.panes.map { $0.path.path } == ["/p0", "/p1", "/p2", "/p3"])
    }

    @Test func aSplitDownComesBackAsOne() throws {
        var t = tab(.down, panes: 2)
        t.split = SplitSizes(col: 0.5, row: 0.25)
        let data = try JSONEncoder().encode(t.sessionSnapshot)
        let restored = TabState(restoring: try JSONDecoder().decode(SessionTab.self, from: data))!
        #expect(restored.layout == .down && restored.split.row == 0.25)
    }

    @Test func aFileFromBeforeSplitsHasNoDividersAndOneSinglePane() throws {
        let old = #"{"layout":"single","activePane":0,"panes":[{"path":"/a"}]}"#
        let saved = try JSONDecoder().decode(SessionTab.self, from: Data(old.utf8))
        #expect(saved.split == .equal)
        #expect(TabState(restoring: saved)!.layout == .single)
    }

    @Test func aLayoutThatDoesNotMatchItsPanesIsMended() {
        let one = SessionTab(layout: "quad", panes: [SessionPane(path: "/a")])
        #expect(TabState(restoring: one)!.layout == .single)
        let two = SessionTab(layout: "single", panes: [SessionPane(path: "/a"), SessionPane(path: "/b")])
        #expect(TabState(restoring: two)!.layout == .right)
        let three = SessionTab(layout: "right", panes: (0..<3).map { SessionPane(path: "/\($0)") })
        #expect(TabState(restoring: three)!.layout == .quad)
        let unknown = SessionTab(layout: "hexagon", panes: [SessionPane(path: "/a"), SessionPane(path: "/b")])
        #expect(TabState(restoring: unknown)!.layout == .right)
    }

    @Test func moreThanFourPanesAreCappedAtFour() {
        let many = SessionTab(layout: "quad", activePane: 6, panes: (0..<9).map { SessionPane(path: "/\($0)") })
        let restored = TabState(restoring: many)!
        #expect(restored.panes.count == 4 && restored.layout == .quad)
        #expect(restored.activePaneID == restored.panes[0].id)  // pane 6 is not there any more
    }
}

@Suite("Split layouts: the dividers")
struct SplitRatioTests {
    @Test func aPaneKeepsItsMinimum() {
        // 1000 px of room, 240 px minimum: the first pane may take 24 % … 76 %
        let (lo, hi) = SplitRatio.bounds(available: 1000, min: 240)
        #expect(lo == 0.24 && hi == 0.76)
        #expect(SplitRatio.clamp(0.1, available: 1000, min: 240) == 0.24)
        #expect(SplitRatio.clamp(0.95, available: 1000, min: 240) == 0.76)
        #expect(SplitRatio.clamp(0.5, available: 1000, min: 240) == 0.5)
    }

    @Test func boundsRoundInwardsSoBothPanesKeepTheirMinimum() {
        let available = 777.0
        let (lo, hi) = SplitRatio.bounds(available: available, min: 240)
        #expect(lo * available >= 240 && (1 - hi) * available >= 240)
    }

    @Test func tooLittleRoomForTwoMinimumPanesIsTheMiddle() {
        #expect(SplitRatio.bounds(available: 400, min: 240) == (0.5, 0.5))
        #expect(SplitRatio.clamp(0.9, available: 479, min: 240) == 0.5)
        #expect(SplitRatio.bounds(available: 480, min: 240) == (0.5, 0.5))
    }

    @Test func draggingMovesByTheShareOfThePixels() {
        #expect(SplitRatio.dragged(start: 0.5, deltaPx: 100, available: 1000, min: 240) == 0.6)
        #expect(SplitRatio.dragged(start: 0.5, deltaPx: -900, available: 1000, min: 240) == 0.24)
        #expect(SplitRatio.dragged(start: 0.5, deltaPx: 50, available: 0, min: 240) == 0.5)
    }

    @Test func aKeyMovesTwoPercentAndHomeEndGoToTheEnds() {
        #expect(SplitRatio.stepped(0.5, .more, available: 1000, min: 240) == 0.52)
        #expect(SplitRatio.stepped(0.5, .less, available: 1000, min: 240) == 0.48)
        #expect(SplitRatio.stepped(0.75, .more, available: 1000, min: 240) == 0.76)  // stops at the limit
        #expect(SplitRatio.stepped(0.5, .smallest, available: 1000, min: 240) == 0.24)
        #expect(SplitRatio.stepped(0.5, .largest, available: 1000, min: 240) == 0.76)
        #expect(SplitRatio.percent(0.5) == 50 && SplitRatio.percent(0.2449) == 24)
    }

    @Test func theWindowNeedsRoomForEveryColumnAndRow() {
        let ids = (0..<4).map { _ in PaneID() }
        let quad = SplitMetrics.minimumSize(of: SplitShape(layout: .quad, panes: ids), dividerThickness: 1)
        #expect(quad.width == 481 && quad.height == 321)
        let right = SplitMetrics.minimumSize(of: SplitShape(layout: .right, panes: Array(ids[0..<2])), dividerThickness: 1)
        #expect(right.width == 481 && right.height == 160)
        let single = SplitMetrics.minimumSize(of: SplitShape(layout: .single, panes: [ids[0]]), dividerThickness: 1)
        #expect(single.width == 240 && single.height == 160)
    }
}
