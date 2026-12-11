import Foundation
import Testing

@testable import SuperExplorerCore

/// The cases a file explorer loses files in (F1 review): another case of a taken name, links, packages, the same paste twice at
/// once, a copy that dies half-way, a real second volume. Real files, like `FileOperationsTests`.
@Suite("File operations — data safety")
struct FileOperationsSafetyTests {
    let ops = FileOperations(trasher: .folder(URL(fileURLWithPath: "/nonexistent")))

    private func hidden(_ box: Sandbox, _ relative: String = "") throws -> [String] {
        try box.names(relative).filter { $0.hasPrefix(".se-") }
    }

    // MARK: names

    @Test func aNameThatDiffersOnlyInCaseIsTaken() throws {
        let box = try Sandbox()
        try box.file("A/a.txt", "lower")
        try box.file("B/A.TXT", "UPPER")
        let copied = ops.paste([box.url("A/a.txt")], into: box.url("B"), mode: .copy)
        #expect(copied.failures.isEmpty)
        #expect(try box.names("B") == ["A.TXT", "a 2.txt"])
        #expect(try box.text("B/A.TXT") == "UPPER", "the item with the other case is untouched")
        let moved = ops.paste([box.url("A/a.txt")], into: box.url("B"), mode: .move)
        #expect(moved.failures.isEmpty)
        #expect(try box.names("B") == ["A.TXT", "a 2.txt", "a 3.txt"])
        #expect(try box.text("B/A.TXT") == "UPPER")
        #expect(try box.text("B/a 3.txt") == "lower")
    }

    @Test func aFolderNeverMergesIntoAFolderOfTheSameName() throws {
        let box = try Sandbox()
        try box.file("A/Photos/new.jpg", "new")
        try box.file("B/photos/old.jpg", "old")
        let r = ops.paste([box.url("A/Photos")], into: box.url("B"), mode: .move)
        #expect(r.failures.isEmpty)
        #expect(try box.names("B") == ["Photos 2", "photos"])
        #expect(try box.names("B/photos") == ["old.jpg"], "nothing was merged into the folder that was there")
        #expect(try box.names("B/Photos 2") == ["new.jpg"])
    }

    @Test func renameToAnotherItemsNameInAnotherCaseIsRefused() throws {
        let box = try Sandbox()
        try box.file("a.txt", "A")
        try box.file("b.txt", "B")
        #expect(ops.rename(box.url("a.txt"), to: "B.TXT").failureReason == .nameTaken)
        #expect(try box.names() == ["a.txt", "b.txt"])
        #expect(try box.text("b.txt") == "B")
    }

    @Test func aHardLinkOfTheSameFileIsStillAnotherName() throws {
        let box = try Sandbox()
        try box.file("a.txt", "A")
        try FileManager.default.linkItem(at: box.url("a.txt"), to: box.url("b.txt"))
        #expect(ops.rename(box.url("a.txt"), to: "b.txt").failureReason == .nameTaken, "same inode, but another item of the folder")
        #expect(try box.names() == ["a.txt", "b.txt"])
    }

    // MARK: a folder into itself

    @Test func aFolderCannotGoIntoItselfHoweverThePathIsSpelled() throws {
        let box = try Sandbox()
        try box.folder("Alpha/Deep/Deeper")
        let shouting = URL(fileURLWithPath: box.root.path + "/ALPHA/deep/DEEPER")
        for mode in [PasteMode.copy, .move] {
            let r = ops.paste([box.url("Alpha")], into: shouting, mode: mode)
            #expect(r.failures.map(\.reason) == [.folderIntoItself], "\(mode): \(r)")
        }
        // the source spelled in another case too
        let r = ops.paste([URL(fileURLWithPath: box.root.path + "/ALPHA")], into: box.url("Alpha/Deep"), mode: .move)
        #expect(r.failures.map(\.reason) == [.folderIntoItself])
        #expect(try box.names("Alpha/Deep/Deeper").isEmpty && box.names("Alpha") == ["Deep"])
    }

    // MARK: links

    @Test func linksAreCopiedAndMovedAsLinks() throws {
        let box = try Sandbox()
        try box.file("A/real/inner.txt", "inner")
        try box.file("A/file.txt", "f")
        let fm = FileManager.default
        try fm.createSymbolicLink(atPath: box.url("A/toFolder").path, withDestinationPath: "real")
        try fm.createSymbolicLink(atPath: box.url("A/toFile").path, withDestinationPath: "file.txt")
        try fm.createSymbolicLink(atPath: box.url("A/broken").path, withDestinationPath: "nowhere")
        try box.folder("B")
        let links = ["toFolder", "toFile", "broken"].map { box.url("A/\($0)") }
        let copied = ops.paste(links, into: box.url("B"), mode: .copy)
        #expect(copied.failures.isEmpty, "\(copied.failures)")
        #expect(try fm.destinationOfSymbolicLink(atPath: box.url("B/toFolder").path) == "real")
        #expect(try fm.destinationOfSymbolicLink(atPath: box.url("B/toFile").path) == "file.txt")
        #expect(try fm.destinationOfSymbolicLink(atPath: box.url("B/broken").path) == "nowhere")
        #expect(try box.names("A/real") == ["inner.txt"], "what a link points at is never copied or touched")

        // a link to a folder may go INTO that folder: it is only a link
        let into = ops.paste([box.url("A/toFolder")], into: box.url("A/real"), mode: .move)
        #expect(into.failures.isEmpty && into.moved.count == 1)
        #expect(try fm.destinationOfSymbolicLink(atPath: box.url("A/real/toFolder").path) == "real")

        // a folder that holds links: the links stay links inside the copy
        try fm.createSymbolicLink(atPath: box.url("A/real/up").path, withDestinationPath: "../file.txt")
        let tree = ops.duplicate([box.url("A/real")])
        #expect(tree.failures.isEmpty)
        #expect(try fm.destinationOfSymbolicLink(atPath: box.url("A/real copy/up").path) == "../file.txt")

        // renaming and trashing a link act on the link
        #expect(ops.rename(box.url("B/toFile"), to: "renamed").value == box.url("B/renamed"))
        #expect(try box.text("A/file.txt") == "f")
        let trashing = FileOperations(trasher: .folder(try box.folder("Trash")))
        #expect(trashing.trash([box.url("B/toFolder")]).failures.isEmpty)
        #expect(try box.names("A/real").contains("inner.txt"))
    }

    // MARK: packages

    @Test func aPackageIsCopiedWholeAndKeepsItsExtension() throws {
        let box = try Sandbox()
        try box.file("A/Tool.app/Contents/MacOS/tool", "bin")
        try box.file("A/Tool.app/Contents/Info.plist", "plist")
        try box.folder("B")
        _ = ops.paste([box.url("A/Tool.app")], into: box.url("B"), mode: .copy)
        let second = ops.paste([box.url("A/Tool.app")], into: box.url("B"), mode: .copy)
        #expect(second.failures.isEmpty)
        #expect(try box.names("B") == ["Tool 2.app", "Tool.app"])
        #expect(try box.text("B/Tool 2.app/Contents/MacOS/tool") == "bin")
        #expect(ops.duplicate([box.url("A/Tool.app")]).landed == [box.url("A/Tool copy.app")])
        // nothing can be pasted "into itself" through a package either
        let inside = ops.paste([box.url("A/Tool.app")], into: box.url("A/Tool.app/Contents"), mode: .move)
        #expect(inside.failures.map(\.reason) == [.folderIntoItself])
    }

    // MARK: the same paste twice at once

    @Test func theSamePasteTwiceAtOnceMakesTwoCompleteCopies() throws {
        let box = try Sandbox()
        for i in 0..<20 { try box.file("A/dir/f\(i).txt", "content \(i)") }
        try box.file("A/one.txt", "one")
        try box.folder("B")
        let sources = [box.url("A/dir"), box.url("A/one.txt")]
        let ops = self.ops
        let destination = box.url("B")
        let results = Mutex([PasteResult]())
        DispatchQueue.concurrentPerform(iterations: 6) { _ in
            let r = ops.paste(sources, into: destination, mode: .copy)
            results.withLock { $0.append(r) }
        }
        let all = results.withLock { $0 }
        #expect(all.allSatisfy { $0.failures.isEmpty && $0.copied.count == 2 })
        let landed = all.flatMap(\.landed)
        #expect(Set(landed).count == 12, "every copy has its own name")
        #expect(try box.names("B") == ["dir", "dir 2", "dir 3", "dir 4", "dir 5", "dir 6", "one 2.txt", "one 3.txt", "one 4.txt", "one 5.txt", "one 6.txt", "one.txt"])
        for name in try box.names("B") where name.hasPrefix("dir") {
            #expect(try box.names("B/\(name)").count == 20, "\(name) is complete")
        }
        #expect(try hidden(box, "B").isEmpty, "no working folder is left")
    }

    @Test func theSameCutPastedTwiceAtOnceMovesOnceAndLosesNothing() throws {
        let box = try Sandbox()
        try box.file("A/one.txt", "one")
        try box.folder("B")
        let ops = self.ops
        let (source, destination) = (box.url("A/one.txt"), box.url("B"))
        let results = Mutex([PasteResult]())
        DispatchQueue.concurrentPerform(iterations: 4) { _ in
            let r = ops.paste([source], into: destination, mode: .move)
            results.withLock { $0.append(r) }
        }
        let all = results.withLock { $0 }
        #expect(all.filter { $0.moved.count == 1 }.count == 1, "exactly one of them moved it")
        #expect(all.flatMap(\.failures).allSatisfy { $0.reason == .notFound })
        #expect(try box.names("B") == ["one.txt"] && box.text("B/one.txt") == "one")
    }

    // MARK: a copy that fails half-way

    @Test func aCopyThatFailsHalfWayLeavesNothingBehind() throws {
        let box = try Sandbox()
        try box.file("A/big/1.bin", "1")
        try box.file("A/big/2.bin", "2")
        try box.folder("B")
        var failing = ops
        failing.copy = { source, target in
            // half of the folder arrives, then the disk is "full"
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            try Data("1".utf8).write(to: target.appendingPathComponent("1.bin"))
            throw POSIXError(.ENOSPC)
        }
        let r = failing.paste([box.url("A/big")], into: box.url("B"), mode: .copy)
        #expect(r.failures.map(\.reason) == [.diskFull])
        #expect(try box.names("B").isEmpty, "neither a half-written folder nor a working folder")
        #expect(try box.names("A/big") == ["1.bin", "2.bin"], "the original is whole")
        let dup = failing.duplicate([box.url("A/big")])
        #expect(dup.failures.map(\.reason) == [.diskFull])
        #expect(try box.names("A") == ["big"])
    }

    @Test func aMoveAcrossDisksThatFailsHalfWayKeepsTheOriginal() throws {
        let box = try Sandbox()
        try box.file("A/big/1.bin", "1")
        try box.file("A/big/2.bin", "2")
        try box.folder("B")
        var failing = ops
        failing.moveWithoutReplacing = { source, target in
            if source.deletingLastPathComponent().lastPathComponent.hasPrefix(".se-copy-") {
                try FileSystem.moveWithoutReplacing(source, to: target)
            } else {
                throw FileSystem.posixError(EXDEV)
            }
        }
        failing.copy = { _, target in
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            try Data("1".utf8).write(to: target.appendingPathComponent("1.bin"))
            throw POSIXError(.EIO)
        }
        let r = failing.paste([box.url("A/big")], into: box.url("B"), mode: .move)
        #expect(r.moved.isEmpty && r.copied.isEmpty && r.failures.count == 1)
        #expect(try box.names("B").isEmpty)
        #expect(try box.names("A/big") == ["1.bin", "2.bin"])
    }

    /// The straight-to-the-name way (an ACL that denies delete makes the rename out of the working folder refuse) must number a
    /// taken name like every other copy, and must not leave half an item under the final name when it fails.
    @Test func theStraightCopyNumbersATakenNameAndCleansUpAfterItself() throws {
        let box = try Sandbox()
        let src = try box.file("A/guarded.txt", "new")
        try Sandbox.run("/bin/chmod", ["+a", "everyone deny delete", src.path])
        defer { _ = try? Sandbox.run("/bin/chmod", ["-RN", box.root.path]) }
        try box.file("B/guarded.txt", "old")
        let r = ops.paste([src], into: box.url("B"), mode: .copy)
        #expect(r.failures.isEmpty, "\(r.failures)")
        #expect(try box.names("B") == ["guarded 2.txt", "guarded.txt"])
        #expect(try box.text("B/guarded.txt") == "old", "the taken name is never replaced")
        #expect(try box.text("B/guarded 2.txt") == "new")

        // the straight copy dies half-way: its own half-made item goes, the items that were there stay
        var failing = ops
        failing.copy = { source, target in
            if target.deletingLastPathComponent().lastPathComponent.hasPrefix(".se-copy-") {
                try CopyEngine.copy(from: source, to: target)
            } else {
                try Data("ha".utf8).write(to: target)
                throw POSIXError(.ENOSPC)
            }
        }
        let half = failing.paste([src], into: box.url("B"), mode: .copy)
        #expect(half.failures.map(\.reason) == [.diskFull])
        #expect(try box.names("B") == ["guarded 2.txt", "guarded.txt"], "no half-written “guarded 3.txt”, no working folder")
        #expect(try box.text("B/guarded.txt") == "old")
    }

    // MARK: a copy the app died in

    @Test func aCopyTheAppDiedInIsCleanedUpAtTheNextLaunch() throws {
        let box = try Sandbox()
        try box.file("A/big/1.bin", "1")
        try box.folder("B")
        let file = box.url("settings/staging.json")
        var dying = FileOperations(trasher: ops.trasher, ledger: StagingLedger(file: file, processID: 4242))
        let seen = Mutex([String]())
        dying.copy = { source, target in
            try CopyEngine.copy(from: source, to: target)
            // the ledger is on disk BEFORE the working folder holds anything
            seen.withLock { $0.append((try? String(contentsOf: file, encoding: .utf8)) ?? "") }
        }
        let done = dying.paste([box.url("A/big")], into: box.url("B"), mode: .copy)
        #expect(done.failures.isEmpty && seen.withLock { $0 }.first?.contains(box.url("B").path) == true)
        #expect(!FileManager.default.fileExists(atPath: file.path), "an operation that returned is not listed any more")

        // now a run that really died: its entry is still in the file, its working folder still in B
        let dead = StagingLedger(file: file, processID: 4242)
        let id = dead.begin(in: [box.url("B")])
        try box.file("B/\(StagingLedger.prefix)\(id)-abcd1234/big/1.bin", "half")
        try box.file("B/\(StagingLedger.prefix)\(UUID().uuidString)-abcd1234/other.bin", "someone else's")
        try box.file("B/.se-copy-notes.txt", "a user's own file")
        try FileManager.default.createSymbolicLink(atPath: box.url("B/\(StagingLedger.prefix)\(id)-link").path, withDestinationPath: box.url("A").path)
        let before = try box.names("B").count

        #expect(StagingLedger.isHolderName(StagingLedger.holderName(operation: id)))
        #expect(!StagingLedger.isHolderName(".se-copy-notes.txt") && !StagingLedger.isHolderName(".se-copy-") && !StagingLedger.isHolderName("se-copy-\(id)-abcd1234"))

        // while that process is alive (another copy of the app) nothing of it is touched
        #expect(StagingLedger(file: file, processID: 1, isAlive: { _ in true }).sweepLeftovers().isEmpty)
        #expect(try box.names("B").count == before)

        let next = StagingLedger(file: file, processID: 7, isAlive: { _ in false })
        let mine = next.begin(in: [box.url("B")])  // this run already works in B
        try box.file("B/\(StagingLedger.prefix)\(mine)-abcd1234/now.bin", "in progress")
        let removed = next.sweepLeftovers()
        #expect(removed == [box.url("B/\(StagingLedger.prefix)\(id)-abcd1234")])
        #expect(try box.names("B").count == before, "only the dead run's own working folder went (this run's came)")
        #expect(FileManager.default.fileExists(atPath: box.url("B/\(StagingLedger.prefix)\(mine)-abcd1234/now.bin").path))
        #expect(try box.text("B/.se-copy-notes.txt") == "a user's own file")
        #expect(try box.names("A") == ["big"], "a link under the working folder's name is not followed")
        next.end(mine)
        #expect(!FileManager.default.fileExists(atPath: file.path), "nothing left to remember")
        #expect(StagingLedger(file: file, processID: 8, isAlive: { _ in false }).sweepLeftovers().isEmpty)
    }

    // MARK: a real second volume (only when the review / CI mounts one)

    /// `SE_TEST_OTHER_VOLUME=/path/of/a/mounted/volume swift test --filter FileOperationsSafetyTests` — a real `EXDEV`: the copy,
    /// the check, then the delete. Skipped (passes) without the variable.
    @Test func aRealMoveToAnotherVolume() throws {
        guard let path = ProcessInfo.processInfo.environment["SE_TEST_OTHER_VOLUME"], !path.isEmpty else { return }
        let volume = URL(fileURLWithPath: path).fileNormalized
        let box = try Sandbox()
        let fm = FileManager.default
        try box.file("A/tree/inner/deep.txt", "deep")
        try box.file("A/tree/top.txt", "top")
        try fm.createSymbolicLink(atPath: box.url("A/tree/link").path, withDestinationPath: "top.txt")
        try box.file("A/one.txt", "one")
        try fm.createSymbolicLink(atPath: box.url("A/dangling").path, withDestinationPath: "nowhere")
        let there = volume.appendingPathComponent("se-f1-\(UUID().uuidString.prefix(6))").fileNormalized
        try fm.createDirectory(at: there, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: there) }
        #expect(FileSystem.info(there)?.st_dev != FileSystem.info(box.root)?.st_dev, "\(path) is not another volume")
        try Data("taken".utf8).write(to: there.appendingPathComponent("ONE.txt"))

        #expect(setxattr(box.url("A/one.txt").path, "com.example.review", "kept", 4, 0, 0) == 0)
        #expect(setxattr(box.url("A/tree").path, "com.example.review", "kept", 4, 0, 0) == 0)

        let sources = ["tree", "one.txt", "dangling"].map { box.url("A/\($0)") }
        let r = ops.paste(sources, into: there, mode: .move)
        // extended attributes (Finder tags are one) arrive too — on a volume without them (FAT, exFAT) in the `._name` file the system keeps
        for name in ["one 2.txt", "tree"] {
            #expect(getxattr(there.appendingPathComponent(name).path, "com.example.review", nil, 0, 0, 0) == 4, "\(name) lost its attribute")
        }
        #expect(r.failures.isEmpty, "\(r.failures)")
        #expect(r.moved.count == 3 && r.copied.isEmpty, "\(r)")
        #expect(try box.names("A").isEmpty, "the originals are gone only because the copies are complete")
        #expect(try fm.contentsOfDirectory(atPath: there.path).filter { !$0.hasPrefix("._") }.sorted() == ["ONE.txt", "dangling", "one 2.txt", "tree"])
        #expect(try String(contentsOf: there.appendingPathComponent("ONE.txt"), encoding: .utf8) == "taken")
        #expect(try String(contentsOf: there.appendingPathComponent("one 2.txt"), encoding: .utf8) == "one")
        #expect(try String(contentsOf: there.appendingPathComponent("tree/inner/deep.txt"), encoding: .utf8) == "deep")
        #expect(try fm.destinationOfSymbolicLink(atPath: there.appendingPathComponent("tree/link").path) == "top.txt")
        #expect(try fm.destinationOfSymbolicLink(atPath: there.appendingPathComponent("dangling").path) == "nowhere")

        // and back, onto a taken name
        try box.file("A/tree/mine.txt", "mine")
        let back = ops.paste([there.appendingPathComponent("tree")], into: box.url("A"), mode: .move)
        #expect(back.failures.isEmpty && back.moved.map(\.to) == [box.url("A/tree 2")], "\(back)")
        #expect(try box.names("A/tree") == ["mine.txt"])
        #expect(!fm.fileExists(atPath: there.appendingPathComponent("tree").path))
        #expect(try box.names("A").filter { $0.hasPrefix(".se-") }.isEmpty)
    }
}

/// A lock around a value (the test target builds for macOS 15, where `Synchronization.Mutex` is fine, but this keeps the import list short).
private final class Mutex<Value>: @unchecked Sendable {
    private var value: Value
    private let lock = NSLock()
    init(_ value: Value) { self.value = value }
    func withLock<R>(_ body: (inout Value) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&value)
    }
}
