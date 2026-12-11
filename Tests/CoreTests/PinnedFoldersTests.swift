import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Pinned folders (Favorites)")
struct PinnedFoldersTests {
    private func list(_ names: String...) -> PinnedFolders { PinnedFolders(names.map { PinnedFolder(path: "/p/\($0)") }) }
    private func names(_ f: PinnedFolders) -> [String] { f.items.map { ($0.path as NSString).lastPathComponent } }

    @Test func defaultsAreHomeDesktopDocumentsDownloadsApplications() {
        let home = URL(fileURLWithPath: "/private/tmp/fixture-home")
        let d = PinnedFolders.defaults(home: home)
        #expect(d.items.map(\.path) == ["/private/tmp/fixture-home", "/private/tmp/fixture-home/Desktop", "/private/tmp/fixture-home/Documents", "/private/tmp/fixture-home/Downloads", "/Applications"])
        #expect(d.items.map(\.title) == ["fixture-home", "Desktop", "Documents", "Downloads", "Applications"])
    }

    @Test func keysIgnoreTrailingSlashesAndUnicodeForm() {
        #expect(PinnedFolders.key("/p/Caf\u{65}\u{301}/") == PinnedFolders.key("/p/Caf\u{E9}"))
        #expect(list("a").contains("/p/a/"))
        #expect(!list("a").contains("/p/ab"))
    }

    @Test func pinningAtASlotSkipsPinnedAndRepeatedFolders() {
        var f = list("a", "b", "c")
        let first = f.add(["/p/x", "/p/b", "/p/x/", "/p/y"], at: 1)
        #expect(first == ["/p/x", "/p/y"])
        #expect(names(f) == ["a", "x", "y", "b", "c"])
        let atEnd = f.add(["/p/z"])  // no slot: the end
        #expect(atEnd == ["/p/z"] && names(f).last == "z")
        let atTop = f.add(["/p/q"], at: 0)
        #expect(atTop == ["/p/q"] && names(f).first == "q")
        let clamped = f.add(["/p/w"], at: 99)
        #expect(clamped == ["/p/w"] && names(f).last == "w")
        let nothing = f.add(["relative/path", "/p/a"])  // not absolute / already pinned
        #expect(nothing.isEmpty)
    }

    @Test func removing() {
        var f = list("a", "b", "c")
        let removedB = f.remove("/p/b/")
        #expect(removedB && names(f) == ["a", "c"])
        let removedNope = f.remove("/p/nope")
        #expect(!removedNope)
        let a = f.remove("/p/a"), c = f.remove("/p/c")
        #expect(a && c && f.items.isEmpty)  // every favourite can go
    }

    @Test func reorderingFollowsListOnMoveSemantics() {
        var f = list("a", "b", "c", "d")
        var changed = f.move(fromOffsets: [0], toOffset: 3)  // a before d
        #expect(changed && names(f) == ["b", "c", "a", "d"])
        changed = f.move(fromOffsets: [3], toOffset: 0)  // d to the top
        #expect(changed && names(f) == ["d", "b", "c", "a"])
        changed = f.move(fromOffsets: [0, 1], toOffset: 4)  // two at once to the end
        #expect(changed && names(f) == ["c", "a", "d", "b"])
        changed = f.move(fromOffsets: [1], toOffset: 1)  // dropped where it is: nothing changes
        #expect(!changed)
        changed = f.move(fromOffsets: [1], toOffset: 2)  // … or right after itself
        #expect(!changed)
        changed = f.move(fromOffsets: [9], toOffset: 0)
        #expect(!changed && names(f) == ["c", "a", "d", "b"])
    }

    @Test func aSavedListIsCleanedAndAnEmptyOneIsKept() {
        #expect(PinnedFolders.restored(from: nil) == nil)
        let empty = PinnedFolders.restored(from: FavoritesFile(items: []))
        #expect(empty != nil && empty!.items.isEmpty)
        let file = FavoritesFile(items: [
            PinnedFolder(path: "/p/a/"), PinnedFolder(path: "relative"), PinnedFolder(path: "/p/a"), PinnedFolder(path: "/p/b", label: "Mine"),
        ])
        let restored = PinnedFolders.restored(from: file)!
        #expect(restored.items.map(\.path) == ["/p/a", "/p/b"])
        #expect(restored.items.map(\.title) == ["a", "Mine"])
    }

    @Test func theFileRoundTripsThroughJSON() throws {
        let original = PinnedFolders([PinnedFolder(path: "/p/a", bookmark: Data([1, 2, 3])), PinnedFolder(path: "/p/b", label: "B")])
        let data = try JSONEncoder().encode(original.file)
        let back = try JSONDecoder().decode(FavoritesFile.self, from: data)
        #expect(PinnedFolders.restored(from: back) == original)
    }

    @Test func followingMovesDedupesAndMarksMissing() {
        let f = list("a", "b", "c")
        let fresh = Data([9])
        let result = f.applying([
            "/p/a": .found(path: "/p/a-renamed", bookmark: fresh),
            "/p/b": .missing,
            "/p/c": .found(path: "/p/c", bookmark: nil),
        ])
        #expect(result.folders.items.map(\.path) == ["/p/a-renamed", "/p/b", "/p/c"])
        #expect(result.folders.items[0].bookmark == fresh)
        #expect(result.missing == [PinnedFolders.key("/p/b")])
        #expect(result.changed)
        // nothing moved: nothing to save
        let same = f.applying(["/p/a": .found(path: "/p/a", bookmark: nil)])
        #expect(!same.changed && same.folders == f)
        // two pins that end up in one place become one (the first stays)
        let merged = f.applying(["/p/b": .found(path: "/p/a", bookmark: nil)])
        #expect(merged.folders.items.map(\.path) == ["/p/a", "/p/c"] && merged.changed)
    }

    @Test func theTrashIsNotAPlace() {
        #expect(PinnedFolders.isInTrash("/Users/x/.Trash/Alpha"))
        #expect(PinnedFolders.isInTrash("/Volumes/T7/.Trashes/501/Alpha"))
        #expect(!PinnedFolders.isInTrash("/Users/x/Trash-notes"))
        #expect(!PinnedFolders.isInTrash("/Users/x/Alpha"))
    }

    @Test func addToSidebarTargets() {
        func entry(_ name: String, dir: Bool, package: Bool = false) -> FileEntry {
            FileEntry(url: URL(fileURLWithPath: "/p/\(name)"), name: name, isDirectory: dir, isPackage: package)
        }
        let here = URL(fileURLWithPath: "/p/here")
        #expect(PinTargets.folders(selection: [], current: here) == [here])  // nothing selected: the folder you are in
        #expect(PinTargets.folders(selection: [entry("A", dir: true), entry("B", dir: true)], current: here).map(\.path) == ["/p/A", "/p/B"])
        #expect(PinTargets.folders(selection: [entry("A", dir: true), entry("f.txt", dir: false)], current: here).isEmpty)  // a file: dimmed
        #expect(PinTargets.folders(selection: [entry("X.app", dir: false, package: true)], current: here).isEmpty)  // a package is a file
    }

    @Test func symbolsAreFindersForTheStandardPlaces() {
        let home = URL(fileURLWithPath: "/Users/me")
        #expect(SidebarSymbols.folder("/Users/me", home: home) == "house")
        #expect(SidebarSymbols.folder("/Users/me/Desktop", home: home) == "menubar.dock.rectangle")
        #expect(SidebarSymbols.folder("/Users/me/Documents", home: home) == "doc")
        #expect(SidebarSymbols.folder("/Users/me/Downloads", home: home) == "arrow.down.circle")
        #expect(SidebarSymbols.folder("/Applications", home: home) == "square.grid.2x2")
        #expect(SidebarSymbols.folder("/Users/me/Projects", home: home) == "folder")
        #expect(SidebarSymbols.folder("/elsewhere/Documents", home: home) == "folder")
    }
}

@Suite("Pinned folders follow the disk (bookmarks)")
struct FavoriteBookmarksTests {
    private func makeRoot() throws -> URL {
        let root = URL(fileURLWithPath: "/private/tmp/se-bm-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
    private func dir(_ root: URL, _ name: String) throws -> URL {
        let url = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func aFolderThatIsThereIsFoundAndGetsABookmark() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try dir(root, "Alpha")
        guard case .found(let path, let bookmark) = FavoriteBookmarks.resolve(PinnedFolder(path: a.path)) else { Issue.record("not found"); return }
        #expect(path == a.path && bookmark != nil)
    }

    @Test func aRenamedFolderIsFollowedByItsBookmark() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try dir(root, "Alpha")
        let pin = PinnedFolder(path: a.path, bookmark: FavoriteBookmarks.makeBookmark(forPath: a.path))
        let renamed = root.appendingPathComponent("Alpha renamed")
        try FileManager.default.moveItem(at: a, to: renamed)
        guard case .found(let path, _) = FavoriteBookmarks.resolve(pin) else { Issue.record("not found"); return }
        #expect(PathUtil.url(path).realPath == renamed.realPath)
    }

    @Test func aMovedFolderIsFollowedAcrossFolders() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try dir(root, "Alpha")
        let elsewhere = try dir(root, "elsewhere")
        let pin = PinnedFolder(path: a.path, bookmark: FavoriteBookmarks.makeBookmark(forPath: a.path))
        let moved = elsewhere.appendingPathComponent("Alpha")
        try FileManager.default.moveItem(at: a, to: moved)
        guard case .found(let path, _) = FavoriteBookmarks.resolve(pin) else { Issue.record("not found"); return }
        #expect(PathUtil.url(path).realPath == moved.realPath)
    }

    @Test func aDeletedFolderIsMissing() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try dir(root, "Alpha")
        let pin = PinnedFolder(path: a.path, bookmark: FavoriteBookmarks.makeBookmark(forPath: a.path))
        try FileManager.default.removeItem(at: a)
        #expect(FavoriteBookmarks.resolve(pin) == .missing)
        #expect(FavoriteBookmarks.resolve(PinnedFolder(path: root.appendingPathComponent("never-existed").path)) == .missing)
    }

    @Test func aFolderInTheTrashIsMissingEvenThoughItsBookmarkFollowsIt() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try dir(root, "Alpha")
        let trash = try dir(root, ".Trash")
        let pin = PinnedFolder(path: a.path, bookmark: FavoriteBookmarks.makeBookmark(forPath: a.path))
        let trashed = trash.appendingPathComponent("Alpha")
        try FileManager.default.moveItem(at: a, to: trashed)
        #expect(FavoriteBookmarks.resolve(pin) == .missing)
        // put back (⌘Z): the same pin is whole again
        try FileManager.default.moveItem(at: trashed, to: a)
        guard case .found(let path, _) = FavoriteBookmarks.resolve(pin) else { Issue.record("not found after put back"); return }
        #expect(PathUtil.url(path).realPath == a.realPath)
    }

    @Test func aFileIsNotAFolder() throws {
        let root = try makeRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("note.txt")
        try Data("x".utf8).write(to: file)
        #expect(FavoriteBookmarks.resolve(PinnedFolder(path: file.path)) == .missing)
    }
}
