import Foundation
import Testing

@testable import SuperExplorerCore

private func u(_ p: String) -> URL { PathUtil.url(p) }

@Suite("Pane navigation and history")
struct PaneStateTests {
    @Test func startsOnItsFolderWithNoHistoryToWalk() {
        let pane = PaneState(path: u("/Users/me"))
        #expect(pane.path == u("/Users/me"))
        #expect(!pane.canGoBack && !pane.canGoForward && pane.canGoUp)
        #expect(pane.selection.isEmpty)
    }

    @Test func navigateAddsHistoryAndBackForwardWalkIt() {
        var pane = PaneState(path: u("/a"))
        pane.navigate(to: u("/a/b"))
        pane.navigate(to: u("/a/b/c"))
        #expect(pane.path == u("/a/b/c") && pane.canGoBack && !pane.canGoForward)
        let back1 = pane.goBack()
        #expect(back1 && pane.path == u("/a/b"))
        let back2 = pane.goBack()
        #expect(back2 && pane.path == u("/a"))
        let back3 = pane.goBack()
        #expect(!back3)  // at the start
        let fwd = pane.goForward()
        #expect(fwd && pane.path == u("/a/b"))
        #expect(pane.canGoForward)
    }

    @Test func navigatingAfterBackDropsTheForwardHistory() {
        var pane = PaneState(path: u("/a"))
        pane.navigate(to: u("/a/b"))
        pane.navigate(to: u("/a/c"))
        pane.goBack()
        pane.navigate(to: u("/a/d"))
        #expect(!pane.canGoForward)
        #expect(pane.history == [u("/a"), u("/a/b"), u("/a/d")])
    }

    @Test func navigatingToTheCurrentFolderAddsNoHistory() {
        var pane = PaneState(path: u("/a"))
        pane.navigate(to: u("/a"))
        pane.navigate(to: u("/a/"))  // a trailing slash is the same folder
        #expect(pane.history == [u("/a")] && !pane.canGoBack)
    }

    @Test func replaceRewritesTheCurrentEntry() {
        var pane = PaneState(path: u("/a"))
        pane.navigate(to: u("/a/b"))
        pane.navigate(to: u("/moved"), replace: true)
        #expect(pane.history == [u("/a"), u("/moved")] && pane.path == u("/moved"))
    }

    @Test func goUpSelectsTheFolderWeCameFrom() {
        var pane = PaneState(path: u("/a/b/c"))
        let up = pane.goUp()
        #expect(up)
        #expect(pane.path == u("/a/b"))
        #expect(pane.selection == [u("/a/b/c")])
        #expect(pane.canGoBack)  // up is a navigation: Back returns
        pane.goBack()
        #expect(pane.path == u("/a/b/c") && pane.selection.isEmpty)
    }

    @Test func goUpStopsAtTheRoot() {
        var pane = PaneState(path: u("/top"))
        let up1 = pane.goUp()
        #expect(up1 && pane.path == u("/"))
        #expect(!pane.canGoUp)
        let up2 = pane.goUp()
        #expect(!up2 && pane.path == u("/"))
    }

    @Test func navigateAppliesSelectAndClearsOtherwise() {
        var pane = PaneState(path: u("/a"))
        pane.setSelectionForTest([u("/a/x")])
        pane.navigate(to: u("/a/b"), select: [u("/a/b/file")])
        #expect(pane.selection == [u("/a/b/file")])
        pane.navigate(to: u("/a/b/c"))
        #expect(pane.selection.isEmpty)
    }
}

extension PaneState {
    fileprivate mutating func setSelectionForTest(_ urls: [URL]) { selection = urls }
}

@Suite("Browser state: tabs and panes")
struct BrowserStateTests {
    @Test func startsWithOneTabAndOnePane() {
        let s = BrowserState(startPath: u("/Users/me"))
        #expect(s.tabs.count == 1 && s.activeTab.panes.count == 1)
        #expect(s.activePane.path == u("/Users/me") && s.activePane.viewMode == "list")
    }

    @Test func actionsTargetTheirPane() {
        var s = BrowserState(startPath: u("/a"))
        let id = s.activePane.id
        s.navigate(id, to: u("/a/b"))
        s.setSelection(id, [u("/a/b/x"), u("/a/b/y")])
        #expect(s.activePane.path == u("/a/b") && s.activePane.selection.count == 2)
        let back = s.goBack(id)
        #expect(back && s.activePane.path == u("/a") && s.activePane.selection.isEmpty)
        let fwd = s.goForward(id)
        #expect(fwd)
        let up = s.goUp(id)
        #expect(up && s.activePane.path == u("/a") && s.activePane.selection == [u("/a/b")])
    }

    @Test func tabsOpenActivateAndTheLastOneStays() {
        var s = BrowserState(startPath: u("/a"))
        let first = s.activeTabID
        let second = s.openTab(at: u("/b"))
        #expect(s.tabs.count == 2 && s.activeTabID == second && s.activePane.path == u("/b"))
        s.closeTab(second)
        #expect(s.tabs.count == 1 && s.activeTabID == first)
        s.closeTab(first)  // never closes the last one
        #expect(s.tabs.count == 1)
    }

    @Test func newTabsCopyViewModeSortAndHiddenFlag() {
        var s = BrowserState(startPath: u("/a"))
        let id = s.activePane.id
        s.setViewMode(id, "icon")
        s.setSort(id, SortSpec(.size, ascending: false))
        s.setShowHidden(id, true)
        s.openTab(at: u("/b"))
        #expect(s.activePane.viewMode == "icon" && s.activePane.sort == SortSpec(.size, ascending: false) && s.activePane.showHidden)
    }

    @Test func unknownPaneIdsAreIgnored() {
        var s = BrowserState(startPath: u("/a"))
        let before = s
        s.navigate(PaneID("nope"), to: u("/zzz"))
        #expect(s == before)
        let back = s.goBack(PaneID("nope"))
        #expect(!back)
    }
}
