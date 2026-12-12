import Foundation
import Synchronization
import Testing

@testable import SuperExplorerCore

/// Bytes, Cancel and "nothing half-written": the copy engine and the file operations under a `TransferTracker` (TR1), on real files.
@Suite("Transfers — the copy engine counts and can be stopped")
struct TransferEngineTests {
    let ops = FileOperations(trasher: .folder(URL(fileURLWithPath: "/nonexistent")))

    // MARK: counting

    @Test func aCopyCountsEveryByteAndEveryFileIncludingLinksAndEmptyFiles() throws {
        let box = try Sandbox()
        try box.file("Proj/a.txt", String(repeating: "a", count: 3000))
        try box.file("Proj/sub/b.bin", String(repeating: "b", count: 2_500_000))  // more than two chunks
        try box.file("Proj/sub/empty.txt", "")
        try FileManager.default.createSymbolicLink(atPath: box.url("Proj/link").path, withDestinationPath: "a.txt")
        try box.folder("B")

        let tracker = TransferTracker()
        let r = ops.paste([box.url("Proj")], into: box.url("B"), mode: .copy, transfer: tracker)
        #expect(r.failures.isEmpty && !r.cancelled, "\(r.failures)")
        let s = tracker.snapshot()
        #expect(s.bytesDone == 3000 + 2_500_000, "every byte, once: \(s.bytesDone)")
        #expect(s.filesDone == 4, "a.txt, b.bin, empty.txt and the link — folders are not files: \(s.filesDone)")
        #expect(try box.text("B/Proj/a.txt").count == 3000)
    }

    @Test func aClonedCopyStillCountsItsSizeBecauseNothingIsReadOfIt() throws {
        let box = try Sandbox()
        try box.file("big.bin", String(repeating: "x", count: 4_000_000))
        try box.folder("B")
        let tracker = TransferTracker()  // no throttle: the engine may clone on APFS (the temp folder is one)
        _ = ops.paste([box.url("big.bin")], into: box.url("B"), mode: .copy, transfer: tracker)
        #expect(tracker.snapshot().bytesDone == 4_000_000)
        #expect(tracker.snapshot().filesDone == 1)
    }

    @Test func theCurrentFileIsNamed() throws {
        let box = try Sandbox()
        try box.file("A/one.txt", "1")
        try box.folder("B")
        let tracker = TransferTracker()
        _ = ops.paste([box.url("A/one.txt")], into: box.url("B"), mode: .copy, transfer: tracker)
        #expect(tracker.snapshot().currentName == "one.txt")
    }

    // MARK: the engine alone

    @Test func theEngineNeverOverwritesWhatIsThere() throws {
        let box = try Sandbox()
        try box.file("src.txt", "new")
        try box.file("dst.txt", "OLD")
        #expect(throws: POSIXError.self) { try CopyEngine.copy(from: box.url("src.txt"), to: box.url("dst.txt")) }
        #expect(try box.text("dst.txt") == "OLD")

        // copyfile itself skips an existing destination of a folder copy WITHOUT an error: ours is the check
        try box.file("Dir/in.txt", "in")
        try box.file("Taken/keep.txt", "keep")
        #expect(throws: POSIXError.self) { try CopyEngine.copy(from: box.url("Dir"), to: box.url("Taken")) }
        #expect(try box.names("Taken") == ["keep.txt"], "nothing was merged into the folder that was there")
    }

    @Test func anErrorInTheMiddleOfAFolderStopsTheCopyInsteadOfSkippingTheFile() throws {
        let box = try Sandbox()
        try box.file("Dir/a.txt", "a")
        let hidden = try box.file("Dir/b.txt", "b")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: hidden.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: hidden.path) }
        // `copyfile` returns 0 here when the callback lets it carry on: the failure must be ours to report
        do {
            try CopyEngine.copy(from: box.url("Dir"), to: box.url("Out"))
            Issue.record("a file that cannot be read was skipped in silence")
        } catch let error as POSIXError {
            #expect(error.code == .EACCES)
        }
    }

    @Test func aSymbolicLinkIsCopiedAsALink() throws {
        let box = try Sandbox()
        try box.file("target.txt", "t")
        try FileManager.default.createSymbolicLink(atPath: box.url("link").path, withDestinationPath: "target.txt")
        try CopyEngine.copy(from: box.url("link"), to: box.url("link copy"))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: box.url("link copy").path) == "target.txt")
    }

    @Test func aMissingSourceIsNotFound() throws {
        let box = try Sandbox()
        do {
            try CopyEngine.copy(from: box.url("nope"), to: box.url("out"))
            Issue.record("copied something that is not there")
        } catch let error as POSIXError {
            #expect(error.code == .ENOENT)
        }
    }

    // MARK: cancel

    /// A tracker that cancels its transfer from inside the copy, at a known point: the copying thread itself says stop right after it
    /// wrote the chunk that took the transfer past `bytes` while `name` is the file being written. (A second thread that polls the
    /// counters and cancels "once the big file has started" loses the race on a busy machine: the copy is over before it runs.)
    /// Throttled by 1 ms a chunk only so that the file is written in 256 KiB chunks instead of cloned in one step.
    static func trackerThatCancels(inside name: String, after bytes: Int64 = 300_000) -> TransferTracker {
        TransferTracker(throttleMilliseconds: 1) { tracker in
            let now = tracker.snapshot()
            if now.currentName == name, now.bytesDone >= bytes { tracker.cancel() }
        }
    }

    /// The cancel comes from ANOTHER thread, as the app's does — and yet at a known point: the copying thread stops after its second
    /// chunk until that thread has cancelled. No clock decides whether the copy is "in the middle".
    @Test func aCancelStopsACopyInTheMiddleOfAFilePromptlyAndLeavesNoPartialFile() throws {
        let box = try Sandbox()
        try box.file("big.bin", String(repeating: "x", count: 6_000_000))  // 23 chunks of 256 KiB
        let reached = DispatchSemaphore(value: 0)
        let cancelled = DispatchSemaphore(value: 0)
        let bytesAtCancel = Mutex<Int64?>(nil)
        let tracker = TransferTracker(throttleMilliseconds: 1) { tracker in  // throttled: written in chunks, never cloned
            let done = tracker.snapshot().bytesDone
            guard done >= 2 * Int64(CopyEngine.throttledChunkBytes) else { return }
            let first = bytesAtCancel.withLock { seen in
                defer { seen = seen ?? done }
                return seen == nil
            }
            guard first else { return }
            reached.signal()
            _ = cancelled.wait(timeout: .now() + 60)  // the copy stands still until the other thread has cancelled
        }
        let canceller = Thread {
            reached.wait()
            tracker.cancel()
            cancelled.signal()
        }
        canceller.start()
        #expect(throws: TransferCancelled.self) { try CopyEngine.copy(from: box.url("big.bin"), to: box.url("copy.bin"), tracker: tracker) }
        let atCancel = try #require(bytesAtCancel.withLock { $0 }, "the copy never got as far as its second chunk")
        let done = tracker.snapshot().bytesDone
        #expect(atCancel > 0 && atCancel < 6_000_000, "the cancel came in the middle of the file: \(atCancel)")
        #expect(done == atCancel, "it stopped at the cancel, not at the end: not one more chunk was written (\(done) of 6000000)")
        #expect(!FileManager.default.fileExists(atPath: box.url("copy.bin").path), "copyfile removes the partial file itself")
        #expect(try box.text("big.bin").count == 6_000_000, "the original is untouched")
    }

    @Test func aCancelBeforeTheStartCopiesNothing() throws {
        let box = try Sandbox()
        try box.file("a.txt", "a")
        let tracker = TransferTracker()
        tracker.cancel()
        #expect(throws: TransferCancelled.self) { try CopyEngine.copy(from: box.url("a.txt"), to: box.url("b.txt"), tracker: tracker) }
        #expect(!FileManager.default.fileExists(atPath: box.url("b.txt").path))
    }

    @Test func aPasteCancelledInTheMiddleOfAnItemRemovesThatItemOnly() throws {
        let box = try Sandbox()
        try box.file("A/first.txt", "first")
        try box.file("A/big.bin", String(repeating: "x", count: 4_000_000))
        try box.file("A/never.txt", "never")
        try box.folder("B")
        try box.file("B/already.txt", "was here before")
        let tracker = Self.trackerThatCancels(inside: "big.bin")
        let r = ops.paste([box.url("A/first.txt"), box.url("A/big.bin"), box.url("A/never.txt")], into: box.url("B"), mode: .copy, transfer: tracker)

        #expect(r.cancelled)
        let done = tracker.snapshot().bytesDone
        #expect(done >= 300_000 && done < 4_000_000, "the cancel came in the middle of big.bin: \(done)")
        #expect(r.failures.isEmpty, "a cancel is not a failure: \(r.failures)")
        #expect(r.copied == [JournalItem(from: box.url("A/first.txt"), to: box.url("B/first.txt"))], "what finished stays, and is journaled")
        #expect(try box.names("B") == ["already.txt", "first.txt"], "no half big.bin, no working folder, nothing of never.txt, and what was there stays")
        #expect(try box.text("B/already.txt") == "was here before")
        #expect(try box.names("A") == ["big.bin", "first.txt", "never.txt"], "the originals are untouched")
    }

    @Test func aMoveAcrossDisksCancelledKeepsTheOriginalOfTheCutShortItem() throws {
        let box = try Sandbox()
        try box.file("A/done.txt", "done")
        try box.file("A/big.bin", String(repeating: "x", count: 4_000_000))
        try box.folder("B")
        var crossDisk = ops
        crossDisk.moveWithoutReplacing = { source, target in
            if source.deletingLastPathComponent().lastPathComponent.hasPrefix(".se-copy-") {
                try FileSystem.moveWithoutReplacing(source, to: target)
            } else {
                throw FileSystem.posixError(EXDEV)
            }
        }
        let tracker = Self.trackerThatCancels(inside: "big.bin")
        let r = crossDisk.paste([box.url("A/done.txt"), box.url("A/big.bin")], into: box.url("B"), mode: .move, transfer: tracker)

        #expect(r.cancelled && r.failures.isEmpty)
        #expect(r.moved == [JournalItem(from: box.url("A/done.txt"), to: box.url("B/done.txt"))], "the finished item was moved for good")
        #expect(!FileManager.default.fileExists(atPath: box.url("A/done.txt").path))
        #expect(try box.names("A") == ["big.bin"], "the original of the cut-short item is still there, whole")
        #expect(try box.text("A/big.bin").count == 4_000_000)
        #expect(try box.names("B") == ["done.txt"], "nothing half-written, no working folder")
    }

    @Test func aDuplicateCancelledKeepsTheFinishedOnesAndRemovesTheRest() throws {
        let box = try Sandbox()
        try box.file("one.txt", "1")
        try box.file("two.bin", String(repeating: "x", count: 4_000_000))
        let tracker = Self.trackerThatCancels(inside: "two.bin")
        let r = ops.duplicate([box.url("one.txt"), box.url("two.bin")], transfer: tracker)
        #expect(r.cancelled && r.failures.isEmpty)
        #expect(r.items == [JournalItem(from: box.url("one.txt"), to: box.url("one copy.txt"))])
        #expect(try box.names() == ["one copy.txt", "one.txt", "two.bin"])
    }

    @Test func aCancelThatComesAfterTheLastItemChangesNothing() throws {
        let box = try Sandbox()
        try box.file("a.txt", "a")
        try box.folder("B")
        let tracker = TransferTracker()
        let r = ops.paste([box.url("a.txt")], into: box.url("B"), mode: .copy, transfer: tracker)
        tracker.cancel()
        #expect(!r.cancelled && r.copied.count == 1)
    }

    @Test func aPasteThatIsCancelledBeforeItStartsDoesNotEvenMakeAWorkingFolder() throws {
        let box = try Sandbox()
        try box.file("a.txt", "a")
        try box.folder("B")
        let tracker = TransferTracker()
        tracker.cancel()
        let r = ops.paste([box.url("a.txt")], into: box.url("B"), mode: .copy, transfer: tracker)
        #expect(r.cancelled && r.copied.isEmpty && r.failures.isEmpty)
        #expect(try box.names("B").isEmpty)
    }

    @Test func aTransferThatIsNotWatchedStillWorksLikeBefore() throws {
        let box = try Sandbox()
        try box.file("a.txt", "a")
        try box.folder("B")
        let r = ops.paste([box.url("a.txt")], into: box.url("B"), mode: .copy)
        #expect(r.copied.count == 1 && !r.cancelled)
    }

    // MARK: the folder that is read-only while it is filled

    @Test func aReadOnlyFolderInsideAFolderIsCopiedWholeAndStaysReadOnly() throws {
        let box = try Sandbox()
        try box.file("Proj/Locked/in.txt", "in")
        try box.file("Proj/Locked/deeper/x.txt", "x")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: box.url("Proj/Locked/deeper").path)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: box.url("Proj/Locked").path)
        defer { _ = try? Sandbox.run("/bin/chmod", ["-R", "u+rwx", box.root.path]) }
        try box.folder("B")
        let r = ops.paste([box.url("Proj")], into: box.url("B"), mode: .copy, transfer: TransferTracker())
        #expect(r.failures.isEmpty, "\(r.failures)")
        #expect(try box.text("B/Proj/Locked/deeper/x.txt") == "x")
        let mode = try FileManager.default.attributesOfItem(atPath: box.url("B/Proj/Locked").path)[.posixPermissions] as? Int
        #expect(mode == 0o555, "the folder is read-only again once it is full")
    }

    // MARK: the creation date

    /// `copyfile` keeps the creation date only when it clones. A copy that is really written — another disk, and so every move there —
    /// came out "created" at its modification date (a throttled copy is such a copy: it never clones).
    @Test func aCopyThatIsNotACloneKeepsTheCreationDateOfEveryFileAndFolder() throws {
        let box = try Sandbox()
        try box.file("Proj/sub/a.txt", String(repeating: "a", count: 300_000))
        try box.file("Proj/sub/locked.txt", "locked")
        try box.file("single.txt", "single")
        let created = Date(timeIntervalSince1970: 1_000_000_000)
        let modified = Date(timeIntervalSince1970: 1_200_000_000)
        for rel in ["Proj/sub/a.txt", "Proj/sub/locked.txt", "Proj/sub", "Proj", "single.txt"] {
            try FileManager.default.setAttributes([.creationDate: created, .modificationDate: modified], ofItemAtPath: box.url(rel).path)
        }
        #expect(lchflags(box.url("Proj/sub/locked.txt").path, UInt32(UF_IMMUTABLE)) == 0)
        defer {
            lchflags(box.url("Proj/sub/locked.txt").path, 0)
            lchflags(box.url("B/Proj/sub/locked.txt").path, 0)
        }
        try box.folder("B")

        let r = ops.paste([box.url("Proj"), box.url("single.txt")], into: box.url("B"), mode: .copy, transfer: TransferTracker(throttleMilliseconds: 1))
        #expect(r.failures.isEmpty && r.copied.count == 2, "\(r.failures)")
        for rel in ["Proj/sub/a.txt", "Proj/sub/locked.txt", "Proj/sub", "Proj", "single.txt"] {
            let attrs = try FileManager.default.attributesOfItem(atPath: box.url("B/" + rel).path)
            #expect(attrs[.creationDate] as? Date == created, "\(rel) was created \(String(describing: attrs[.creationDate]))")
            #expect(attrs[.modificationDate] as? Date == modified, "\(rel) was modified \(String(describing: attrs[.modificationDate]))")
        }
        var info = stat()
        #expect(lstat(box.url("B/Proj/sub/locked.txt").path, &info) == 0 && (info.st_flags & UInt32(UF_IMMUTABLE)) != 0, "the locked file is locked again")
    }
}

@Suite("Transfers — the tracker")
struct TransferTrackerTests {
    @Test func countersAddUpAndNeverGoBelowZero() {
        let tracker = TransferTracker()
        tracker.add(bytes: 100)
        tracker.add(bytes: 50)
        tracker.fileFinished()
        tracker.setCurrent("a.txt")
        tracker.setTotals(bytes: 1000, files: 3)
        let s = tracker.snapshot()
        #expect(s.bytesDone == 150 && s.filesDone == 1 && s.currentName == "a.txt" && s.bytesTotal == 1000 && s.filesTotal == 3)
        tracker.add(bytes: -500)
        #expect(tracker.snapshot().bytesDone == 0)
    }

    @Test func aCancelRunsItsHandlersOnceAndALateHandlerAtOnce() {
        let tracker = TransferTracker()
        let calls = Synchronization.Mutex(0)
        tracker.onCancel { calls.withLock { $0 += 1 } }
        let removed = tracker.onCancel { calls.withLock { $0 += 100 } }
        tracker.removeCancelHandler(removed)
        #expect(!tracker.isCancelled)
        tracker.cancel()
        tracker.cancel()
        #expect(tracker.isCancelled && calls.withLock { $0 } == 1)
        tracker.onCancel { calls.withLock { $0 += 10 } }
        #expect(calls.withLock { $0 } == 11, "a handler added after the cancel runs at once")
        #expect(throws: TransferCancelled.self) { try tracker.throwIfCancelled() }
    }

    @Test func theThrottleIsOnlyHonouredWithE2E() {
        let real = URL(fileURLWithPath: "/tmp")
        #expect(AppEnvironment(env: ["SE_E2E": "1", "SE_COPY_THROTTLE_MS": "40"], realHome: real).copyThrottleMilliseconds == 40)
        #expect(AppEnvironment(env: ["SE_COPY_THROTTLE_MS": "40"], realHome: real).copyThrottleMilliseconds == 0, "a stray variable cannot slow a real run")
        #expect(AppEnvironment(env: ["SE_E2E": "1", "SE_COPY_THROTTLE_MS": "-3"], realHome: real).copyThrottleMilliseconds == 0)
        #expect(AppEnvironment(env: ["SE_E2E": "1", "SE_COPY_THROTTLE_MS": "slow"], realHome: real).copyThrottleMilliseconds == 0)
        #expect(AppEnvironment(env: ["SE_E2E": "1"], realHome: real).copyThrottleMilliseconds == 0)
    }
}
