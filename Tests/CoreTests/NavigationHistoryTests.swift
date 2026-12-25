import Foundation
import Testing

@testable import SuperExplorerCore

private func u(_ p: String) -> URL { PathUtil.url(p) }

private func scroll(_ name: String, offset: Double = 0, y: Double = 0) -> ScrollState {
    ScrollState(viewMode: "list", anchor: u("/a/\(name)"), offset: offset, y: y)
}

@Suite("N1 · Back and Forward bring a folder back as it was left")
struct NavigationHistoryTests {
    @Test func backRestoresTheSelectionOfTheFolderWeLeft() {
        var pane = PaneState(path: u("/a"))
        pane.selection = [u("/a/one"), u("/a/two")]
        pane.anchor = u("/a/two")
        pane.navigate(to: u("/a/b"))
        #expect(pane.selection.isEmpty, "a new folder starts with nothing selected")
        pane.selection = [u("/a/b/x")]
        pane.goBack()
        #expect(pane.path == u("/a") && pane.selection == [u("/a/one"), u("/a/two")] && pane.anchor == u("/a/two"))
        pane.goForward()
        #expect(pane.path == u("/a/b") && pane.selection == [u("/a/b/x")])
    }

    @Test func aSelectionMadeByANavigationIsWhatBackBringsBack() {
        // Up selects the folder we came from; going Back and Forward again shows it selected, as it was left
        var pane = PaneState(path: u("/a/b"))
        pane.goUp()
        #expect(pane.path == u("/a") && pane.selection == [u("/a/b")])
        pane.navigate(to: u("/a/c"))
        pane.goBack()
        #expect(pane.path == u("/a") && pane.selection == [u("/a/b")])
    }

    @Test func theScrollPositionTheViewRecordsComesBackWithTheEntry() {
        var pane = PaneState(path: u("/a"))
        pane.recordScroll(scroll("row40", offset: -6, y: 1_234))
        pane.navigate(to: u("/a/b"))
        #expect(pane.rememberedScroll == nil, "a folder we walk into starts at the top")
        pane.recordScroll(scroll("deep"))
        pane.goBack()
        #expect(pane.rememberedScroll == scroll("row40", offset: -6, y: 1_234))
        pane.goForward()
        #expect(pane.rememberedScroll == scroll("deep"))
    }

    /// The memory of an entry Back once brought was still there when its view was made anew later — after a search, another view — and sent the
    /// list to the place of that time, away from what was selected since (X28).
    @Test func theRememberedPlaceGoesWithWhatWasSelectedThere() {
        var pane = PaneState(path: u("/a"))
        pane.selection = [u("/a/x")]
        pane.recordScroll(scroll("x"))
        pane.navigate(to: u("/a/b"))
        pane.goBack()
        #expect(pane.selection == [u("/a/x")] && pane.rememberedScroll == scroll("x"))
        pane.selection = [u("/a/far-away")]
        #expect(pane.rememberedScroll == nil, "something else is selected: a new view shows that")
        // another view takes the place of this one: from now on this is the place, with this selection
        pane.recordScroll(scroll("far-away"))
        #expect(pane.rememberedScroll == scroll("far-away"))
        pane.selection = []
        #expect(pane.rememberedScroll == nil)
        pane.selection = [u("/a/far-away")]  // a search ended and gave the folder's selection back
        #expect(pane.rememberedScroll == scroll("far-away"))
    }

    @Test func walkingIntoAFolderAgainStartsAtTheTop() {
        var pane = PaneState(path: u("/a"))
        pane.navigate(to: u("/a/b"))
        pane.recordScroll(scroll("seen"))
        pane.goBack()
        pane.navigate(to: u("/a/b"))  // a fresh navigation: the forward entry (with its memory) is gone
        #expect(pane.rememberedScroll == nil && pane.selection.isEmpty)
    }

    @Test func aFolderThatMovedLosesWhatItRemembered() {
        var pane = PaneState(path: u("/a"))
        pane.selection = [u("/a/x")]
        pane.navigate(to: u("/a/b"))
        pane.goBack()
        pane.recordScroll(scroll("x"))
        pane.navigate(to: u("/moved"), replace: true)
        #expect(pane.rememberedScroll == nil)
        pane.navigate(to: u("/elsewhere"))
        pane.goBack()
        #expect(pane.path == u("/moved") && pane.selection.isEmpty)
    }

    @Test func staysTheSameLengthAsTheHistory() {
        var pane = PaneState(path: u("/a"))
        for name in ["b", "c", "d"] { pane.navigate(to: u("/a/\(name)")) }
        pane.goBack()
        pane.goBack()
        pane.navigate(to: u("/a/z"))
        #expect(pane.historyMemory.count == pane.history.count)
        #expect(pane.history == [u("/a"), u("/a/b"), u("/a/z")])
    }

    @Test func theOldestEntriesGoPastTheLimitAndKeepTheirMemoryAligned() {
        var pane = PaneState(path: u("/start"))
        for i in 0..<(PaneState.historyLimit + 10) {
            pane.selection = [u("/f\(i)/mark")]
            pane.navigate(to: u("/f\(i)"))
        }
        #expect(pane.history.count == PaneState.historyLimit && pane.historyMemory.count == PaneState.historyLimit)
        #expect(pane.historyIndex == PaneState.historyLimit - 1)
        // Entry /f<i> remembered the mark made just before the move to /f<i+1>: still true for what is left
        let last = PaneState.historyLimit + 9
        pane.goBack()
        #expect(pane.path == u("/f\(last - 1)"))
        #expect(pane.selection == [u("/f\(last)/mark")])
        #expect(pane.history.first == u("/f10"), "the ten oldest entries were dropped")
    }

    @Test func menusListTheNearestFolderFirst() {
        var pane = PaneState(path: u("/a"))
        for name in ["b", "c", "d"] { pane.navigate(to: u("/a/\(name)")) }
        #expect(pane.backItems().map(\.url) == [u("/a/c"), u("/a/b"), u("/a")])
        #expect(pane.backItems().map(\.index) == [2, 1, 0])
        #expect(pane.forwardItems().isEmpty)
        pane.goBack()
        pane.goBack()
        #expect(pane.backItems().map(\.url) == [u("/a")])
        #expect(pane.forwardItems().map(\.url) == [u("/a/c"), u("/a/d")])
        #expect(pane.forwardItems(limit: 1).map(\.url) == [u("/a/c")])
    }

    @Test func aMenuPickWalksStraightToThatEntry() {
        var pane = PaneState(path: u("/a"))
        for name in ["b", "c", "d"] { pane.navigate(to: u("/a/\(name)")) }
        let jumped = pane.go(to: 0)
        #expect(jumped && pane.path == u("/a") && pane.canGoForward)
        #expect(pane.forwardItems().map(\.index) == [1, 2, 3], "everything we skipped is still ahead")
        let same = pane.go(to: 0)
        #expect(!same, "the current entry is no move")
        let outside = pane.go(to: 9)
        #expect(!outside)
    }

    @Test func browserStateRoutesMenuPicksAndScrollToThePane() {
        var s = BrowserState(startPath: u("/a"))
        let id = s.activePane.id
        s.recordScroll(id, scroll("a1"))
        s.navigate(id, to: u("/a/b"))
        s.navigate(id, to: u("/a/c"))
        let jumped = s.go(id, toHistory: 0)
        #expect(jumped && s.activePane.rememberedScroll == scroll("a1"))
        let unknown = s.go(PaneID("nope"), toHistory: 0)
        #expect(!unknown)
    }
}
