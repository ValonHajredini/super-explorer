import Foundation
import Testing

@testable import SuperExplorerCore

/// A throw-away folder under the temp directory (`se-core-…`: the e2e sweeper removes leftovers too).
final class Sandbox {
    let root: URL

    init() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("se-core-ops-\(UUID().uuidString.prefix(8))", isDirectory: true)
        // the real path, so `/var/…` and `/private/var/…` never differ between what we pass and what the system reports
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        root = URL(fileURLWithPath: base.realPath, isDirectory: false)
    }

    deinit {
        _ = try? Self.run("/bin/chmod", ["-RN", root.path])
        _ = try? Self.run("/bin/chmod", ["-R", "u+rwx", root.path])
        _ = try? Self.run("/usr/bin/chflags", ["-R", "nouchg", root.path])
        try? FileManager.default.removeItem(at: root)
    }

    func url(_ relative: String) -> URL { root.appendingPathComponent(relative).fileNormalized }
    @discardableResult
    func folder(_ relative: String) throws -> URL {
        try FileManager.default.createDirectory(at: url(relative), withIntermediateDirectories: true)
        return url(relative)
    }
    @discardableResult
    func file(_ relative: String, _ text: String = "x") throws -> URL {
        let target = url(relative)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: target)
        return target
    }
    func text(_ relative: String) throws -> String { try String(contentsOf: url(relative), encoding: .utf8) }
    func names(_ relative: String = "") throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url(relative).path).sorted()
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }
}

@Suite("File operations — real files")
struct FileOperationsTests {
    let ops = FileOperations(trasher: .folder(URL(fileURLWithPath: "/nonexistent")))

    // MARK: paste

    @Test func copyLeavesTheOriginalAndNeverOverwrites() throws {
        let box = try Sandbox()
        try box.file("A/report.pdf", "original")
        try box.folder("B")
        try box.file("B/report.pdf", "already there")

        let r = ops.paste([box.url("A/report.pdf")], into: box.url("B"), mode: .copy)
        #expect(r.failures.isEmpty)
        #expect(r.copied == [JournalItem(from: box.url("A/report.pdf"), to: box.url("B/report 2.pdf"))])
        #expect(try box.text("B/report.pdf") == "already there", "the existing file is untouched")
        #expect(try box.text("B/report 2.pdf") == "original")
        #expect(try box.text("A/report.pdf") == "original", "a copy leaves the original")

        let again = ops.paste([box.url("A/report.pdf")], into: box.url("B"), mode: .copy)
        #expect(again.landed == [box.url("B/report 3.pdf")])
        #expect(try box.names("B") == ["report 2.pdf", "report 3.pdf", "report.pdf"], "no hidden working folder is left behind")
    }

    @Test func pastingIntoTheSameFolderMakesNameTwo() throws {
        let box = try Sandbox()
        try box.file("notes.md", "n")
        try box.folder("Alpha")
        try box.file("Alpha/in.txt", "inner")
        let r = ops.paste([box.url("notes.md"), box.url("Alpha")], into: box.root, mode: .copy)
        #expect(r.landed == [box.url("notes 2.md"), box.url("Alpha 2")])
        #expect(try box.text("Alpha 2/in.txt") == "inner", "a folder is copied with its content")
    }

    @Test func movingRenamesAndNumbersAClash() throws {
        let box = try Sandbox()
        try box.file("A/a.txt", "from A")
        try box.folder("B")
        try box.file("B/a.txt", "in B")
        let r = ops.paste([box.url("A/a.txt")], into: box.url("B"), mode: .move)
        #expect(r.moved == [JournalItem(from: box.url("A/a.txt"), to: box.url("B/a 2.txt"))])
        #expect(!FileManager.default.fileExists(atPath: box.url("A/a.txt").path))
        #expect(try box.text("B/a.txt") == "in B" && box.text("B/a 2.txt") == "from A")
    }

    @Test func movingIntoTheFolderItIsInDoesNothing() throws {
        let box = try Sandbox()
        try box.file("a.txt")
        let r = ops.paste([box.url("a.txt")], into: box.root, mode: .move)
        #expect(r.skipped == [box.url("a.txt")] && r.moved.isEmpty && r.failures.isEmpty)
        #expect(try box.names() == ["a.txt"])
    }

    @Test func aFolderCannotGoIntoItself() throws {
        let box = try Sandbox()
        try box.folder("Alpha/Deep")
        let into = ops.paste([box.url("Alpha")], into: box.url("Alpha"), mode: .copy)
        let deeper = ops.paste([box.url("Alpha")], into: box.url("Alpha/Deep"), mode: .move)
        #expect(into.failures == [FileOpFailure(url: box.url("Alpha"), reason: .folderIntoItself)])
        #expect(deeper.failures == [FileOpFailure(url: box.url("Alpha"), reason: .folderIntoItself)])
        #expect(try box.names("Alpha") == ["Deep"], "nothing was created")
        // an alias spelling of the same folder (here: through a symlink) is caught by inode, not by comparing paths
        try FileManager.default.createSymbolicLink(at: box.url("alias"), withDestinationURL: box.url("Alpha/Deep"))
        let viaLink = ops.paste([box.url("Alpha")], into: box.url("alias"), mode: .copy)
        #expect(viaLink.failures.first?.reason == .folderIntoItself)
    }

    @Test func aMissingSourceAndABadDestinationAreFailuresNotCrashes() throws {
        let box = try Sandbox()
        try box.file("f.txt")
        let gone = ops.paste([box.url("nope.txt")], into: box.root, mode: .copy)
        #expect(gone.failures == [FileOpFailure(url: box.url("nope.txt"), reason: .notFound)])
        let notFolder = ops.paste([box.url("f.txt")], into: box.url("f.txt"), mode: .copy)
        #expect(notFolder.failures.first?.reason == .notAFolder)
        let nowhere = ops.paste([box.url("f.txt")], into: box.url("missing"), mode: .copy)
        #expect(nowhere.failures.first?.reason == .notFound)
    }

    @Test func oneFailureDoesNotStopTheRest() throws {
        let box = try Sandbox()
        try box.file("a.txt")
        try box.file("c.txt")
        try box.folder("D")
        let r = ops.paste([box.url("a.txt"), box.url("b-missing.txt"), box.url("c.txt")], into: box.url("D"), mode: .copy)
        #expect(r.landed == [box.url("D/a.txt"), box.url("D/c.txt")])
        #expect(r.failures.map(\.name) == ["b-missing.txt"])
    }

    @Test func aReadOnlyFolderSaysSo() throws {
        let box = try Sandbox()
        try box.file("a.txt")
        let locked = try box.folder("Locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        let r = ops.paste([box.url("a.txt")], into: locked, mode: .copy)
        #expect(r.failures.first?.reason == .permissionDenied, "\(r.failures)")
        #expect(try box.names("Locked").isEmpty)
        let made = ops.newFolder(in: locked)
        #expect(made.failureReason == .permissionDenied)
    }

    @Test func aMoveAcrossDisksCopiesVerifiesThenRemovesTheOriginal() throws {
        let box = try Sandbox()
        try box.file("A/dir/inner.txt", "inner")
        try box.folder("B")
        var crossDisk = ops
        // EXDEV for the item in its place, a real rename for the finished copy (it sits in the hidden working folder)
        crossDisk.moveWithoutReplacing = { source, target in
            if source.deletingLastPathComponent().lastPathComponent.hasPrefix(".se-copy-") {
                try FileSystem.moveWithoutReplacing(source, to: target)
            } else {
                throw FileSystem.posixError(EXDEV)
            }
        }
        let r = crossDisk.paste([box.url("A/dir")], into: box.url("B"), mode: .move)
        #expect(r.failures.isEmpty)
        #expect(r.moved == [JournalItem(from: box.url("A/dir"), to: box.url("B/dir"))] && r.copied.isEmpty)
        #expect(try box.text("B/dir/inner.txt") == "inner")
        #expect(!FileManager.default.fileExists(atPath: box.url("A/dir").path), "the original goes only after the copy is checked")
    }

    @Test func aMoveAcrossDisksKeepsTheOriginalWhenTheCopyIsNotComplete() throws {
        let box = try Sandbox()
        try box.file("A/big.bin", "0123456789")
        try box.folder("B")
        var crossDisk = ops
        crossDisk.moveWithoutReplacing = { source, target in
            if source.deletingLastPathComponent().lastPathComponent.hasPrefix(".se-copy-") {
                try FileSystem.moveWithoutReplacing(source, to: target)
            } else {
                throw FileSystem.posixError(EXDEV)
            }
        }
        crossDisk.copy = { _, target in try Data("012".utf8).write(to: target) }  // a short copy
        let r = crossDisk.paste([box.url("A/big.bin")], into: box.url("B"), mode: .move)
        #expect(r.failures == [FileOpFailure(url: box.url("A/big.bin"), reason: .changedWhileCopying)])
        #expect(try box.text("A/big.bin") == "0123456789", "the original is kept")
        #expect(r.moved.isEmpty && r.copied.count == 1)
    }

    @Test func completeCopyChecksStructure() throws {
        let box = try Sandbox()
        try box.file("one/a.txt", "aaa")
        try box.file("one/sub/b.txt", "bb")
        try FileManager.default.copyItem(at: box.url("one"), to: box.url("two"))
        #expect(FileOperations.isCompleteCopy(box.url("one"), box.url("two")))
        try box.file("two/sub/b.txt", "bbbb")
        #expect(!FileOperations.isCompleteCopy(box.url("one"), box.url("two")), "another size")
        try box.file("two/sub/b.txt", "bb")
        try box.file("two/extra.txt")
        #expect(!FileOperations.isCompleteCopy(box.url("one"), box.url("two")), "an extra name")
        try FileManager.default.removeItem(at: box.url("two/extra.txt"))
        try FileManager.default.removeItem(at: box.url("two/sub/b.txt"))
        #expect(!FileOperations.isCompleteCopy(box.url("one"), box.url("two")), "a missing item")
    }

    // MARK: copies keep everything Finder keeps

    private func setXattr(_ url: URL, _ name: String, _ data: Data) {
        data.withUnsafeBytes { _ = setxattr(url.path, name, $0.baseAddress, data.count, 0, XATTR_NOFOLLOW) }
    }

    private func xattrs(_ url: URL) -> [String] {
        let size = listxattr(url.path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: size)
        listxattr(url.path, &buffer, size, XATTR_NOFOLLOW)
        return buffer.split(separator: 0).map { String(cString: Array($0) + [0]) }.sorted()
    }

    private func tagged(_ url: URL, _ tags: [String]) throws {
        let plist = try PropertyListSerialization.data(fromPropertyList: tags, format: .binary, options: 0)
        setXattr(url, "com.apple.metadata:_kMDItemUserTags", plist)
    }

    @Test func aCopyKeepsTagsAttributesForksFlagsAclDatesAndPermissions() throws {
        let box = try Sandbox()
        let src = try box.file("A/photo.jpg", "pixels")
        try box.folder("B")
        try tagged(src, ["Red\n6", "Work"])
        setXattr(src, "com.example.custom", Data("v".utf8))
        setXattr(src, "com.apple.ResourceFork", Data(repeating: 7, count: 300))
        setXattr(src, "com.apple.quarantine", Data("0083;5e5e5e5e;Safari;".utf8))
        var hidden = URLResourceValues()
        hidden.isHidden = true
        var mutable = src
        try mutable.setResourceValues(hidden)
        try Sandbox.run("/bin/chmod", ["+a", "everyone deny chown", src.path])
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.creationDate: old, .modificationDate: old, .posixPermissions: 0o640], ofItemAtPath: src.path)

        let r = ops.paste([src], into: box.url("B"), mode: .copy)
        #expect(r.failures.isEmpty, "\(r.failures)")
        let copy = box.url("B/photo.jpg")

        #expect(try copy.resourceValues(forKeys: [.tagNamesKey]).tagNames == ["Red", "Work"], "Finder tags survive")
        #expect(xattrs(copy).contains("com.example.custom"))
        #expect(xattrs(copy).contains("com.apple.ResourceFork"), "resource fork")
        #expect(xattrs(copy).contains("com.apple.quarantine"))
        #expect(try copy.resourceValues(forKeys: [.isHiddenKey]).isHidden == true, "the hidden flag")
        #expect(try Sandbox.run("/bin/ls", ["-le", copy.path]).contains("deny chown"), "the ACL")
        let attrs = try FileManager.default.attributesOfItem(atPath: copy.path)
        #expect(attrs[.creationDate] as? Date == old && attrs[.modificationDate] as? Date == old, "dates")
        #expect((attrs[.posixPermissions] as? Int) == 0o640, "permissions")
    }

    @Test func aLockedFileAndAReadOnlyFolderAreCopiedWholeAndStayLocked() throws {
        let box = try Sandbox()
        let locked = try box.file("A/locked.txt", "L")
        let readOnly = try box.folder("A/ReadOnly")
        try box.file("A/ReadOnly/in.txt", "in")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnly.path)
        _ = try Sandbox.run("/usr/bin/chflags", ["uchg", locked.path])
        try box.folder("B")
        defer {
            _ = try? Sandbox.run("/usr/bin/chflags", ["-R", "nouchg", box.root.path])
            _ = try? Sandbox.run("/bin/chmod", ["-R", "u+rwx", box.root.path])
        }
        let r = ops.paste([locked, readOnly], into: box.url("B"), mode: .copy)
        #expect(r.failures.isEmpty, "\(r.failures)")
        #expect(try Sandbox.run("/bin/ls", ["-lO", box.url("B/locked.txt").path]).contains("uchg"), "the lock is kept")
        let mode = try FileManager.default.attributesOfItem(atPath: box.url("B/ReadOnly").path)[.posixPermissions] as? Int
        #expect(mode == 0o555, "the folder stays read-only")
        #expect(try box.text("B/ReadOnly/in.txt") == "in")
        #expect(try box.names("B") == ["ReadOnly", "locked.txt"], "no hidden working folder is left")
    }

    @Test func anAclThatDeniesDeleteDoesNotStopACopy() throws {
        let box = try Sandbox()
        let src = try box.file("A/guarded.txt", "g")
        try Sandbox.run("/bin/chmod", ["+a", "everyone deny delete", src.path])
        try box.folder("B")
        defer { _ = try? Sandbox.run("/bin/chmod", ["-RN", box.root.path]) }
        let r = ops.paste([src], into: box.url("B"), mode: .copy)
        #expect(r.failures.isEmpty, "\(r.failures)")
        #expect(try Sandbox.run("/bin/ls", ["-le", box.url("B/guarded.txt").path]).contains("deny delete"))
        #expect(try box.names("B") == ["guarded.txt"], "no hidden working folder is left")
    }

    @Test func aCopiedFolderKeepsWhatIsInsideIt() throws {
        let box = try Sandbox()
        let inner = try box.file("Proj/src/main.swift", "print(1)")
        try tagged(inner, ["Blue"])
        try tagged(box.url("Proj"), ["Green"])
        try FileManager.default.createSymbolicLink(atPath: box.url("Proj/link").path, withDestinationPath: "src/main.swift")
        let r = ops.duplicate([box.url("Proj")])
        #expect(r.failures.isEmpty && r.landed == [box.url("Proj copy")])
        #expect(try box.url("Proj copy/src/main.swift").resourceValues(forKeys: [.tagNamesKey]).tagNames == ["Blue"])
        #expect(try box.url("Proj copy").resourceValues(forKeys: [.tagNamesKey]).tagNames == ["Green"])
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: box.url("Proj copy/link").path) == "src/main.swift", "a link stays a link")
        #expect(FileOperations.isCompleteCopy(box.url("Proj"), box.url("Proj copy")))
    }

    // MARK: duplicate

    @Test func duplicateNamesCopyThenCopyTwo() throws {
        let box = try Sandbox()
        try box.file("one.txt", "1")
        try box.folder("Alpha")
        try box.folder("Foo.app")
        let first = ops.duplicate([box.url("one.txt"), box.url("Alpha"), box.url("Foo.app")])
        #expect(first.landed == [box.url("one copy.txt"), box.url("Alpha copy"), box.url("Foo copy.app")])
        let second = ops.duplicate([box.url("one.txt"), box.url("one copy.txt")])
        #expect(second.landed == [box.url("one copy 2.txt"), box.url("one copy 3.txt")])
        #expect(second.items.first == JournalItem(from: box.url("one.txt"), to: box.url("one copy 2.txt")))
        #expect(try box.names().filter { $0.hasPrefix(".") }.isEmpty)
    }

    // MARK: new folder / file, atomic names

    @Test func newItemsAreNumberedAndEmpty() throws {
        let box = try Sandbox()
        #expect(ops.newFolder(in: box.root).value == box.url("untitled folder"))
        #expect(ops.newFolder(in: box.root).value == box.url("untitled folder 2"))
        #expect(ops.newFile(.text, in: box.root).value == box.url("untitled.txt"))
        #expect(ops.newFile(.text, in: box.root).value == box.url("untitled 2.txt"))
        #expect(ops.newFile(.markdown, in: box.root).value == box.url("untitled.md"))
        #expect(try Data(contentsOf: box.url("untitled.txt")).isEmpty)
        // an existing item with the name — even a broken link — is never touched
        try FileManager.default.createSymbolicLink(atPath: box.url("untitled 3.txt").path, withDestinationPath: "/nonexistent")
        #expect(ops.newFile(.text, in: box.root).value == box.url("untitled 4.txt"))
    }

    @Test func manyAtOnceNeverShareAName() throws {
        let box = try Sandbox()
        let ops = self.ops
        let root = box.root
        let results = LockedBox([URL]())
        DispatchQueue.concurrentPerform(iterations: 40) { _ in
            if let url = ops.newFolder(in: root).value { results.append(url) }
        }
        #expect(Set(results.value.map(\.path)).count == 40, "40 callers, 40 different names")
        #expect(try box.names().count == 40)
    }

    @Test func aTakenNameIsNeverReplacedByAMove() throws {
        let box = try Sandbox()
        try box.file("a.txt", "A")
        try box.file("b.txt", "B")
        #expect(throws: POSIXError.self) { try FileSystem.moveWithoutReplacing(box.url("a.txt"), to: box.url("b.txt")) }
        #expect(try box.text("a.txt") == "A" && box.text("b.txt") == "B")
        try box.folder("dir")
        #expect(throws: POSIXError.self) { try FileSystem.moveWithoutReplacing(box.url("a.txt"), to: box.url("dir")) }
    }

    // MARK: rename

    @Test func renameChangesTheNameInPlace() throws {
        let box = try Sandbox()
        try box.file("old.txt", "x")
        #expect(ops.rename(box.url("old.txt"), to: "new.txt").value == box.url("new.txt"))
        #expect(try box.names() == ["new.txt"])
        #expect(ops.rename(box.url("new.txt"), to: "new.txt").value == box.url("new.txt"), "the same name is nothing to do")
    }

    @Test func renameRefusesATakenNameAndKeepsBothFiles() throws {
        let box = try Sandbox()
        try box.file("a.txt", "A")
        try box.file("b.txt", "B")
        let r = ops.rename(box.url("a.txt"), to: "b.txt")
        #expect(r.failureReason == .nameTaken)
        #expect(try box.text("a.txt") == "A" && box.text("b.txt") == "B")
        // a folder cannot replace an empty folder either
        try box.folder("D1")
        try box.folder("D2")
        #expect(ops.rename(box.url("D1"), to: "D2").failureReason == .nameTaken)
    }

    @Test func renameCanChangeOnlyTheCase() throws {
        let box = try Sandbox()
        try box.file("a.txt", "A")
        #expect(ops.rename(box.url("a.txt"), to: "A.txt").value == box.url("A.txt"))
        #expect(try box.names() == ["A.txt"])
    }

    @Test func renameRefusesNamesFinderRefuses() throws {
        let box = try Sandbox()
        try box.file("a.txt")
        for bad in ["", "  ", "x/y", "x:y", ".", "..", String(repeating: "n", count: 300)] {
            #expect(ops.rename(box.url("a.txt"), to: bad).value == nil, "“\(bad.prefix(10))” must be refused")
        }
        #expect(try box.names() == ["a.txt"])
        #expect(ops.rename(box.url("gone.txt"), to: "b.txt").failureReason == .notFound)
    }

    @Test func renameKeepsEverythingOnTheItem() throws {
        let box = try Sandbox()
        let src = try box.file("a.txt", "A")
        try tagged(src, ["Red\n6"])
        let r = ops.rename(src, to: "b.txt")
        #expect(try r.value?.resourceValues(forKeys: [.tagNamesKey]).tagNames == ["Red"])
    }

    // MARK: trash

    @Test func trashMovesIntoTheStandInFolderAndSaysWhere() throws {
        let box = try Sandbox()
        let trash = try box.folder("Trash")
        let ops = FileOperations(trasher: .folder(trash))
        try box.file("a.txt", "first")
        try box.folder("Alpha")
        let r = ops.trash([box.url("a.txt"), box.url("Alpha")])
        #expect(r.failures.isEmpty)
        #expect(r.items == [JournalItem(from: box.url("a.txt"), to: box.url("Trash/a.txt")), JournalItem(from: box.url("Alpha"), to: box.url("Trash/Alpha"))])
        #expect(try box.names("Trash") == ["Alpha", "a.txt"])
        #expect(!FileManager.default.fileExists(atPath: box.url("a.txt").path))
        // a second a.txt does not replace the first one in the Trash
        try box.file("a.txt", "second")
        let again = ops.trash([box.url("a.txt")])
        #expect(again.landed == [box.url("Trash/a 2.txt")])
        #expect(try box.text("Trash/a.txt") == "first")
    }

    @Test func trashRefusesWhatMustNotGo() throws {
        let box = try Sandbox()
        let home = try box.folder("home")
        let inner = try box.folder("home/Documents")
        let ops = FileOperations(trasher: .folder(try box.folder("Trash")), protectedFolders: [inner])
        // home holds a protected folder → refused; so does the root; the protected folder itself too
        let r = ops.trash([URL(fileURLWithPath: "/"), home, inner])
        #expect(r.items.isEmpty)
        #expect(r.failures.map(\.reason) == [.refused("it is the startup disk"), .refused("it holds your home folder"), .refused("it holds your home folder")])
        #expect(FileManager.default.fileExists(atPath: inner.path))
        #expect(ops.trash([box.url("missing")]).failures.first?.reason == .notFound)
    }

    // MARK: environment

    @Test func theTrashFolderSeamIsE2EOnly() {
        let real = URL(fileURLWithPath: "/Users/real", isDirectory: true)
        #expect(AppEnvironment(env: ["SE_TRASH_DIR": "/private/tmp/t"], realHome: real).trashDirectory == nil, "ignored without SE_E2E")
        #expect(AppEnvironment(env: [:], realHome: real).trashDirectory == nil)
        #expect(AppEnvironment(env: ["SE_E2E": "1", "SE_TRASH_DIR": "/private/tmp/t/"], realHome: real).trashDirectory == PathUtil.url("/private/tmp/t"))
        // under e2e the real Trash is never the default
        let e2e = AppEnvironment(env: ["SE_E2E": "1", "SE_USER_DATA": "/private/tmp/ud"], realHome: real)
        #expect(e2e.trashDirectory == PathUtil.url("/private/tmp/ud/Trash"))
    }

    @Test func theClipboardSeamIsE2EOnly() {
        let real = URL(fileURLWithPath: "/Users/real", isDirectory: true)
        // outside e2e the general pasteboard (shared with Finder) is used whatever the variable says
        #expect(AppEnvironment(env: ["SE_PASTEBOARD": "x"], realHome: real).pasteboardName == nil)
        #expect(AppEnvironment(env: [:], realHome: real).pasteboardName == nil)
        // under e2e a private one: the named one, else one named after the socket — never the developer's clipboard
        #expect(AppEnvironment(env: ["SE_E2E": "1", "SE_PASTEBOARD": "se.test.1"], realHome: real).pasteboardName == "se.test.1")
        let byDefault = AppEnvironment(env: ["SE_E2E": "1", "SE_E2E_SOCKET": "/private/tmp/se-e2e-run-ab12/driver.sock"], realHome: real)
        #expect(byDefault.pasteboardName == "se.e2e.se-e2e-run-ab12", "named after the run folder — every run's socket is called driver.sock")
        #expect(AppEnvironment(env: ["SE_E2E": "1"], realHome: real).pasteboardName?.hasPrefix("se.e2e.") == true)
    }
}

/// A value several threads add to.
final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { lock.withLock { stored } }
    func append<E>(_ element: E) where T == [E] { lock.withLock { stored.append(element) } }
}

extension Result {
    var value: Success? { if case .success(let v) = self { return v } else { return nil } }
}

extension Result where Failure == FileOpFailure {
    var failureReason: FileOpFailure.Reason? { if case .failure(let f) = self { return f.reason } else { return nil } }
}
