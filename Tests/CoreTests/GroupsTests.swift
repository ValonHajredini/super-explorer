import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Groups of folders (G1)")
struct GroupsTests {
    private func book() -> GroupBook {
        var b = GroupBook()
        b.create(id: "w", name: "Work", color: .blue, parent: "/p", folders: ["/p/Projects", "/p/Clients"])
        b.create(id: "m", name: "Media", color: .orange, parent: "/p", folders: ["/p/Photos"])
        b.create(id: "o", name: "Other", color: .green, parent: "/q", folders: ["/q/A"])
        return b
    }

    @Test func aGroupHoldsItsFoldersOnceAndHidesThemFromItsParent() {
        let b = book()
        #expect(b.groups(in: "/p").map(\.name) == ["Work", "Media"])
        #expect(b.groups(in: "/p/").map(\.id) == ["w", "m"])  // a trailing slash is the same folder
        #expect(b.groups(in: "/q").map(\.id) == ["o"])
        #expect(b.hiddenKeys(in: "/p") == ["/p/Projects", "/p/Clients", "/p/Photos"])
        #expect(b.hiddenKeys(in: "/nowhere").isEmpty)
        #expect(b.holding("/p/Clients")?.id == "w")
        #expect(b.holding("/p/Nothing") == nil)
    }

    @Test func keysIgnoreTrailingSlashesAndUnicodeForm() {
        #expect(GroupBook.key("/p/Caf\u{65}\u{301}/") == GroupBook.key("/p/Caf\u{E9}"))
        var b = GroupBook()
        b.create(id: "g", name: "G", color: .blue, parent: "/p", folders: ["/p/Caf\u{E9}"])
        let m101 = b.addFolders("g", [GroupFolder(path: "/p/Caf\u{65}\u{301}/")])
        #expect(m101.isEmpty)  // already held
        #expect(b.holding("/p/Caf\u{65}\u{301}")?.id == "g")
    }

    @Test func aBlankNameBecomesNewGroupAndNamesStayUniquePerFolder() {
        var b = GroupBook()
        #expect(b.uniqueName(in: "/p") == "New Group")
        b.create(id: "a", name: "   ", color: .blue, parent: "/p", folders: [])
        #expect(b.group("a")?.name == "New Group")
        #expect(b.uniqueName(in: "/p") == "New Group 2")
        b.create(id: "b", name: "", color: .blue, parent: "/p", folders: [])
        #expect(b.group("b")?.name == "New Group 2")
        #expect(b.uniqueName(in: "/p") == "New Group 3")
        #expect(b.uniqueName(in: "/other") == "New Group")  // another folder, free again
        b.create(id: "c", name: "  Work  ", color: .blue, parent: "/p", folders: [])
        #expect(b.group("c")?.name == "Work")
    }

    @Test func aFolderBelongsToOneGroupAtATime() {
        var b = book()
        let added = b.addFolders("m", [GroupFolder(path: "/p/Clients"), GroupFolder(path: "/p/New")])
        #expect(added == ["/p/Clients", "/p/New"])
        #expect(b.group("w")?.paths == ["/p/Projects"])  // taken out of Work
        #expect(b.group("m")?.paths == ["/p/Photos", "/p/Clients", "/p/New"])
        let m102 = b.addFolders("m", [GroupFolder(path: "/p/Clients")])
        #expect(m102.isEmpty)  // already there
        let r1 = b.addFolders("nope", [GroupFolder(path: "/p/x")])
        #expect(r1.isEmpty)
    }

    @Test func renamingRecolouringAndTheSidebarFlag() {
        var b = book()
        let r2 = b.rename("w", to: "  Job  ")
        #expect(r2 && b.group("w")?.name == "Job")
        let m103 = b.rename("w", to: "Job")
        #expect(!m103)  // same name: nothing changed
        let m104 = b.rename("w", to: "   ")
        #expect(!m104 && b.group("w")?.name == "Job")  // blank is ignored
        let r3 = b.rename("nope", to: "x")
        #expect(!r3)
        let r4 = b.recolor("w", to: .purple)
        #expect(r4 && b.group("w")?.color == .purple)
        let r5 = b.recolor("w", to: .purple)
        #expect(!r5)
        let r6 = b.setShowInSidebar("w", false)
        #expect(r6 && b.group("w")?.showInSidebar == false)
        let r7 = b.setShowInSidebar("w", false)
        #expect(!r7)
    }

    @Test func removingAFolderAndUngrouping() {
        var b = book()
        let r8 = b.removeFolder("w", path: "/p/Projects/")
        #expect(r8 && b.group("w")?.paths == ["/p/Clients"])
        let r9 = b.removeFolder("w", path: "/p/Projects")
        #expect(!r9)
        #expect(b.hiddenKeys(in: "/p") == ["/p/Clients", "/p/Photos"])  // the removed folder is listed again
        let r10 = b.ungroup("w")
        #expect(r10 && b.group("w") == nil)
        let r11 = b.ungroup("w")
        #expect(!r11)
        let m105 = b.removeFolder("m", path: "/p/Photos")
        #expect(m105 && b.group("m")?.paths == [])  // a group the user emptied stays
    }

    @Test func aNewGroupStartsInTheFirstColourItsFolderHasNotUsed() {
        var b = GroupBook()
        #expect(b.suggestedColor(in: "/p") == .blue)
        b.create(id: "1", name: "One", color: .blue, parent: "/p", folders: [])
        #expect(b.suggestedColor(in: "/p") == .orange)
        #expect(b.suggestedColor(in: "/q") == .blue)  // another folder starts again
        for (i, c) in [GroupColor.orange, .green, .purple, .red, .yellow, .gray].enumerated() {
            b.create(id: "x\(i)", name: "X\(i)", color: c, parent: "/p", folders: [])
        }
        #expect(GroupColor.pickOrder.contains(b.suggestedColor(in: "/p")))  // all used: it wraps, never crashes
    }

    // MARK: following the disk

    @Test func aRenamedFolderIsFollowedAndSoIsAMovedParent() {
        var b = book()
        let moved = b.rebase { $0 == "/p/Projects" ? "/p/Work stuff" : $0 }
        #expect(moved && b.group("w")?.paths == ["/p/Work stuff", "/p/Clients"])
        #expect(!b.rebase { $0 })  // nothing moved: nothing changed
        // the folder the groups live in was renamed: it and everything inside follow
        let parent = b.rebase { $0 == "/p" ? "/renamed" : ($0.hasPrefix("/p/") ? "/renamed" + $0.dropFirst(2) : $0) }
        #expect(parent)
        #expect(b.groups(in: "/renamed").count == 2)
        #expect(b.group("w")?.paths == ["/renamed/Work stuff", "/renamed/Clients"])
        #expect(b.group("o")?.paths == ["/q/A"])
    }

    @Test func movesApplyInsideOutAndNeverAsAChain() {
        let moves = [(from: "/a", to: "/b"), (from: "/a/c", to: "/x")]
        #expect(GroupMoves.rebase("/a", moves) == "/b")
        #expect(GroupMoves.rebase("/a/d", moves) == "/b/d")
        #expect(GroupMoves.rebase("/a/c/d", moves) == "/x/d")  // the innermost move wins
        #expect(GroupMoves.rebase("/ab/d", moves) == "/ab/d")  // a name that merely starts the same is not inside
        #expect(GroupMoves.rebase("/q", moves) == "/q")
        #expect(GroupMoves.rebase("/a", [(from: "/a", to: "/b"), (from: "/b", to: "/c")]) == "/b")  // not /a → /b → /c
        #expect(GroupMoves.rebase("/a/x", [(from: "/", to: "/z"), (from: "/a", to: "/a")]) == "/a/x")  // / and a move onto itself are ignored
    }

    @Test func aFolderRebasedOntoAnotherOfTheGroupIsHeldOnce() {
        var b = book()
        _ = b.rebase { $0 == "/p/Clients" ? "/p/Projects" : $0 }
        #expect(b.group("w")?.paths == ["/p/Projects"])
    }

    @Test func rebasingKeepsTheBookmarks() {
        var b = GroupBook()
        b.create(id: "g", name: "G", color: .blue, parent: "/p", folders: [])
        b.addFolders("g", [GroupFolder(path: "/p/a", bookmark: Data([1, 2, 3]))])
        _ = b.rebase { $0 == "/p/a" ? "/p/b" : $0 }
        #expect(b.group("g")?.folders == [GroupFolder(path: "/p/b", bookmark: Data([1, 2, 3]))])
    }

    @Test func trashedFoldersLeaveTheirGroupAndAGroupThatLosesAllOfThemGoesToo() {
        var b = book()
        let r12 = b.forget(trashed: ["/p/Photos"])
        #expect(r12)
        #expect(b.group("m") == nil)  // Media lost its last folder
        #expect(b.group("w")?.paths == ["/p/Projects", "/p/Clients"])
        let r13 = b.forget(trashed: ["/p/Clients"])
        #expect(r13 && b.group("w")?.paths == ["/p/Projects"])
        let m106 = b.forget(trashed: ["/p/Clientsx"])
        #expect(!m106)  // a name that merely starts the same is not inside
        let r14 = b.forget(trashed: [])
        #expect(!r14)
    }

    @Test func aTrashedFolderTakesWhatIsInsideAndTheGroupsLivingInItWithIt() {
        var b = book()
        let m107 = b.forget(trashed: ["/q"])
        #expect(m107)  // the folder "Other" lives in
        #expect(b.group("o") == nil)
        #expect(b.groups.count == 2)
        b.create(id: "n", name: "Nested", color: .red, parent: "/p", folders: ["/p/Deep/er/er"])
        let m108 = b.forget(trashed: ["/p/Deep"])
        #expect(m108 && b.group("n") == nil)  // the folder it held was inside the trashed one
    }

    @Test func aGroupTheUserEmptiedSurvivesATrashOfSomethingElse() {
        var b = GroupBook()
        b.create(id: "e", name: "Empty", color: .blue, parent: "/p", folders: [])
        let r15 = b.forget(trashed: ["/p/anything"])
        #expect(!r15)
        #expect(b.group("e") != nil)
    }

    @Test func lookupsFoldTheirAnswersIn() {
        var b = book()
        let fresh = Data([9])
        let changed = b.apply([
            "/p/Projects": .found(path: "/p/Renamed", bookmark: fresh),
            "/p/Clients": .found(path: "/p/Clients", bookmark: nil),  // where it was: nothing to do
            "/p/Photos": .unreachable,  // the disk is away: the group waits
        ])
        #expect(changed)
        #expect(b.group("w")?.folders.first == GroupFolder(path: "/p/Renamed", bookmark: fresh))
        #expect(b.group("w")?.paths == ["/p/Renamed", "/p/Clients"])
        #expect(b.group("m")?.paths == ["/p/Photos"])
        let r16 = b.apply(["/p/Clients": .found(path: "/p/Clients", bookmark: nil)])
        #expect(!r16)
        let r17 = b.apply([:])
        #expect(!r17)
    }

    @Test func aFolderThatIsGoneLeavesItsGroupAndAnEmptiedGroupGoesWithIt() {
        var b = book()
        let r18 = b.apply(["/p/Photos": .gone])
        #expect(r18)
        #expect(b.group("m") == nil)
        let r19 = b.apply(["/p/Clients": .gone])
        #expect(r19 && b.group("w")?.paths == ["/p/Projects"])
    }

    @Test func aGroupWhoseFolderIsGoneMovesWhereItsFoldersWent() {
        var b = book()
        // /p was renamed /p2 behind the app's back: its folders are found there, /p is no folder any more
        let moved = b.apply(
            GroupLookup(
                folders: [
                    "/p/Projects": .found(path: "/p2/Projects", bookmark: nil), "/p/Clients": .found(path: "/p2/Clients", bookmark: nil),
                    "/p/Photos": .found(path: "/elsewhere/Photos", bookmark: nil),
                ],
                missingParents: ["/p"]))
        #expect(moved)
        #expect(b.group("w")?.parent == "/p2" && b.hiddenKeys(in: "/p2") == ["/p2/Projects", "/p2/Clients"])
        #expect(b.group("m")?.parent == "/elsewhere")  // most of its folders are there (all one of them)
        #expect(b.group("o")?.parent == "/q")  // its folder is still there: not named
        // a missing folder whose folders were not found (a disk that is away) keeps its place
        var away = book()
        let r = away.apply(GroupLookup(folders: ["/q/A": .unreachable], missingParents: ["/q"]))
        #expect(!r && away.group("o")?.parent == "/q")
        // a tie goes to the first folder's new place
        var tie = book()
        _ = tie.apply(
            GroupLookup(
                folders: ["/p/Projects": .found(path: "/x/Projects", bookmark: nil), "/p/Clients": .found(path: "/y/Clients", bookmark: nil)],
                missingParents: ["/p"]))
        #expect(tie.group("w")?.parent == "/x")
    }

    @Test func onlyWhatIsHiddenWhereChangesTheHidingSignature() {
        var b = book()
        let before = b.hidingSignature
        #expect(before["/p"] == ["/p/Projects", "/p/Clients", "/p/Photos"] && before["/q"] == ["/q/A"])
        b.rename("w", to: "Jobs")
        b.recolor("w", to: .red)
        b.setShowInSidebar("w", false)
        _ = b.apply(["/p/Projects": .found(path: "/p/Projects", bookmark: Data([1]))])
        #expect(b.hidingSignature == before)
        b.removeFolder("w", path: "/p/Clients")
        #expect(b.hidingSignature != before)
    }

    @Test func aFreshBookmarkIsKeptForTheSamePlace() {
        var b = GroupBook()
        b.create(id: "g", name: "G", color: .blue, parent: "/p", folders: ["/p/a"])
        let bookmark = Data([7, 7])
        let r20 = b.apply(["/p/a": .found(path: "/p/a", bookmark: bookmark)])
        #expect(r20)
        #expect(b.group("g")?.folders.first?.bookmark == bookmark)
    }

    // MARK: saving

    @Test func theFileRoundTripsAndStaysReadable() throws {
        var b = book()
        b.addFolders("w", [GroupFolder(path: "/p/Bm", bookmark: Data([1, 2, 3]))])
        b.setShowInSidebar("m", false)
        let data = try JSONEncoder().encode(b.file)
        let back = GroupBook(restoring: try JSONDecoder().decode(GroupFile.self, from: data))
        #expect(back == b)
    }

    @Test func aDamagedGroupIsDroppedAndTheRestSurvive() throws {
        let json = """
            {"version": 1, "groups": [
              {"id": "ok", "name": "Fine", "color": "teal", "parent": "/p", "folders": [{"path": "/p/a"}, {"path": "/p/a/"}, {"path": "rel/x"}]},
              {"id": "broken"},
              {"id": "ok", "name": "Twin", "color": "red", "parent": "/p", "folders": []},
              {"id": "rel", "name": "Relative", "color": "red", "parent": "relative", "folders": []},
              {"id": "blank", "name": "  ", "color": "red", "parent": "/p"},
              {"id": "stealer", "name": "S", "color": "gray", "parent": "/p", "folders": [{"path": "/p/a"}]}
            ]}
            """
        let b = GroupBook(restoring: try JSONDecoder().decode(GroupFile.self, from: Data(json.utf8)))
        #expect(b.groups.map(\.id) == ["ok", "blank", "stealer"])
        #expect(b.group("ok")?.color == .blue)  // an unknown colour is blue
        #expect(b.group("ok")?.paths == ["/p/a"])  // twice the same, and a relative one
        #expect(b.group("blank")?.name == "New Group")
        #expect(b.group("stealer")?.paths == [])  // a folder belongs to one group
        #expect(GroupBook(restoring: nil).groups.isEmpty)
        #expect((try? JSONDecoder().decode(GroupFile.self, from: Data("[]".utf8))) == nil)
    }

    @Test func aFileFromTheNextVersionWithNewFieldsStillOpens() throws {
        let json = #"{"version": 9, "future": true, "groups": [{"id": "g", "name": "G", "parent": "/p", "extra": 1}]}"#
        let b = GroupBook(restoring: try JSONDecoder().decode(GroupFile.self, from: Data(json.utf8)))
        #expect(b.group("g")?.showInSidebar == true && b.group("g")?.color == .blue)
    }

    // MARK: text, views, dragging

    @Test func countsReadLikeFinder() {
        #expect(GroupText.folderCount(0) == "No folders")
        #expect(GroupText.folderCount(1) == "1 folder")
        #expect(GroupText.folderCount(3) == "3 folders")
        #expect(GroupText.itemCount(1) == "1 item" && GroupText.itemCount(12) == "12 items")
        #expect(GroupText.newGroupTitle(folders: 0) == "New Group with Selection")
        #expect(GroupText.newGroupTitle(folders: 1) == "New Group with Selection (1 Item)")
        #expect(GroupText.newGroupTitle(folders: 3) == "New Group with Selection (3 Items)")
    }

    @Test func theColumnViewKeepsEveryFolder() {
        #expect(GroupViews.hidesHeldFolders(viewMode: "list") && GroupViews.hidesHeldFolders(viewMode: "icon"))
        #expect(GroupViews.hidesHeldFolders(viewMode: "gallery"))
        #expect(!GroupViews.hidesHeldFolders(viewMode: "column"))
    }

    @Test func aGroupMadeByDraggingIsNamedAfterTheFolderDroppedOn() {
        #expect(GroupDrag.name(target: "Projects", dropped: ["Clients"]) == "Projects & Clients")
        #expect(GroupDrag.name(target: "Projects", dropped: ["Clients", "Media"]) == "Projects & Clients & Media")
        #expect(GroupDrag.name(target: "Projects", dropped: ["a", "b", "c"]) == "Projects & 3 more")
    }

    @Test func droppingOnATileAddsFoldersAndMovesFilesIntoTheFirstFolder() {
        let g = book().group("w")!
        let plan = GroupDrag.plan(group: g, folders: ["/p/Projects", "/p/New"], others: ["/x/a.txt"])
        #expect(plan.add == ["/p/New"])  // already held ones are not added again
        #expect(plan.move == ["/x/a.txt"] && plan.into == "/p/Projects")
        let empty = FolderGroup(id: "e", name: "E", color: .blue, parent: "/p")
        let none = GroupDrag.plan(group: empty, folders: ["/p/New"], others: ["/x/a.txt"])
        #expect(none.add == ["/p/New"] && none.move.isEmpty && none.into == nil)  // nowhere to move files to
    }
}

@Suite("Groups follow the disk (bookmarks)")
struct GroupBookmarksTests {
    private func temp() throws -> URL {
        let url = URL(fileURLWithPath: "/private/tmp/se-g1-core-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aFolderThatIsThereIsFoundAndGetsABookmark() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        guard case .found(let path, let bookmark) = GroupBookmarks.resolve(GroupFolder(path: a.path)) else { Issue.record("not found"); return }
        #expect(path == a.path && bookmark != nil)
        // with the bookmark in hand and nothing moved, there is nothing new to say
        let again = GroupBookmarks.resolve(GroupFolder(path: a.path, bookmark: bookmark))
        #expect(again == .found(path: a.path, bookmark: nil))
    }

    @Test func aRenamedFolderIsFoundAtItsNewName() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        let bookmark = try #require(GroupBookmarks.makeBookmark(forPath: a.path))
        let b = root.appendingPathComponent("renamed")
        try FileManager.default.moveItem(at: a, to: b)
        guard case .found(let path, _) = GroupBookmarks.resolve(GroupFolder(path: a.path, bookmark: bookmark)) else { Issue.record("lost it"); return }
        #expect(PathUtil.url(path).realPath == b.realPath)
    }

    @Test func aFolderMovedAnywhereIsFoundThere() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a")
        let elsewhere = root.appendingPathComponent("deeper/inside")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: elsewhere.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bookmark = try #require(GroupBookmarks.makeBookmark(forPath: a.path))
        try FileManager.default.moveItem(at: a, to: elsewhere)
        guard case .found(let path, _) = GroupBookmarks.resolve(GroupFolder(path: a.path, bookmark: bookmark)) else { Issue.record("lost it"); return }
        #expect(PathUtil.url(path).realPath == elsewhere.realPath)
    }

    @Test func aDeletedFolderIsGoneButOneOnADiskThatIsAwayIsNot() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        let bookmark = try #require(GroupBookmarks.makeBookmark(forPath: a.path))
        try FileManager.default.removeItem(at: a)
        #expect(GroupBookmarks.resolve(GroupFolder(path: a.path, bookmark: bookmark)) == .gone)
        #expect(GroupBookmarks.resolve(GroupFolder(path: a.path)) == .gone)  // no bookmark: the place it was in answers
        // its whole place is missing too (an unmounted drive): wait for it
        #expect(GroupBookmarks.resolve(GroupFolder(path: "/Volumes/se-g1-no-such-drive-\(UUID().uuidString.prefix(6))/x/y")) == .unreachable)
    }

    @Test func aFolderThatTookTheNameOfOursIsNeverTakenForIt() throws {
        // a bookmark looks the PATH up first: rename a → b, make a new a, and the old bookmark names the new a
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a")
        let b = root.appendingPathComponent("b")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        let bookmark = try #require(GroupBookmarks.makeBookmark(forPath: a.path))
        try FileManager.default.moveItem(at: a, to: b)
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        guard case .found(let path, let fresh) = GroupBookmarks.resolve(GroupFolder(path: a.path, bookmark: bookmark)) else {
            Issue.record("lost it")
            return
        }
        #expect(path == b.path, "the group must follow its own folder, not the new one that took its name")
        #expect(fresh != nil)  // a bookmark for where it is now
        // ours deleted, the stranger still there: ours is gone — never the stranger
        try FileManager.default.removeItem(at: b)
        #expect(GroupBookmarks.resolve(GroupFolder(path: a.path, bookmark: bookmark)) == .gone)
        // the same with no bookmark for the new name: still found where it is now through the old one
        let c = root.appendingPathComponent("c")
        try FileManager.default.createDirectory(at: c, withIntermediateDirectories: true)
        let cBookmark = try #require(GroupBookmarks.makeBookmark(forPath: c.path))
        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: c, to: trash.appendingPathComponent("c"))
        try FileManager.default.createDirectory(at: c, withIntermediateDirectories: true)
        #expect(GroupBookmarks.resolve(GroupFolder(path: c.path, bookmark: cBookmark)) == .gone)  // ours is in the Trash
    }

    @Test func theSameFolderUnderAnotherSpellingKeepsTheSpellingWeHad() throws {
        let root = try temp()  // /private/tmp/…
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        let bookmark = try #require(GroupBookmarks.makeBookmark(forPath: a.path))
        let spelled = "/tmp/" + root.lastPathComponent + "/a"
        #expect(GroupBookmarks.resolve(GroupFolder(path: spelled, bookmark: bookmark)) == .found(path: spelled, bookmark: nil))
        // renamed: the new name under the spelling of the folder it is in
        try FileManager.default.moveItem(at: a, to: root.appendingPathComponent("b"))
        guard case .found(let path, _) = GroupBookmarks.resolve(GroupFolder(path: spelled, bookmark: bookmark)) else {
            Issue.record("lost it")
            return
        }
        #expect(path == "/tmp/" + root.lastPathComponent + "/b")
    }

    @Test func aFolderInAPlaceThatIsGoneIsGoneButOneThatCannotBeAskedWaits() throws {
        let root = try temp()
        defer {
            chmod(root.appendingPathComponent("locked").path, 0o755)
            try? FileManager.default.removeItem(at: root)
        }
        // the folder it was in was deleted too (rm -rf from a shell): gone, not "a disk that is away"
        #expect(GroupBookmarks.resolve(GroupFolder(path: root.appendingPathComponent("parent/x").path)) == .gone)
        // a place the app may not look into (the privacy settings, no permission): it waits rather than lose the folder
        let locked = root.appendingPathComponent("locked")
        try FileManager.default.createDirectory(at: locked.appendingPathComponent("x"), withIntermediateDirectories: true)
        chmod(locked.path, 0)
        #expect(GroupBookmarks.resolve(GroupFolder(path: locked.appendingPathComponent("x").path)) == .unreachable)
    }

    @Test func aGroupFollowsTheFolderItLivesInWhenThatIsRenamedOutsideTheApp() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let p = root.appendingPathComponent("p")
        for name in ["a", "b", "c"] {
            try FileManager.default.createDirectory(at: p.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        var book = GroupBook()
        book.create(id: "g", name: "G", color: .blue, parent: p.path, folders: [p.appendingPathComponent("a").path, p.appendingPathComponent("b").path])
        _ = book.apply(GroupBookmarks.lookUp(book.groups))  // their bookmarks
        let renamed = root.appendingPathComponent("p renamed")
        try FileManager.default.moveItem(at: p, to: renamed)
        let lookup = GroupBookmarks.lookUp(book.groups)
        #expect(lookup.missingParents == [GroupBook.key(p.path)])
        let changed = book.apply(lookup)
        #expect(changed)
        #expect(book.group("g")?.parent == renamed.path)
        #expect(book.hiddenKeys(in: renamed.path) == [renamed.appendingPathComponent("a").path, renamed.appendingPathComponent("b").path])
    }

    @Test func aFolderInTheTrashIsGone() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let trash = root.appendingPathComponent(".Trash", isDirectory: true)
        let inside = trash.appendingPathComponent("a")
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
        #expect(GroupBookmarks.resolve(GroupFolder(path: inside.path)) == .gone)
    }

    @Test func resolveAllKeysByTheFoldersOldPath() throws {
        let root = try temp()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a")
        try FileManager.default.createDirectory(at: a, withIntermediateDirectories: true)
        var book = GroupBook()
        book.create(id: "g", name: "G", color: .blue, parent: root.path, folders: [a.path, root.appendingPathComponent("missing").path])
        let all = GroupBookmarks.resolveAll(book)
        #expect(all.count == 2)
        #expect(all[GroupBook.key(a.path)] != nil)
        #expect(all[GroupBook.key(root.appendingPathComponent("missing").path)] == .gone)
        // and the book folds it in: the missing one leaves, the other gets its bookmark
        var folded = book
        let r21 = folded.apply(all)
        #expect(r21)
        #expect(folded.group("g")?.paths == [a.path] && folded.group("g")?.folders.first?.bookmark != nil)
    }
}

@Suite("G2 · the group popover's grid and search")
struct GroupPopoverLayoutTests {
    private func folder(_ p: String) -> GroupFolder { GroupFolder(path: p) }

    @Test func atMostFourToARowFewerForSmallGroupsAndNarrowScreens() {
        #expect(GroupPopoverLayout.columns(tiles: 30, screenWidth: 2560) == 4)
        #expect(GroupPopoverLayout.columns(tiles: 5, screenWidth: 1440) == 4)
        #expect(GroupPopoverLayout.columns(tiles: 3, screenWidth: 1440) == 3)
        #expect(GroupPopoverLayout.columns(tiles: 1, screenWidth: 1440) == 1)
        #expect(GroupPopoverLayout.columns(tiles: 0, screenWidth: 1440) == 1)
        // 60 % of a 700-point screen is 420: four tiles (480) do not fit, three (376) do
        #expect(GroupPopoverLayout.columns(tiles: 30, screenWidth: 700) == 3)
        #expect(GroupPopoverLayout.columns(tiles: 30, screenWidth: 100) == 1)
    }

    @Test func widthNeverBelowTheMinimum() {
        #expect(GroupPopoverLayout.width(columns: 1) == 376)
        #expect(GroupPopoverLayout.width(columns: 3) == 376)
        #expect(GroupPopoverLayout.width(columns: 4) == CGFloat(488))
    }

    @Test func searchFoldsCaseAndAccents() {
        let all = ["/h/Résumé", "/h/PMS", "/h/MailPlatform", "/h/widgetTx-studio"].map(folder)
        #expect(GroupPopoverLayout.filter(all, query: "").count == 4)
        #expect(GroupPopoverLayout.filter(all, query: "   ").count == 4)
        #expect(GroupPopoverLayout.filter(all, query: "resume").map(\.path) == ["/h/Résumé"])
        #expect(GroupPopoverLayout.filter(all, query: "PLAT").map(\.path) == ["/h/MailPlatform"])
        #expect(GroupPopoverLayout.filter(all, query: "m").count == 3)  // Résumé, PMS, MailPlatform
        #expect(GroupPopoverLayout.filter(all, query: "zzz").isEmpty)
    }
}
