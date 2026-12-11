import Foundation
import Testing

@testable import SuperExplorerCore

private func u(_ p: String) -> URL { PathUtil.url(p) }

@Suite("N1 · a view brings a folder back where it was left")
struct ScrollRestorationTests {
    let saved = ScrollState(viewMode: "list", anchor: u("/a/row40"), offset: -6, y: 1_234)

    @Test func theFirstFolderStartsAtTheTop() {
        var r = ScrollRestoration()
        r.folderChanged(to: u("/a"), remembered: nil, viewMode: "list")
        #expect(r.isPending)
        #expect(r.settle(rowsAreIn: true) == .top)
        #expect(!r.isPending && r.settle(rowsAreIn: true) == nil, "a restore runs once")
    }

    @Test func aRememberedPositionIsRestoredOnceTheRowsAreIn() {
        var r = ScrollRestoration()
        r.folderChanged(to: u("/a"), remembered: saved, viewMode: "list")
        #expect(r.settle(rowsAreIn: false) == nil, "the folder is still loading: it waits")
        #expect(r.isPending)
        #expect(r.settle(rowsAreIn: true) == .state(saved))
    }

    @Test func theSameFolderAgainChangesNothing() {
        var r = ScrollRestoration()
        r.folderChanged(to: u("/a"), remembered: saved, viewMode: "list")
        _ = r.settle(rowsAreIn: true)
        r.folderChanged(to: u("/a"), remembered: saved, viewMode: "list")  // any other update of the pane
        #expect(!r.isPending)
    }

    @Test func aNewFolderWithNothingRememberedStartsAtTheTop() {
        var r = ScrollRestoration()
        r.folderChanged(to: u("/a"), remembered: saved, viewMode: "list")
        _ = r.settle(rowsAreIn: true)
        r.folderChanged(to: u("/a/b"), remembered: nil, viewMode: "list")
        #expect(r.settle(rowsAreIn: true) == .top)
    }

    @Test func aPositionAnotherViewWroteMeansNothingHere() {
        var r = ScrollRestoration()
        r.folderChanged(to: u("/a"), remembered: saved, viewMode: "icon")
        #expect(r.settle(rowsAreIn: true) == .top)
    }

    @Test func aFolderChangedBeforeItsRowsArrivedRestartsTheRestore() {
        var r = ScrollRestoration()
        r.folderChanged(to: u("/a"), remembered: saved, viewMode: "list")
        r.folderChanged(to: u("/b"), remembered: nil, viewMode: "list")  // Back, Back before /a listed
        #expect(r.settle(rowsAreIn: true) == .top)
    }
}
