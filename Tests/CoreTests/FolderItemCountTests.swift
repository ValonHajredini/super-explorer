import Foundation
import Testing

@testable import SuperExplorerCore

private func makeFolder(_ names: [String]) throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("se-count-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for name in names {
        if name.hasSuffix("/") {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        } else {
            try Data("x".utf8).write(to: root.appendingPathComponent(name))
        }
    }
    return root
}

@Suite("Folder item counts under icons")
struct FolderItemCountTests {
    @Test func countsWhatAListingShowsAndNotHiddenFiles() throws {
        let root = try makeFolder(["a.txt", "b.txt", "Sub/", ".DS_Store", ".hidden", "Foo.app/"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(FolderItemCounter.count(in: root) == 4, "a, b, Sub and the package; dot-files do not count")
    }

    @Test func anEmptyFolderIsZeroAndAnUnreadableOneIsNil() throws {
        let root = try makeFolder([])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(FolderItemCounter.count(in: root) == 0)
        #expect(FolderItemCounter.count(in: root.appendingPathComponent("gone")) == nil, "never claim '0 items' for a folder we cannot read")
    }

    @Test func theAsyncCountMatches() async throws {
        let root = try makeFolder(["a", "b", "c"])
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(await FolderItemCounter.countAsync(in: root) == 3)
    }

    @Test func aChangeInsideAChildMakesThatChildStale() {
        let folder = "/private/tmp/x"
        let stale = ChildFolderChanges.staleChildren(
            folder: folder,
            paths: ["/private/tmp/x/Docs/new.txt", "/private/tmp/x/Docs/old.txt", "/private/tmp/x/Pics/deep/er/f.png", "/private/tmp/x/loose.txt"],
            mustScanEverything: false)
        // Docs: something directly inside changed. Loose: the entry itself (a listing handles it, a recount is harmless).
        // Pics/deep/er/f.png changes a deeper folder's count, not Pics'.
        #expect(stale == ["Docs", "loose.txt"])
    }

    @Test func eventsOutsideTheFolderAreIgnoredAndLostDetailMeansEverything() {
        #expect(ChildFolderChanges.staleChildren(folder: "/a/b", paths: ["/a/bc/f", "/a/other/f", "/a/b"], mustScanEverything: false) == [])
        #expect(ChildFolderChanges.staleChildren(folder: "/a/b", paths: [], mustScanEverything: true) == nil)
        #expect(ChildFolderChanges.staleChildren(folder: "/", paths: ["/Users/x"], mustScanEverything: false) == ["Users"])
    }
}
