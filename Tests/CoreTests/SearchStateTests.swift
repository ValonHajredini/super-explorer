import Foundation
import Testing

@testable import SuperExplorerCore

/// The pane's search flag (S1): what LB1 reads, and the rules of Back / navigation around it (Hap's Q2.9).
@Suite("Pane search state")
struct SearchStateTests {
    private func state() -> (BrowserState, PaneID) {
        let s = BrowserState(startPath: URL(fileURLWithPath: "/Users/me/Documents"))
        return (s, s.activePane.id)
    }

    @Test func aPaneIsNotSearchingUntilTextIsTyped() {
        var (s, id) = state()
        #expect(s.activePane.search == nil && !s.activePane.isSearching)
        s.setSearch(id, SearchSpec(text: "auth"))
        #expect(s.activePane.isSearching && s.activePane.search?.text == "auth" && s.activePane.search?.scope == .subfolders)
        s.setSearch(id, SearchSpec(text: "   "))  // blank text ends it
        #expect(s.activePane.search == nil)
        s.setSearch(id, SearchSpec(text: "x"))
        s.setSearch(id, nil)
        #expect(s.activePane.search == nil)
    }

    @Test func navigatingAnywhereEndsTheSearch() {
        var (s, id) = state()
        s.setSearch(id, SearchSpec(text: "auth"))
        s.navigate(id, to: URL(fileURLWithPath: "/Users/me/Downloads"))
        #expect(s.activePane.search == nil)

        s.setSearch(id, SearchSpec(text: "auth"))
        s.navigate(id, to: URL(fileURLWithPath: "/Users/me/Downloads"))  // even to the folder it is already in
        #expect(s.activePane.search == nil && s.activePane.history.count == 2)

        s.setSearch(id, SearchSpec(text: "auth"))
        let wentUp = s.goUp(id)
        #expect(wentUp)
        #expect(s.activePane.search == nil && s.activePane.path.path == "/Users/me")
    }

    @Test func backClosesTheSearchFirstThenGoesOnInTheHistory() {
        var (s, id) = state()
        s.navigate(id, to: URL(fileURLWithPath: "/Users/me/Downloads"))
        s.setSearch(id, SearchSpec(text: "auth"))
        #expect(s.activePane.canGoBack)
        let closed = s.goBack(id)
        #expect(closed)
        #expect(s.activePane.search == nil)
        #expect(s.activePane.path.path == "/Users/me/Downloads" && s.activePane.historyIndex == 1)  // still in the folder
        let wentOn = s.goBack(id)  // Back again goes on
        #expect(wentOn)
        #expect(s.activePane.path.path == "/Users/me/Documents")
    }

    @Test func backIsAvailableOnAPaneWithNoHistoryWhileItSearches() {
        var (s, id) = state()
        #expect(!s.activePane.canGoBack)
        s.setSearch(id, SearchSpec(text: "auth"))
        #expect(s.activePane.canGoBack)
        let closed = s.goBack(id)
        #expect(closed)
        #expect(s.activePane.search == nil && !s.activePane.canGoBack)
        let again = s.goBack(id)
        #expect(!again)
    }

    @Test func forwardLeavesTheSearch() {
        var (s, id) = state()
        s.navigate(id, to: URL(fileURLWithPath: "/Users/me/Downloads"))
        s.goBack(id)
        s.setSearch(id, SearchSpec(text: "auth"))
        let forward = s.goForward(id)
        #expect(forward)
        #expect(s.activePane.search == nil && s.activePane.path.path == "/Users/me/Downloads")
    }

    @Test func aSearchIsNeverSavedAsTheFolderAndItsHitsAreNotTheFoldersSelection() {
        var (s, id) = state()
        let folder = URL(fileURLWithPath: "/Users/me/Documents")
        s.setSearch(id, SearchSpec(text: "auth"))
        s.setSelection(id, [folder.appendingPathComponent("auth.txt"), folder.appendingPathComponent("api/src/auth.ts")])
        let saved = s.activePane.sessionSnapshot
        #expect(saved.path == "/Users/me/Documents", "the folder is saved, not a search")
        #expect(saved.selection == ["/Users/me/Documents/auth.txt"], "a hit deeper down is not the folder's selection: \(saved.selection)")
        #expect(saved.anchor == nil, "the anchor was the deep hit")
        // a pane that does not search saves its selection as it is
        s.setSearch(id, nil)
        #expect(s.activePane.sessionSnapshot.selection.count == 2)
    }

    /// N1 × S1: a jump through the history (Forward, a line of the Back / Forward menu) ends the search BEFORE the entry being left
    /// remembers its selection — coming back brings the folder's own items, never hits from deeper down.
    @Test func aHistoryJumpOutOfASearchRemembersOnlyTheFoldersOwnItems() {
        var (s, id) = state()
        let folder = URL(fileURLWithPath: "/Users/me/Documents")
        s.navigate(id, to: URL(fileURLWithPath: "/Users/me/Downloads"))
        s.goBack(id)
        s.setSearch(id, SearchSpec(text: "auth"))
        s.setSelection(id, [folder.appendingPathComponent("api/src/auth.ts"), folder.appendingPathComponent("auth.txt")])
        let forward = s.goForward(id)
        #expect(forward)
        #expect(s.activePane.search == nil && s.activePane.path.path == "/Users/me/Downloads")
        let back = s.goBack(id)
        #expect(back)
        #expect(s.activePane.selection == [folder.appendingPathComponent("auth.txt")], "\(s.activePane.selection)")
        #expect(s.activePane.anchor == folder.appendingPathComponent("auth.txt"))

        // the same through the menu's jump
        s.setSearch(id, SearchSpec(text: "auth"))
        s.setSelection(id, [folder.appendingPathComponent("api/x/auth.md")])
        let jumped = s.go(id, toHistory: 1)
        #expect(jumped)
        #expect(s.activePane.search == nil && s.activePane.path.path == "/Users/me/Downloads")
        let jumpedBack = s.go(id, toHistory: 0)
        #expect(jumpedBack)
        #expect(s.activePane.selection.isEmpty && s.activePane.anchor == nil)
    }

    @Test func leavingASearchKeepsOnlyTheSelectedHitsThatAreInTheFolder() {
        var (s, id) = state()
        let folder = URL(fileURLWithPath: "/Users/me/Documents")
        s.setSearch(id, SearchSpec(text: "auth"))
        s.setSelection(id, [folder.appendingPathComponent("api/src/auth.ts"), folder.appendingPathComponent("auth.txt")])
        s.navigate(id, to: folder)  // the folder it is in: no history, the selection is what navigate was given
        #expect(s.activePane.search == nil && s.activePane.selection.isEmpty)
    }

    @Test func otherPanesKeepTheirSearch() {
        var (s, id) = state()
        s.setSearch(id, SearchSpec(text: "a", scope: .folder))
        #expect(s.activePane.search?.scope == .folder)
        s.setSearch(id, SearchSpec(text: "ab", scope: .mac))
        #expect(s.activePane.search == SearchSpec(text: "ab", scope: .mac))
    }
}

@Suite("Search environment")
struct SearchEnvironmentTests {
    @Test func theSpotlightStandInIsHonouredOnlyUnderE2E() {
        let real = URL(fileURLWithPath: "/Users/real", isDirectory: true)
        #expect(AppEnvironment(env: ["SE_SPOTLIGHT_ROOT": "/private/tmp/fx"], realHome: real).spotlightRoot == nil)
        #expect(AppEnvironment(env: ["SE_E2E": "1", "SE_SPOTLIGHT_ROOT": "/private/tmp/fx/"], realHome: real).spotlightRoot == PathUtil.url("/private/tmp/fx"))
        #expect(AppEnvironment(env: ["SE_E2E": "1"], realHome: real).spotlightRoot == nil)
    }
}
