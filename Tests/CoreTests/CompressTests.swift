import Foundation
import Testing

@testable import SuperExplorerCore

/// Compress (I2; Hap's E2.6) with the real `ditto` on a scratch folder: Finder's names, never an overwrite, nothing left behind
/// when it fails or is cancelled, and an undo that only takes away the archive it made.
@Suite("Compress to ZIP")
struct CompressTests {
    let ops = FileOperations(trasher: .folder(URL(fileURLWithPath: "/nonexistent")))

    /// The names in an archive, without the `__MACOSX` entries Finder's archives carry too.
    static func list(_ archive: URL) throws -> [String] {
        try ZipReader.readAll(ZipFileSource(url: archive)).map(\.name).filter { !$0.hasPrefix("__MACOSX") }.sorted()
    }

    @Test func oneFolderKeepsItsNameAndIsTheTopOfTheArchive() throws {
        let box = try Sandbox()
        try box.file("Folder/inner.txt", "inside")
        let r = ops.compress([box.url("Folder")])
        #expect(r.failures.isEmpty)
        #expect(r.items == [JournalItem(from: nil, to: box.url("Folder.zip").fileNormalized)])
        #expect(try box.names() == ["Folder", "Folder.zip"], "no working folder is left")
        #expect(try Self.list(box.url("Folder.zip")) == ["Folder/", "Folder/inner.txt"])
    }

    @Test func oneFileIsNamedAfterItAndSeveralBecomeArchiveZipNumbered() throws {
        let box = try Sandbox()
        for name in ["a.txt", "b.txt", "c.txt"] { try box.file(name, name) }
        _ = ops.compress([box.url("a.txt")])
        #expect(try Self.list(box.url("a.txt.zip")) == ["a.txt"])
        let three = ["a.txt", "b.txt", "c.txt"].map { box.url($0) }
        _ = ops.compress(three)
        let first = try Data(contentsOf: box.url("Archive.zip"))
        _ = ops.compress(three)
        #expect(try box.names() == ["Archive 2.zip", "Archive.zip", "a.txt", "a.txt.zip", "b.txt", "c.txt"])
        #expect(try Data(contentsOf: box.url("Archive.zip")) == first, "never overwritten")
        #expect(try Self.list(box.url("Archive 2.zip")) == ["a.txt", "b.txt", "c.txt"])
    }

    @Test func foldersFilesAndLinksSitAtTheTopAndAnItemInsideAnotherIsNotAddedTwice() throws {
        let box = try Sandbox()
        try box.file("Folder/inner.txt", "inside")
        try box.file("-dash", "d")
        try FileManager.default.createSymbolicLink(atPath: box.url("link").path, withDestinationPath: "-dash")
        let r = ops.compress([box.url("Folder"), box.url("Folder/inner.txt"), box.url("-dash"), box.url("link")])
        #expect(r.failures.isEmpty, "\(r.failures)")
        #expect(try Self.list(box.url("Archive.zip")) == ["-dash", "Folder/", "Folder/inner.txt", "link"])
        _ = ops.compress([box.url("link")])
        #expect(try Self.list(box.url("link.zip")) == ["link"], "the link, not what it points at")
        #expect(try box.names() == ["-dash", "Archive.zip", "Folder", "link", "link.zip"])
    }

    @Test func twoItemsWithOneNameAreRefused() throws {
        let box = try Sandbox()
        try box.file("A/same.txt", "1")
        try box.file("B/same.txt", "2")
        let r = ops.compress([box.url("A/same.txt"), box.url("B/same.txt")])
        #expect(r.items.isEmpty && r.failures.count == 1)
        #expect(try box.names("A") == ["same.txt"])
    }

    @Test func aFailingToolLeavesNothing() throws {
        let box = try Sandbox()
        try box.file("a.txt", "a")
        var failing = ops
        failing.compressTool = URL(fileURLWithPath: "/usr/bin/false")
        let r = failing.compress([box.url("a.txt")])
        #expect(r.items.isEmpty && r.failures.count == 1)
        #expect(try box.names() == ["a.txt"])
    }

    @Test func anUnreadableItemInsideFailsInPlainWordsAndLeavesNoHalfArchive() throws {
        let box = try Sandbox()
        try box.file("Folder/open.txt", "o")
        try box.file("Folder/locked.txt", "l")
        let locked = box.url("Folder/locked.txt").path
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked) }
        let r = ops.compress([box.url("Folder")])
        #expect(r.items.isEmpty && r.failures.map(\.reason) == [.permissionDenied], "\(r.failures)")
        #expect(try box.names() == ["Folder"])
    }

    @Test func cancelEndsTheToolAndLeavesNothing() async throws {
        let box = try Sandbox()
        try box.file("a.txt", "a")
        let script = box.url("never-ends.sh")
        try "#!/bin/sh\nexec /bin/sleep 60\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        var slow = ops
        slow.compressTool = script
        let tracker = TransferTracker()
        let started = Date()
        let task = Task.detached { [slow, url = box.url("a.txt")] in slow.compress([url], transfer: tracker) }
        try await Task.sleep(for: .milliseconds(300))
        tracker.cancel()
        let r = await task.value
        #expect(r.cancelled && r.items.isEmpty && r.failures.isEmpty)
        #expect(Date().timeIntervalSince(started) < 30, "the tool was ended, not waited for")
        #expect(try box.names() == ["a.txt", "never-ends.sh"])
    }

    @Test func undoTakesTheArchiveAwayAndRedoBringsItBack() throws {
        let box = try Sandbox()
        let trash = try box.folder("Trash")
        try box.file("a.txt", "a")
        let r = ops.compress([box.url("a.txt")])
        let record = UndoRecord.capture(JournalEntry(id: 1, op: .compress, items: r.items))
        let env = UndoEnvironment(trasher: .folder(trash), trashFolders: { _ in [trash] })
        let undone = UndoEngine.apply(record, .undo, env: env)
        #expect(undone.failures.isEmpty)
        #expect(try box.names() == ["Trash", "a.txt"])
        #expect(UndoEngine.apply(undone.record, .redo, env: env).failures.isEmpty)
        #expect(try box.names() == ["Trash", "a.txt", "a.txt.zip"])
        #expect(UndoWording.actionName(op: .compress, items: r.items) == "Compress of “a.txt.zip”")
    }
}
