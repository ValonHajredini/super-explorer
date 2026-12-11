import Foundation
import Testing

@testable import SuperExplorerCore

private func u(_ p: String) -> URL { PathUtil.url(p) }

@Suite("Session: snapshot and restore")
struct SessionTests {
    private func pane() -> PaneState {
        var p = PaneState(path: u("/a"), viewMode: "icon", sort: SortSpec(.size, ascending: false), showHidden: true)
        p.navigate(to: u("/a/b"))
        p.navigate(to: u("/a/b/c"), select: [u("/a/b/c/x.txt"), u("/a/b/c/y.txt")])
        p.goBack()
        p.setForTest(selection: [u("/a/b/n.txt")])
        return p
    }

    @Test func aPaneComesBackWithFolderHistoryViewSortAndSelection() {
        let original = pane()
        let restored = PaneState(restoring: original.sessionSnapshot)
        #expect(restored.path == original.path)
        #expect(restored.history == original.history && restored.historyIndex == original.historyIndex)
        #expect(restored.canGoBack && restored.canGoForward)
        #expect(restored.selection == original.selection && restored.anchor == original.anchor)
        #expect(restored.viewMode == "icon" && restored.showHidden)
        #expect(restored.sort == SortSpec(.size, ascending: false))
    }

    @Test func aTabAndAWholeSessionSurviveJSON() throws {
        var state = BrowserState(startPath: u("/a"))
        state.navigate(state.activePane.id, to: u("/a/b"))
        let tab = state.sessionTab
        let session = SessionSnapshot(windows: [
            SessionWindow(
                frame: SessionFrame(x: 10, y: 20, width: 900, height: 600), isFullScreen: true, selectedTab: 1, tabs: [tab, tab])
        ])
        let data = try JSONEncoder().encode(session)
        let back = try JSONDecoder().decode(SessionSnapshot.self, from: data)
        #expect(back == session)
        let restored = try #require(BrowserState(restoring: back.windows[0].tabs[1]))
        #expect(restored.activePane.path == u("/a/b") && restored.activePane.canGoBack)
        #expect(restored.tabs.count == 1)
    }

    /// N1 keeps a memory (selection, scroll) per history entry, always as long as the history: a restored pane whose history has
    /// several entries must be able to go Back / Forward, report a scroll and navigate without reading past the memory's end.
    @Test func aRestoredHistoryCanBeWalkedAndRemembersAgain() {
        var restored = PaneState(restoring: pane().sessionSnapshot)
        #expect(restored.historyMemory.count == restored.history.count)
        #expect(restored.rememberedScroll == nil, "nothing is remembered across a relaunch")
        restored.recordScroll(ScrollState(viewMode: "list", anchor: u("/a/b/n.txt"), offset: 4, y: 120))
        #expect(restored.goForward() && restored.path == u("/a/b/c"))
        #expect(restored.goBack() && restored.path == u("/a/b"))
        #expect(restored.rememberedScroll?.y == 120, "the scroll recorded after the restore comes back")
        #expect(restored.selection == [u("/a/b/n.txt")], "…and the selection the session restored")
        #expect(restored.goBack() && restored.path == u("/a") && restored.selection.isEmpty)
        restored.navigate(to: u("/z"))
        #expect(restored.historyMemory.count == restored.history.count && restored.history == [u("/a"), u("/z")])
    }

    @Test func aNonsenseHistoryIsReplacedByJustTheFolder() {
        for bad in [
            SessionPane(path: "/a/b", history: [], historyIndex: 0),
            SessionPane(path: "/a/b", history: ["/a", "/a/b"], historyIndex: 5),
            SessionPane(path: "/a/b", history: ["/a", "/x"], historyIndex: 1),  // the current entry is not the path
        ] {
            let restored = PaneState(restoring: bad)
            #expect(restored.path == u("/a/b"))
            #expect(restored.history == [u("/a/b")] && restored.historyIndex == 0)
        }
    }

    @Test func aLongHistoryIsCappedAroundTheCurrentFolder() {
        var p = PaneState(path: u("/f0"))
        for i in 1...300 { p.navigate(to: u("/f\(i)")) }
        p.goBack()
        let snapshot = p.sessionSnapshot
        #expect(snapshot.history.count <= 2 * PaneState.sessionHistoryReach + 1)
        #expect(snapshot.history[snapshot.historyIndex] == "/f299")
        let restored = PaneState(restoring: snapshot)
        #expect(restored.path == u("/f299") && restored.canGoBack && restored.canGoForward)
    }

    @Test func aHugeSelectionIsNotStored() {
        var p = PaneState(path: u("/big"))
        p.selection = (0..<(PaneState.sessionSelectionLimit + 1)).map { u("/big/f\($0)") }
        #expect(p.sessionSnapshot.selection.isEmpty)
        p.selection = Array(p.selection.prefix(PaneState.sessionSelectionLimit))
        #expect(p.sessionSnapshot.selection.count == PaneState.sessionSelectionLimit)
    }

    @Test func aTabWithoutPanesRestoresToNothing() {
        #expect(BrowserState(restoring: SessionTab(panes: [])) == nil)
    }

    @Test func theActivePaneIsClampedToTheTabsPanes() throws {
        let tab = SessionTab(activePane: 7, panes: [SessionPane(path: "/a"), SessionPane(path: "/b")])
        let state = try #require(BrowserState(restoring: tab))
        #expect(state.activePane.path == u("/a"))
    }

    @Test func aNewerFileOrAWindowWithoutTabsIsNotRestored() {
        let tabbed = SessionWindow(frame: SessionFrame(x: 0, y: 0, width: 800, height: 500), tabs: [SessionTab(panes: [SessionPane(path: "/a")])])
        let empty = SessionWindow(frame: tabbed.frame, tabs: [])
        #expect(SessionSnapshot(windows: [tabbed, empty]).restorableWindows == [tabbed])
        #expect(SessionSnapshot(windows: [tabbed], version: SessionSnapshot.currentVersion + 1).restorableWindows.isEmpty)
    }

    @Test func aDamagedFileCannotOpenThousandsOfWindows() {
        let tab = SessionTab(panes: [SessionPane(path: "/a")])
        let frame = SessionFrame(x: 0, y: 0, width: 800, height: 600)
        let many = (0..<(SessionSnapshot.maxWindows + 10)).map { i in
            SessionWindow(frame: frame, selectedTab: 0, tabs: [SessionTab(panes: [SessionPane(path: "/w\(i)")])])
        }
        let restorable = SessionSnapshot(windows: many).restorableWindows
        #expect(restorable.count == SessionSnapshot.maxWindows)
        #expect(restorable.last == many.last, "the frontmost windows are the ones kept")

        let crowded = SessionWindow(frame: frame, selectedTab: 500, tabs: Array(repeating: tab, count: SessionSnapshot.maxTabsPerWindow + 50))
        let kept = SessionSnapshot(windows: [crowded]).restorableWindows[0]
        #expect(kept.tabs.count == SessionSnapshot.maxTabsPerWindow)
        #expect(kept.validSelectedTab == SessionSnapshot.maxTabsPerWindow - 1)
    }

    @Test func theSelectedTabIsClamped() {
        let tab = SessionTab(panes: [SessionPane(path: "/a")])
        #expect(SessionWindow(frame: SessionFrame(x: 0, y: 0, width: 1, height: 1), selectedTab: 9, tabs: [tab, tab]).validSelectedTab == 1)
        #expect(SessionWindow(frame: SessionFrame(x: 0, y: 0, width: 1, height: 1), selectedTab: -3, tabs: [tab, tab]).validSelectedTab == 0)
    }
}

@Suite("Session: a folder that vanished")
struct SessionSanitizerTests {
    /// The folders that exist in these tests.
    private func exists(_ paths: [String]) -> (URL) -> Bool {
        let set = Set(paths.map { PathUtil.normalize($0) })
        return { set.contains($0.path) }
    }

    @Test func aFolderThatIsGoneReopensAtItsNearestExistingParent() {
        let isFolder = exists(["/", "/Users", "/Users/me", "/Users/me/Projects"])
        #expect(SessionSanitizer.nearestExistingFolder(u("/Users/me/Projects/app/src"), isFolder: isFolder) == u("/Users/me/Projects"))
        #expect(SessionSanitizer.nearestExistingFolder(u("/Users/me/Projects"), isFolder: isFolder) == u("/Users/me/Projects"))
        #expect(SessionSanitizer.nearestExistingFolder(u("/Volumes/Gone/x"), isFolder: isFolder) == u("/"))
    }

    @Test func anExistingPaneIsLeftAsItIs() {
        let saved = SessionPane(
            path: "/a/b", history: ["/a", "/a/b"], historyIndex: 1, selection: ["/a/b/x"], anchor: "/a/b/x", viewMode: "icon")
        let isFolder = exists(["/a", "/a/b"])
        #expect(SessionSanitizer.sanitize(saved, isFolder: isFolder) == saved)
    }

    @Test func aVanishedCurrentFolderMovesToTheParentAndDropsTheSelection() {
        let saved = SessionPane(
            path: "/a/b/c", history: ["/a", "/a/b", "/a/b/c"], historyIndex: 2, selection: ["/a/b/c/x"], anchor: "/a/b/c/x")
        let result = SessionSanitizer.sanitize(saved, isFolder: exists(["/", "/a", "/a/b"]))
        #expect(result.path == "/a/b")
        // /a/b/c became /a/b, which the history already ends with: no repeated entry
        #expect(result.history == ["/a", "/a/b"] && result.historyIndex == 1)
        #expect(result.selection.isEmpty && result.anchor == nil)
    }

    @Test func vanishedHistoryEntriesAreDroppedAndTheIndexFollowsTheCurrentOne() {
        let saved = SessionPane(path: "/a/c", history: ["/a", "/gone", "/a/b", "/a/c", "/gone2"], historyIndex: 3)
        let result = SessionSanitizer.sanitize(saved, isFolder: exists(["/", "/a", "/a/b", "/a/c"]))
        #expect(result.history == ["/a", "/a/b", "/a/c"])
        #expect(result.historyIndex == 2 && result.path == "/a/c")
    }

    @Test func nothingSurvivingLeavesAPaneAtTheNearestExistingFolder() {
        let saved = SessionPane(path: "/Volumes/Disk/x", history: ["/Volumes/Disk/x"], historyIndex: 0)
        let result = SessionSanitizer.sanitize(saved, isFolder: exists(["/"]))
        #expect(result.path == "/" && result.history == ["/"] && result.historyIndex == 0)
    }

    @Test func aFolderOnADiskThatIsGoneReopensAtHome() {
        let home = u("/Users/me")
        let mounted = exists(["/", "/Users", "/Users/me", "/Volumes", "/Volumes/Backup"])
        let saved = SessionPane(
            path: "/Volumes/Stick/Photos/2024", history: ["/Users/me", "/Volumes/Stick", "/Volumes/Stick/Photos/2024"], historyIndex: 2,
            selection: ["/Volumes/Stick/Photos/2024/a.jpg"])
        let result = SessionSanitizer.sanitize(saved, home: home, isFolder: mounted)
        // not "/Volumes": the disk is gone, so the pane is where a new window would be, and Back does not lead onto the disk
        #expect(result.path == "/Users/me" && result.history == ["/Users/me"] && result.historyIndex == 0)
        #expect(result.selection.isEmpty)

        // a folder that is gone on a disk that is still there: its nearest parent, as before
        let onBackup = SessionPane(path: "/Volumes/Backup/Old/x")
        #expect(SessionSanitizer.sanitize(onBackup, home: home, isFolder: mounted).path == "/Volumes/Backup")
        // a pane that really was on /Volumes stays there
        #expect(SessionSanitizer.sanitize(SessionPane(path: "/Volumes"), home: home, isFolder: mounted).path == "/Volumes")
        // nothing of the path is left at all (only "/"): home too; and with no home to go to, the nearest folder
        #expect(SessionSanitizer.reopenFolder(u("/gone/deep/er"), home: home, isFolder: mounted) == home)
        #expect(SessionSanitizer.reopenFolder(u("/gone/deep/er"), home: u("/Users/nobody"), isFolder: mounted) == u("/"))
        // the test fixture's own "/Volumes"
        #expect(
            SessionSanitizer.reopenFolder(u("/tmp/vol/Stick/x"), home: home, mountRoots: [u("/tmp/vol")], isFolder: exists(["/", "/tmp", "/tmp/vol", "/Users/me"]))
                == home)
    }

    @Test func aFileFromAnotherVersionKeepsItsWindows() throws {
        // an older build's file: no selection, sort, view or full-screen keys, and a sort this build cannot read
        let json = """
            {"version":1,"windows":[{"frame":{"x":10,"y":20,"width":900,"height":600},
              "tabs":[{"panes":[{"path":"/a/b","sort":{"key":"a column from the future","ascending":"yes"},"futureField":[1,2]}],"future":true},
                      {"panes":[{"path":"/a","history":["/", "/a"],"historyIndex":1,"showHidden":true}],"activePane":0}]}]}
            """
        let snapshot = try JSONDecoder().decode(SessionSnapshot.self, from: Data(json.utf8))
        let window = try #require(snapshot.restorableWindows.first)
        #expect(window.tabs.count == 2 && !window.isFullScreen && window.selectedTab == 0)
        let first = window.tabs[0].panes[0]
        #expect(first.path == "/a/b" && first.history == ["/a/b"] && first.sort == .default && first.viewMode == "list" && !first.showHidden)
        let second = window.tabs[1].panes[0]
        #expect(second.history == ["/", "/a"] && second.historyIndex == 1 && second.showHidden)
        // what a window cannot come back without is still required
        #expect(throws: (any Error).self) {
            try JSONDecoder().decode(SessionSnapshot.self, from: Data(#"{"version":1,"windows":[{"tabs":[]}]}"#.utf8))
        }
    }

    @Test func eachFolderIsAskedAboutOnce() {
        var asked: [String: Int] = [:]
        let saved = SessionPane(path: "/a/b", history: ["/a", "/a/b", "/a", "/a/b"], historyIndex: 3)
        _ = SessionSanitizer.sanitize(saved) { url in
            asked[url.path, default: 0] += 1
            return true
        }
        #expect(asked.values.allSatisfy { $0 == 1 })
    }
}

extension PaneState {
    /// Tests set a selection the way a list would.
    fileprivate mutating func setForTest(selection urls: [URL]) {
        selection = urls
        anchor = urls.last
    }
}
