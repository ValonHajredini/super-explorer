import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("A pane that lists the files of a tag (T1, Hap's Q2.9)")
struct PaneTaggedFilesTests {
    private func state() -> (BrowserState, PaneID) {
        let s = BrowserState(startPath: URL(fileURLWithPath: "/Users/me/Projects"))
        return (s, s.activePane.id)
    }

    @Test func backClosesTheListAndStaysInTheFolder() {
        var (s, id) = state()
        s.navigate(id, to: URL(fileURLWithPath: "/Users/me/Documents"))
        s.setTaggedFiles(id, "Red")
        #expect(s.pane(id)?.taggedFiles == "Red")
        #expect(s.pane(id)?.canGoBack == true)
        // first Back: only the list closes
        let closed = s.goBack(id)
        #expect(closed)
        #expect(s.pane(id)?.taggedFiles == nil)
        #expect(s.pane(id)?.path.path == "/Users/me/Documents")
        // the next Back goes on in the history
        let wentBack = s.goBack(id)
        #expect(wentBack)
        #expect(s.pane(id)?.path.path == "/Users/me/Projects")
    }

    @Test func backIsAvailableInAListEvenAtTheStartOfTheHistory() {
        var (s, id) = state()
        #expect(s.pane(id)?.canGoBack == false)
        s.setTaggedFiles(id, "Urgent")
        #expect(s.pane(id)?.canGoBack == true)
        let closed = s.goBack(id)
        #expect(closed)
        #expect(s.pane(id)?.taggedFiles == nil)
        #expect(s.pane(id)?.canGoBack == false)
    }

    @Test func goingAnywhereEndsTheList() {
        var (s, id) = state()
        s.setTaggedFiles(id, "Red")
        s.navigate(id, to: URL(fileURLWithPath: "/Users/me/Projects"))  // the same folder counts too
        #expect(s.pane(id)?.taggedFiles == nil)
        s.setTaggedFiles(id, "Red")
        s.navigate(id, to: URL(fileURLWithPath: "/tmp"))
        #expect(s.pane(id)?.taggedFiles == nil)
        s.goBack(id)
        s.setTaggedFiles(id, "Blue")
        s.goForward(id)
        #expect(s.pane(id)?.taggedFiles == nil)
        s.setTaggedFiles(id, "Blue")
        s.goUp(id)
        #expect(s.pane(id)?.taggedFiles == nil)
    }

    @Test func openingTheListDropsTheSelection() {
        var (s, id) = state()
        s.setSelection(id, [URL(fileURLWithPath: "/Users/me/Projects/a.txt")])
        s.setTaggedFiles(id, "Red")
        #expect(s.pane(id)?.selection.isEmpty == true)
        s.setSelection(id, [URL(fileURLWithPath: "/Users/me/x.txt")])
        s.setTaggedFiles(id, "Red")  // the same tag again changes nothing
        #expect(s.pane(id)?.selection.count == 1)
        s.setTaggedFiles(id, "Blue")  // another tag: a new list
        #expect(s.pane(id)?.selection.isEmpty == true)
    }

    // MARK: one rule for both overlays (a search, S1, and a tag's list, T1)

    @Test func opensOneOverlayAtATime() {
        var (s, id) = state()
        s.setSearch(id, SearchSpec(text: "auth"))
        s.setTaggedFiles(id, "Red")  // the list takes the search's place
        #expect(s.pane(id)?.taggedFiles == "Red" && s.pane(id)?.search == nil)
        s.setSearch(id, SearchSpec(text: "auth"))  // and a search takes the list's
        #expect(s.pane(id)?.search != nil && s.pane(id)?.taggedFiles == nil)
        #expect(s.pane(id)?.hasOverlay == true)
    }

    @Test func backClosesWhicheverOverlayIsOpenBeforeItTouchesTheHistory() {
        var (s, id) = state()
        s.navigate(id, to: URL(fileURLWithPath: "/Users/me/Documents"))
        // a tag's list
        s.setTaggedFiles(id, "Red")
        let step1 = s.goBack(id)
        #expect(step1)
        #expect(s.pane(id)?.hasOverlay == false && s.pane(id)?.path.path == "/Users/me/Documents")
        // a search
        s.setSearch(id, SearchSpec(text: "auth"))
        let step2 = s.goBack(id)
        #expect(step2)
        #expect(s.pane(id)?.hasOverlay == false && s.pane(id)?.path.path == "/Users/me/Documents")
        // a list opened over a search: one Back closes it (the search was ended by opening it), the next goes on in the history
        s.setSearch(id, SearchSpec(text: "auth"))
        s.setTaggedFiles(id, "Blue")
        let step3 = s.goBack(id)
        #expect(step3)
        #expect(s.pane(id)?.hasOverlay == false && s.pane(id)?.path.path == "/Users/me/Documents")
        let step4 = s.goBack(id)
        #expect(step4)
        #expect(s.pane(id)?.path.path == "/Users/me/Projects")
    }

    @Test func leavingEitherOverlayKeepsOnlyTheSelectedItemsThatAreInTheFolder() {
        var (s, id) = state()
        let here = URL(fileURLWithPath: "/Users/me/Projects/a.txt")
        let elsewhere = URL(fileURLWithPath: "/Users/me/Documents/b.txt")
        // a tag's list: files from anywhere are selected; Back keeps the one that lives in the folder (Hap's closeTagView)
        s.setTaggedFiles(id, "Red")
        s.setSelection(id, [elsewhere, here], anchor: elsewhere)
        s.goBack(id)
        #expect(s.pane(id)?.selection == [here] && s.pane(id)?.anchor == here)
        // a search: the same rule, by the same code
        s.setSearch(id, SearchSpec(text: "a"))
        s.setSelection(id, [here, elsewhere], anchor: elsewhere)
        s.goBack(id)
        #expect(s.pane(id)?.selection == [here] && s.pane(id)?.anchor == here)
        // Escape / the banner's ✕ (`setTaggedFiles(nil)`): the same rule, not "nothing selected"
        s.setTaggedFiles(id, "Red")
        s.setSelection(id, [elsewhere, here], anchor: here)
        s.setTaggedFiles(id, nil)
        #expect(s.pane(id)?.hasOverlay == false && s.pane(id)?.selection == [here] && s.pane(id)?.anchor == here)
        // Forward out of a list too
        s.navigate(id, to: URL(fileURLWithPath: "/tmp"))
        s.goBack(id)
        s.setTaggedFiles(id, "Red")
        s.setSelection(id, [elsewhere])
        s.goForward(id)
        #expect(s.pane(id)?.taggedFiles == nil && s.pane(id)?.selection.isEmpty == true)
    }

    @Test func aTagsListIsNeverSavedAndItsFilesAreNotTheFoldersSelection() {
        var (s, id) = state()
        let here = URL(fileURLWithPath: "/Users/me/Projects/a.txt")
        s.setTaggedFiles(id, "Red")
        s.setSelection(id, [URL(fileURLWithPath: "/Users/me/Documents/b.txt"), here])
        let saved = s.pane(id)!.sessionSnapshot
        #expect(saved.path == "/Users/me/Projects" && saved.selection == [here.path])
    }

    @Test func backAtTheStartOfTheHistoryWithNothingOpenDoesNothing() {
        var (s, id) = state()
        #expect(s.pane(id)?.canGoBack == false)
        let again = s.goBack(id)
        #expect(again == false)
        #expect(s.pane(id)?.historyIndex == 0 && s.pane(id)?.path.path == "/Users/me/Projects")
    }
}
