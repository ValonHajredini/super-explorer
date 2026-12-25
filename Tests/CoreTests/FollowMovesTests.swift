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

    @Test func aChangeOfCaseOnlyIsFollowedLikeAnyRename() {
        // on a case-insensitive volume `proj` and `Proj` are one folder, but the name the panes show must be the new one
        let renamed = PathRebase.moves(op: .rename, items: [JournalItem(from: PathUtil.url("/a/proj"), to: PathUtil.url("/a/Proj"))])
        #expect(renamed == [move("/a/proj", "/a/Proj")], "not mistaken for a move onto itself")
        #expect(rebased("/a/proj", renamed) == "/a/Proj")
        #expect(rebased("/a/proj/src/main.swift", renamed) == "/a/Proj/src/main.swift")
        #expect(rebased("/a/project", renamed) == "/a/project" && rebased("/a/projects/x", renamed) == "/a/projects/x")
    }

    @Test func foldersThatShareTheStartOfANameAreToldApart() {
        let moves = [move("/a/b", "/x/b")]
        #expect(rebased("/a/bc", moves) == "/a/bc" && rebased("/a/bc/d", moves) == "/a/bc/d")
        #expect(rebased("/a/b/c", moves) == "/x/b/c" && rebased("/a/b", moves) == "/x/b")
        // the destination's own neighbours are not touched either
        #expect(rebased("/x/bc", moves) == "/x/bc")
        #expect(PathRebase.landing(of: PathUtil.url("/a/bc/d"), trashed: [PathUtil.url("/a/b")]) == nil, "…nor by a Trash of /a/b")
        #expect(PathRebase.withoutTrashed([PathUtil.url("/a/bc"), PathUtil.url("/a/b/in")], trashed: [PathUtil.url("/a/b")]) == [PathUtil.url("/a/bc")])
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

    /// The lookup table says what a comparison with every move said: `é` typed on a keyboard is the `é` of a disk, the first of two moves of
    /// one item counts, and the root is never moved or trashed (X28).
    @Test func theTableKnowsAPathByItsFolders() {
        let table = PathMoveTable([move("/a/Caf\u{E9}", "/b/Bar"), move("/a/Caf\u{E9}", "/never"), move("/a", "/"), move("/", "/x")])
        #expect(table.destination(of: "/a/Cafe\u{301}/menu.txt") == "/b/Bar/menu.txt")
        #expect(table.destination(of: "/a/other/deep") == "/other/deep" && table.destination(of: "/q") == nil && table.destination(of: "/") == nil)
        #expect(table.touches(folder: "/a") && table.touches(folder: "/a/Caf\u{E9}/in") && table.touches(folder: "/"), "/a was moved out of /")
        #expect(!table.touches(folder: "/b") && !table.touches(folder: "/q/a"))
        #expect(PathMoveTable([move("/a", "/a")]).isEmpty)
        let trash = TrashedPathTable([PathUtil.url("/a/Caf\u{E9}")])
        #expect(trash.holds("/a/Cafe\u{301}/menu.txt") && !trash.holds("/a") && !trash.holds("/a/Caf"))
    }

    /// 5,000 selected files are moved in a window with a day's history: every path only looks at its own folders. (Each was compared with
    /// each move: 1,000 files took ten seconds of the main thread. The budget is a hundred times what it takes now.)
    @Test(.timeLimit(.minutes(1))) func thousandsOfFilesAreFollowedAtOnce() {
        let moves = (0..<5_000).map { move("/u/Projects/app/files/item-\($0)", "/u/Archive/item-\($0)") }
        var state = BrowserState(startPath: PathUtil.url("/u"))
        let id = state.activePane.id
        for i in 0..<150 { state.navigate(id, to: PathUtil.url("/u/Projects/folder-\(i)")) }
        state.navigate(id, to: PathUtil.url("/u/Projects/app/files"))
        state.setSelection(id, moves.map(\.from))
        var views = FolderViewMemory()
        for i in 0..<FolderViewMemory.capacity { views.remember("icon", for: PathUtil.url("/u/Projects/folder-\(i)")) }
        let took = ContinuousClock().measure {
            #expect(state.followMoves(moves) == [id])
            views.followMoves(moves)
        }
        #expect(state.activePane.selection == moves.map(\.to))
        #expect(took < .seconds(8), "took \(took)")
        let trashed = ContinuousClock().measure { state.followTrashed(moves.map(\.to)) }
        #expect(state.activePane.selection.isEmpty && trashed < .seconds(4), "took \(trashed)")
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

    /// X28
    @Test("a terminal that was split: the folders of all its shells follow")
    func everyShellFollows() throws {
        var terminal = PaneState.terminal(in: PathUtil.url("/p/app"), partner: nil)
        let made = terminal.splitShell(terminal.primaryShell, along: .columns)
        let second = try #require(made)
        terminal.setShellFolder(second, PathUtil.url("/p/app/web"))
        var state = BrowserState(tab: TabState(panes: [terminal]))
        let changed = state.followMoves([PathMove(from: PathUtil.url("/p/app"), to: PathUtil.url("/p/site"))])
        let now = state.activePane
        #expect(changed == [terminal.id] && now.path == PathUtil.url("/p/site") && now.folder(ofShell: second) == PathUtil.url("/p/site/web"))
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

    @Test func aSearchInATrashedFolderEndsWhereThePaneLands() {
        var (s, id) = state(at: "/w")
        s.navigate(id, to: PathUtil.url("/w/Proj"))
        s.setSearch(id, SearchSpec(text: "main"))
        s.setSelection(id, [PathUtil.url("/w/Proj/src/main.swift")])  // a hit from deeper down
        s.followTrashed([PathUtil.url("/w/Proj")])
        let pane = s.pane(id)!
        #expect(pane.path == PathUtil.url("/w") && pane.search == nil, "the parent's own files, not hits of a folder in the Trash")
        #expect(pane.selection.isEmpty)
    }

    @Test func aSearchSurvivesWhatDoesNotMoveItsPane() {
        var (s, id) = state(at: "/w/Proj")
        s.setSearch(id, SearchSpec(text: "main"))
        s.setSelection(id, [PathUtil.url("/w/Proj/src/main.swift"), PathUtil.url("/w/Proj/old/main.swift")])
        s.followTrashed([PathUtil.url("/w/Proj/old")])  // one of the hits' folders goes
        #expect(s.pane(id)?.search == SearchSpec(text: "main"), "the pane stays, so does its search")
        #expect(s.pane(id)?.selection == [PathUtil.url("/w/Proj/src/main.swift")])
        s.followMoves([PathMove(from: PathUtil.url("/w/Proj"), to: PathUtil.url("/w/Proj2"))])
        #expect(s.pane(id)?.path == PathUtil.url("/w/Proj2") && s.pane(id)?.search == SearchSpec(text: "main"), "a renamed searched folder keeps its search")
        #expect(s.pane(id)?.selection == [PathUtil.url("/w/Proj2/src/main.swift")])
    }

    // MARK: what the history remembers (X28)

    func place(_ path: String) -> ScrollState { ScrollState(viewMode: "list", anchor: PathUtil.url(path), offset: -7, y: 900) }

    @Test("a folder that was renamed comes back as it was left: the files that were selected, the place it was scrolled to")
    func whatTheHistoryRemembersFollows() {
        var pane = PaneState(path: PathUtil.url("/a/Proj"))
        pane.selection = [PathUtil.url("/a/Proj/x"), PathUtil.url("/a/Proj/y")]
        pane.anchor = PathUtil.url("/a/Proj/y")
        pane.recordScroll(place("/a/Proj/row"))
        pane.navigate(to: PathUtil.url("/b"))
        let changed = pane.followMoves(PathMoveTable([PathMove(from: PathUtil.url("/a/Proj"), to: PathUtil.url("/a/New"))]))
        #expect(changed)
        pane.goBack()
        #expect(pane.path == PathUtil.url("/a/New"))
        #expect(pane.selection == [PathUtil.url("/a/New/x"), PathUtil.url("/a/New/y")] && pane.anchor == PathUtil.url("/a/New/y"))
        #expect(pane.rememberedScroll == place("/a/New/row"))
    }

    @Test("the pane is in the folder that gets another name: it knows where it is scrolled")
    func thePlaceInTheFolderItselfFollows() {
        var pane = PaneState(path: PathUtil.url("/a/Proj"))
        pane.selection = [PathUtil.url("/a/Proj/x")]
        pane.recordScroll(place("/a/Proj/row"))
        pane.followMoves(PathMoveTable([PathMove(from: PathUtil.url("/a"), to: PathUtil.url("/z"))]))
        #expect(pane.path == PathUtil.url("/z/Proj") && pane.rememberedScroll == place("/z/Proj/row"))
    }

    @Test("a file that was selected in a folder the pane left gets another name: it is the selected one on the way back")
    func aFileInAFolderOfTheHistoryIsRenamed() {
        var pane = PaneState(path: PathUtil.url("/a"))
        pane.selection = [PathUtil.url("/a/x"), PathUtil.url("/a/other")]
        pane.navigate(to: PathUtil.url("/b"))
        pane.followMoves(PathMoveTable([PathMove(from: PathUtil.url("/a/x"), to: PathUtil.url("/a/renamed"))]))
        pane.goBack()
        #expect(pane.selection == [PathUtil.url("/a/renamed"), PathUtil.url("/a/other")])
    }

    @Test("a dead place leaves the history: what the others remember stays theirs")
    func theMemoryKeepsStepWithTheHistory() {
        var pane = PaneState(path: PathUtil.url("/gone"))
        pane.selection = [PathUtil.url("/gone/x")]
        pane.navigate(to: PathUtil.url("/a"))
        pane.selection = [PathUtil.url("/a/one"), PathUtil.url("/a/trashed")]
        pane.recordScroll(place("/a/row"))
        pane.navigate(to: PathUtil.url("/b"))
        pane.followTrashed(TrashedPathTable([PathUtil.url("/gone"), PathUtil.url("/a/trashed")]))
        #expect(pane.history.map(\.path) == ["/a", "/b"] && pane.historyMemory.count == pane.history.count)
        pane.goBack()
        #expect(pane.path == PathUtil.url("/a") && pane.selection == [PathUtil.url("/a/one")], "not what /gone had selected: \(pane.selection)")
        #expect(pane.rememberedScroll == place("/a/row"))
        // …and going on from here still works
        pane.navigate(to: PathUtil.url("/a/one"))
        #expect(pane.historyMemory.count == pane.history.count)
    }

    @Test("the pane's own folder is trashed: nothing is known about where it lands")
    func theLandingFolderRemembersNothing() {
        var pane = PaneState(path: PathUtil.url("/a"))
        pane.navigate(to: PathUtil.url("/b/deep/er"))
        pane.recordScroll(place("/b/deep/er/row"))
        pane.followTrashed(TrashedPathTable([PathUtil.url("/b/deep")]))
        #expect(pane.path == PathUtil.url("/b") && pane.rememberedScroll == nil && pane.historyMemory.count == pane.history.count)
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
        #expect(UndoWording.actionName(op: .rename, items: [item("/a/old", "/a/new")]) == "Rename")
        #expect(UndoWording.actionName(op: .newFolder, items: [item(nil, "/a/untitled folder")]) == "New Folder")
        #expect(UndoWording.actionName(op: .newFile, items: [item(nil, "/a/untitled.txt")]) == "New File")
        // Finder's wording (its own string table): a duplicate names the item duplicated (not the copy), and moving to the Trash is a move
        #expect(UndoWording.actionName(op: .duplicate, items: [item("/a/x", "/a/x copy")]) == "Duplicate of “x”")
        #expect(UndoWording.actionName(op: .copy, items: [item("/a/x.txt", "/b/x 2.txt")]) == "Copy of “x.txt”", "the name the user copied")
        #expect(UndoWording.actionName(op: .duplicate, items: [item("/a/x", "/a/x copy"), item("/a/y", "/a/y copy")]) == "Duplicate of 2 Items")
        #expect(UndoWording.actionName(op: .trash, items: [item("/a/x", "/.Trash/x 2")]) == "Move of “x”", "named as it was, not as the Trash renamed it")
        #expect(UndoWording.actionName(op: .trash, items: [item("/a/x", "/.Trash/x"), item("/a/y", "/.Trash/y")]) == "Move of 2 Items")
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

@Suite("Follow moves: the per-folder sort and columns (L1)")
struct ListViewSettingsFollowTests {
    private func url(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }
    private func move(_ from: String, _ to: String) -> PathMove { PathMove(from: url(from), to: url(to)) }

    @Test("a renamed or moved folder and the folders inside it keep their sort; neighbours with a similar name do not move")
    func renamedFolderKeepsItsSort() {
        var settings = ListViewSettings()
        settings.remember(sort: SortSpec(.kind), for: "/Users/a/Proj")
        settings.remember(sort: SortSpec(.size, ascending: false), for: "/Users/a/Proj/src")
        settings.remember(sort: SortSpec(.dateModified), for: "/Users/a/Project")
        settings.remember(sort: SortSpec(.name), for: "/Users/a/Docs")  // also the last used
        settings.followMoves([move("/Users/a/Proj", "/Users/a/proj")])  // a change of case only
        #expect(settings.sort(for: "/Users/a/proj") == SortSpec(.kind))
        #expect(settings.sort(for: "/Users/a/proj/src") == SortSpec(.size, ascending: false))
        #expect(settings.folders["/Users/a/Proj"] == nil && settings.folders["/Users/a/Proj/src"] == nil)
        #expect(settings.sort(for: "/Users/a/Project") == SortSpec(.dateModified), "/Users/a/Project is not inside /Users/a/Proj")
        settings.followMoves([move("/Users/a/proj", "/Volumes/X/proj"), move("/Users/a/proj/src", "/Volumes/Y/src")])
        #expect(settings.sort(for: "/Volumes/Y/src") == SortSpec(.size, ascending: false), "the innermost move wins")
        #expect(settings.sort(for: "/Volumes/X/proj") == SortSpec(.kind) && settings.folders["/Volumes/X/proj/src"] == nil)
    }

    @Test("a moved folder's choice replaces what an earlier folder of that name left; nothing moved, nothing changes")
    func replacesAndIgnores() {
        var settings = ListViewSettings()
        settings.remember(sort: SortSpec(.kind), for: "/a/New")
        settings.remember(sort: SortSpec(.size), for: "/a/Old")
        settings.followMoves([move("/a/Old", "/a/New")])
        #expect(settings.sort(for: "/a/New") == SortSpec(.size) && settings.folders["/a/Old"] == nil)
        let before = settings
        settings.followMoves([move("/b/x", "/b/y")])
        settings.followMoves([])
        #expect(settings == before)
    }
}
