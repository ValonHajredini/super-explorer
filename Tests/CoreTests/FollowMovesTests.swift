import Foundation
import Testing

@testable import SuperExplorerCore

/// "Everything that remembers a path follows a moved, renamed or trashed folder" — the pure rules (Hap's `rebaseAll`,
/// `movesOf`, `trashLandings`, `withoutTrashed`) and what they do to a browser's panes.
@Suite("Follow moves — path rebasing")
struct PathRebaseTests {
    func move(_ from: String, _ to: String) -> PathMove { PathMove(from: PathUtil.url(from), to: PathUtil.url(to)) }
    func rebased(_ path: String, _ moves: [PathMove]) -> String { PathRebase.rebase(PathUtil.url(path), moves).path }

    @Test func aPathInsideAMovedFolderFollowsIt() {
        let moves = [move("/a/Proj", "/a/Proj2")]
        #expect(rebased("/a/Proj", moves) == "/a/Proj2")
        #expect(rebased("/a/Proj/src/main.swift", moves) == "/a/Proj2/src/main.swift")
        #expect(rebased("/a/Other", moves) == "/a/Other")
    }

    @Test func aNameThatMerelyStartsTheSameIsNotInside() {
        let moves = [move("/a/Proj", "/a/Proj2")]
        #expect(rebased("/a/Project", moves) == "/a/Project", "Project is not inside Proj")
        #expect(rebased("/a/Proj copy", moves) == "/a/Proj copy")
    }

    @Test func theInnermostMoveWinsAndNothingChains() {
        let moves = [move("/a", "/b"), move("/a/c", "/x")]
        #expect(rebased("/a/c/d", moves) == "/x/d", "the move of /a/c applies, /a → /b does not also apply")
        #expect(rebased("/a/e", moves) == "/b/e")
        // a path just moved TO /b is not moved again by /b → /c belonging to another item
        let swap = [move("/p/one", "/p/two"), move("/p/two", "/p/one")]
        #expect(rebased("/p/one/f", swap) == "/p/two/f")
        #expect(rebased("/p/two/f", swap) == "/p/one/f")
    }

    @Test func aMoveOfTheRootOrOntoItselfIsIgnored() {
        #expect(rebased("/a/b", [move("/", "/x")]) == "/a/b")
        #expect(rebased("/a/b", [move("/a", "/a")]) == "/a/b")
    }

    @Test func journalEntriesSayWhatMovedAndWhatWasTrashed() {
        let a = PathUtil.url("/p/a"), b = PathUtil.url("/p/b"), c = PathUtil.url("/q/c")
        let rename = JournalEntry(id: 1, op: .rename, items: [JournalItem(from: a, to: b)])
        #expect(PathRebase.moves(of: rename) == [PathMove(from: a, to: b)])
        let move = JournalEntry(id: 2, op: .move, items: [JournalItem(from: a, to: c), JournalItem(from: b, to: b)])
        #expect(PathRebase.moves(of: move) == [PathMove(from: a, to: c)], "an item that did not change place is no move")
        for op in [JournalOp.copy, .duplicate, .newFolder, .newFile, .trash] {
            #expect(PathRebase.moves(op: op, items: [JournalItem(from: a, to: b)]).isEmpty, "\(op) moves nothing")
        }
        let trash = JournalEntry(id: 3, op: .trash, items: [JournalItem(from: a, to: PathUtil.url("/.Trash/a"))])
        #expect(PathRebase.trashed(of: trash) == [a])
        #expect(PathRebase.trashed(of: rename).isEmpty)
    }

    @Test func aFolderInsideATrashedOneGoesToTheFolderThatHeldTheOutermost() {
        let trashed = [PathUtil.url("/w/proj"), PathUtil.url("/w/proj/src")]
        #expect(PathRebase.landing(of: PathUtil.url("/w/proj/src/deep"), trashed: trashed) == PathUtil.url("/w"), "the outermost one counts")
        #expect(PathRebase.landing(of: PathUtil.url("/w/proj"), trashed: trashed) == PathUtil.url("/w"))
        #expect(PathRebase.landing(of: PathUtil.url("/w/project"), trashed: trashed) == nil)
        #expect(PathRebase.landing(of: PathUtil.url("/w"), trashed: trashed) == nil)
    }

    @Test func nobodyKeepsATrashedItemSelected() {
        let kept = PathRebase.withoutTrashed(
            ["/w/a", "/w/proj", "/w/proj/x"].map(PathUtil.url), trashed: [PathUtil.url("/w/proj")])
        #expect(kept == [PathUtil.url("/w/a")])
    }
}

@Suite("Follow moves — panes")
struct PaneFollowTests {
    func state(at path: String) -> (BrowserState, PaneID) {
        let s = BrowserState(startPath: PathUtil.url(path))
        return (s, s.activePane.id)
    }

    @Test func aPaneInsideARenamedFolderFollowsAndItsHistoryDoes() {
        var (s, id) = state(at: "/w")
        s.navigate(id, to: PathUtil.url("/w/Proj"))
        s.navigate(id, to: PathUtil.url("/w/Proj/src"), select: [PathUtil.url("/w/Proj/src/a.txt")])
        let changed = s.followMoves([PathMove(from: PathUtil.url("/w/Proj"), to: PathUtil.url("/w/Proj2"))])
        #expect(changed == [id])
        let pane = s.pane(id)!
        #expect(pane.path == PathUtil.url("/w/Proj2/src"))
        #expect(pane.history == ["/w", "/w/Proj2", "/w/Proj2/src"].map(PathUtil.url))
        #expect(pane.historyIndex == 2, "the history keeps its shape")
        #expect(pane.selection == [PathUtil.url("/w/Proj2/src/a.txt")])
        #expect(pane.anchor == PathUtil.url("/w/Proj2/src/a.txt"))
    }

    @Test func aPaneAwayFromTheMoveIsLeftAlone() {
        var (s, id) = state(at: "/elsewhere")
        let before = s
        #expect(s.followMoves([PathMove(from: PathUtil.url("/w/a"), to: PathUtil.url("/w/b"))]).isEmpty)
        #expect(s == before)
        _ = id
    }

    @Test func everyTabsPaneFollows() {
        var (s, first) = state(at: "/w/Proj")
        s.openTab(at: PathUtil.url("/w/Proj/docs"))
        let second = s.activePane.id
        let changed = s.followMoves([PathMove(from: PathUtil.url("/w/Proj"), to: PathUtil.url("/archive/Proj"))])
        #expect(Set(changed) == [first, second])
        #expect(s.pane(second)?.path == PathUtil.url("/archive/Proj/docs"))
    }

    @Test func aPaneInsideATrashedFolderGoesToTheParent() {
        var (s, id) = state(at: "/w")
        s.navigate(id, to: PathUtil.url("/w/Proj"))
        s.navigate(id, to: PathUtil.url("/w/Proj/src"))
        s.setSelection(id, [PathUtil.url("/w/Proj/src/a.txt")])
        let changed = s.followTrashed([PathUtil.url("/w/Proj")])
        #expect(changed == [id])
        let pane = s.pane(id)!
        #expect(pane.path == PathUtil.url("/w"), "the parent, not an error page")
        #expect(pane.history == [PathUtil.url("/w")], "Back never leads to a dead place: the dead entries are gone and the neighbours merged")
        #expect(pane.historyIndex == 0)
        #expect(pane.selection.isEmpty)
    }

    @Test func historyAroundATrashedFolderKeepsTheLivePlaces() {
        var (s, id) = state(at: "/home")
        s.navigate(id, to: PathUtil.url("/w"))
        s.navigate(id, to: PathUtil.url("/w/Proj"))
        s.navigate(id, to: PathUtil.url("/w/other"))
        s.followTrashed([PathUtil.url("/w/Proj")])
        let pane = s.pane(id)!
        #expect(pane.path == PathUtil.url("/w/other"), "a pane that is not inside stays where it is")
        #expect(pane.history == ["/home", "/w", "/w/other"].map(PathUtil.url))
        #expect(pane.historyIndex == 2)
    }

    @Test func nothingTrashedChangesNothing() {
        var (s, _) = state(at: "/w")
        let before = s
        #expect(s.followTrashed([]).isEmpty)
        #expect(s.followTrashed([PathUtil.url("/x/y")]).isEmpty)
        #expect(s == before)
    }
}

@Suite("Undo — wording")
struct UndoWordingTests {
    func item(_ from: String?, _ to: String?) -> JournalItem { JournalItem(from: from.map(PathUtil.url), to: to.map(PathUtil.url)) }

    @Test func theEditMenuNamesWhatWouldBeUndone() {
        #expect(UndoWording.actionName(op: .move, items: [item("/a/x.txt", "/b/x.txt")]) == "Move of “x.txt”")
        #expect(UndoWording.actionName(op: .move, items: [item("/a/1", "/b/1"), item("/a/2", "/b/2"), item("/a/3", "/b/3")]) == "Move of 3 Items")
        #expect(UndoWording.actionName(op: .copy, items: [item("/a/x.txt", "/b/x 2.txt")]) == "Copy of “x 2.txt”", "a copy is named after the new item")
        #expect(UndoWording.actionName(op: .rename, items: [item("/a/old", "/a/new")]) == "Rename")
        #expect(UndoWording.actionName(op: .newFolder, items: [item(nil, "/a/untitled folder")]) == "New Folder")
        #expect(UndoWording.actionName(op: .newFile, items: [item(nil, "/a/untitled.txt")]) == "New File")
        #expect(UndoWording.actionName(op: .duplicate, items: [item("/a/x", "/a/x copy")]) == "Duplicate")
        #expect(UndoWording.actionName(op: .trash, items: [item("/a/x", "/.Trash/x")]) == "Move to Trash")
    }

    @Test func theSheetSaysWhatCouldNotBeDone() {
        let taken = UndoFailure(.nameTaken(PathUtil.url("/a/new.txt")))
        let none = UndoWording.alert(direction: .undo, op: .rename, items: [item("/a/old", "/a/new.txt")], done: 0, failures: [taken])
        #expect(none?.title == "Couldn’t undo the rename.")
        #expect(none?.detail == "An item named “new.txt” already exists in “a”.")
        let three = [item("/a/1", "/b/1"), item("/a/2", "/b/2"), item("/a/3", "/b/3")]
        let some = UndoWording.alert(direction: .redo, op: .move, items: three, done: 2, failures: [taken, taken])
        #expect(some?.title == "Redid the move for 2 of 3 items.")
        let moveOne = UndoWording.alert(direction: .undo, op: .move, items: [item("/a/x.txt", "/b/x.txt")], done: 0, failures: [taken])
        #expect(moveOne?.title == "Couldn’t undo the move of “x.txt”.")
        #expect(some?.detail == taken.sentence, "the same reason is said once")
        #expect(UndoWording.alert(direction: .undo, op: .rename, items: [item("/a/old", "/a/new")], done: 1, failures: []) == nil, "success is silent, like Finder")
        let changed = UndoFailure(.changed(PathUtil.url("/a/Work copy")))
        #expect(changed.sentence == "“Work copy” has changed since, so it was left alone.")
        #expect(changed.isStale && !taken.isStale)
    }
}

@Suite("Follow moves: the per-folder view memory")
struct FolderViewMemoryFollowTests {
    private func url(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }

    @Test("a renamed folder and the folders inside it keep their view under the new path")
    func renamedFolderKeepsItsView() {
        var memory = FolderViewMemory()
        memory.remember("icons", for: url("/Users/a/Photos"))
        memory.remember("columns", for: url("/Users/a/Photos/2026"))
        memory.remember("list", for: url("/Users/a/Docs"))
        memory.followMoves([PathMove(from: url("/Users/a/Photos"), to: url("/Users/a/Pictures"))])
        #expect(memory.mode(for: url("/Users/a/Pictures")) == "icons")
        #expect(memory.mode(for: url("/Users/a/Pictures/2026")) == "columns")
        #expect(memory.mode(for: url("/Users/a/Photos")) == nil && memory.mode(for: url("/Users/a/Photos/2026")) == nil)
        #expect(memory.mode(for: url("/Users/a/Docs")) == "list", "what did not move is untouched")
        #expect(memory.count == 3)
    }

    @Test("a move that touches nothing remembered changes nothing")
    func unrelatedMove() {
        var memory = FolderViewMemory()
        memory.remember("icons", for: url("/Users/a/Photos"))
        let before = memory
        memory.followMoves([PathMove(from: url("/Users/a/Other"), to: url("/Users/a/Elsewhere"))])
        memory.followMoves([])
        #expect(memory == before)
    }
}
