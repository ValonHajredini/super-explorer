import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Drop Stack rules (DS1)")
struct DropStackTests {
    @Test func collectingKeepsOrderAndSkipsDuplicatesAndNonPaths() {
        var stack = DropStack()
        let first = stack.add(["/a/one.txt", "/b/two.txt", "/a/one.txt", "relative/x", "/"])
        #expect(first.added == ["/a/one.txt", "/b/two.txt"])
        #expect(stack.paths == ["/a/one.txt", "/b/two.txt"])
        // the same file spelled with a trailing slash or dots is the same item
        let r1 = stack.add(["/a/./one.txt", "/b/x/../two.txt/"])
        #expect(r1.added.isEmpty)
        let r2 = stack.add(["/c/three.txt"])
        #expect(r2.added == ["/c/three.txt"])
        #expect(stack.count == 3)
    }

    @Test func decomposedAndPrecomposedSpellingsAreOneItem() {
        var stack = DropStack(["/p/Caf\u{E9}.txt"])
        let r3 = stack.add(["/p/Caf\u{65}\u{301}.txt"])
        #expect(r3.added.isEmpty)
        #expect(stack.contains("/p/Caf\u{65}\u{301}.txt"))
        let r4 = stack.remove("/p/Caf\u{65}\u{301}.txt")
        #expect(r4)
        #expect(stack.isEmpty)
    }

    @Test func removeAndClearSayWhetherTheyChangedAnything() {
        var stack = DropStack(["/a/1", "/a/2", "/b/3"])
        let r5 = stack.remove("/a/2")
        #expect(r5)
        let r6 = stack.remove("/a/2")
        #expect(!r6)
        #expect(stack.paths == ["/a/1", "/b/3"])
        let r7 = stack.clear()
        #expect(r7)
        let r8 = stack.clear()
        #expect(!r8)
        #expect(stack.isEmpty)
        // a removed item can be collected again
        let r9 = stack.add(["/a/2"])
        #expect(r9.added == ["/a/2"])
    }

    @Test func aStackHoldsAtMostMaxItemsAndCountsWhatDidNotFit() {
        var stack = DropStack()
        let candidates = (0..<(DropStack.maxItems + 5)).map { "/big/\($0)" }
        let result = stack.add(candidates)
        #expect(stack.count == DropStack.maxItems)
        #expect(result.leftOut == 5)
        #expect(result.added.count == DropStack.maxItems)
    }

    @Test func itemsFollowRenamesAndMovesInnermostWins() {
        var stack = DropStack(["/a/Docs/x.txt", "/a/Docs/sub/y.txt", "/a/Docs2/z.txt", "/b/w.txt"])
        // /a/Docs is renamed; a name that merely starts the same (Docs2) is not inside it
        let r10 = stack.rebase([("/a/Docs", "/a/Papers")])
        #expect(r10)
        #expect(stack.paths == ["/a/Papers/x.txt", "/a/Papers/sub/y.txt", "/a/Docs2/z.txt", "/b/w.txt"])
        // one move applies, never a chain: Papers → Archive and Archive → Old made together move an item once
        #expect(DropStackMoves.rebase("/a/Papers/x.txt", [("/a/Papers", "/a/Archive"), ("/a/Archive", "/a/Old")]) == "/a/Archive/x.txt")
        // the innermost move that contains the path wins
        #expect(
            DropStackMoves.rebase("/a/Papers/sub/y.txt", [("/a/Papers", "/q/P"), ("/a/Papers/sub", "/r/S")]) == "/r/S/y.txt")
        let r11 = stack.rebase([("/nowhere", "/elsewhere")])
        #expect(!r11)
        let r12 = stack.rebase([])
        #expect(!r12)
    }

    @Test func rebaseFoldsTwoItemsThatLandInOnePlaceIntoOne() {
        var stack = DropStack(["/a/x.txt", "/b/x.txt"])
        let r13 = stack.rebase([("/a/x.txt", "/c/x.txt"), ("/b/x.txt", "/c/x.txt")])
        #expect(r13)
        #expect(stack.paths == ["/c/x.txt"])
    }

    @Test func forgettingTrashedItemsTakesWhatIsInsideThemToo() {
        var stack = DropStack(["/a/Docs", "/a/Docs/x.txt", "/a/Docs2/y.txt", "/b/z.txt"])
        let r14 = stack.forget(subtreesOf: ["/a/Docs"])
        #expect(r14)
        #expect(stack.paths == ["/a/Docs2/y.txt", "/b/z.txt"])
        let r15 = stack.forget(subtreesOf: ["/nope"])
        #expect(!r15)
    }

    @Test func theFileIsReadLeniently() throws {
        let json = #"""
            {"version": 7, "items": [{"path": "/a/ok.txt"}, {"nope": 1}, {"path": "/a/ok.txt/"}, {"path": "rel"}, {"path": "/b/two.txt"}],
             "keepAfterMove": true, "future": {"x": 1}}
            """#
        let file = try JSONDecoder().decode(DropStackFile.self, from: Data(json.utf8))
        #expect(file.keepAfterMove)
        #expect(file.expanded)  // a missing flag takes its default
        let stack = DropStack(restoring: file)
        #expect(stack.paths == ["/a/ok.txt", "/b/two.txt"])
        // garbage in the file costs the stack nothing worse than the garbage
        let broken = try JSONDecoder().decode(DropStackFile.self, from: Data(#"{"items": "oops", "keepAfterMove": 3}"#.utf8))
        #expect(broken.items.isEmpty)
        #expect(!broken.keepAfterMove)
    }

    @Test func theFileRoundTrips() throws {
        var file = DropStack(["/a/1", "/b/2"]).file
        file.keepAfterMove = true
        file.expanded = false
        let back = try JSONDecoder().decode(DropStackFile.self, from: JSONEncoder().encode(file))
        #expect(back == file)
    }

    @Test func theSummaryCountsFoldersAndFilesBytes() {
        let paths = ["/a/x.txt", "/a/y.txt", "/b/z.png", "/c/Folder"]
        let facts: [String: DropStackFacts] = [
            "/a/x.txt": DropStackFacts(isDirectoryOnDisk: false, size: 1000),
            "/a/y.txt": DropStackFacts(isDirectoryOnDisk: false, size: 2000),
            "/b/z.png": DropStackFacts(isDirectoryOnDisk: false, size: nil),
            "/c/Folder": DropStackFacts(isDirectoryOnDisk: true, size: nil),
        ]
        let summary = DropStackSummary(paths: paths, facts: facts)
        #expect(summary.count == 4)
        #expect(summary.folders == 3)
        #expect(summary.bytes == 3000)
        #expect(summary.hasFolders)
        #expect(summary.text.hasPrefix("4 items from 3 folders · "))
        #expect(summary.note != nil)
        let plain = DropStackSummary(paths: ["/a/x.txt"], facts: [:])
        #expect(plain.text == "1 item from 1 folder")  // no sizes known: no size in the line
        #expect(plain.note == nil)
    }

    @Test func sourceFolderNameIsTheParentsName() {
        #expect(DropStack.sourceFolderName(of: "/Users/me/Documents/a.txt") == "Documents")
        #expect(DropStack.sourceFolderName(of: "/a.txt") == "/")
    }

    @Test func watchedFoldersAreTheParentsOnceInOrderAndCapped() {
        let stack = DropStack(["/a/1", "/b/2", "/a/3", "/c/4", "/d/5"])
        #expect(stack.watchedFolders(limit: 10) == ["/a", "/b", "/c", "/d"])
        #expect(stack.watchedFolders(limit: 2) == ["/a", "/b"])
    }

    @Test func aMissingItemOnAMountedDiskIsGoneButOnAnEjectedOneIsOnlyAway() {
        #expect(DropStackCheck.status(errorNumber: nil, volumeMounted: true) == .present)
        #expect(DropStackCheck.status(errorNumber: ENOENT, volumeMounted: true) == .missing)
        #expect(DropStackCheck.status(errorNumber: ENOTDIR, volumeMounted: true) == .missing)
        #expect(DropStackCheck.status(errorNumber: ENOENT, volumeMounted: false) == .offline)
        // an item we are not allowed to look at is never dropped on a guess
        #expect(DropStackCheck.status(errorNumber: EACCES, volumeMounted: true) == .present)
        #expect(DropStackCheck.status(errorNumber: EIO, volumeMounted: false) == .present)
    }

    @Test func volumeRootIsOnlyForExternalDisks() {
        #expect(DropStackCheck.volumeRoot(of: "/Volumes/USB/a/b.txt") == "/Volumes/USB")
        #expect(DropStackCheck.volumeRoot(of: "/Volumes/USB") == "/Volumes/USB")
        #expect(DropStackCheck.volumeRoot(of: "/Volumes") == nil)
        #expect(DropStackCheck.volumeRoot(of: "/Users/me/a.txt") == nil)
    }
}

@Suite("Drop Stack transfer outcome (DS1)")
struct DropStackOutcomeTests {
    private func url(_ path: String) -> URL { URL(fileURLWithPath: path) }

    private func moved(_ pairs: [(String, String)]) -> [JournalItem] { pairs.map { JournalItem(from: url($0.0), to: url($0.1)) } }

    @Test func rootsLeaveOutWhatIsInsideAnotherItem() {
        #expect(DropStackOutcome.roots(of: ["/a/Dir", "/a/Dir/x.txt", "/a/Other", "/a/Directory/y"]) == ["/a/Dir", "/a/Other", "/a/Directory/y"])
        #expect(DropStackOutcome.roots(of: ["/a/Dir/x.txt", "/a/Dir"]) == ["/a/Dir"])
    }

    @Test func aMoveThatWorkedEmptiesTheStackUnlessKept() {
        let stack = ["/a/1.txt", "/b/2.txt"]
        var result = PasteResult()
        result.moved = moved([("/a/1.txt", "/dest/1.txt"), ("/b/2.txt", "/dest/2.txt")])
        let outcome = DropStackOutcome(stack: stack, result: result)
        #expect(outcome.arrivedCount == 2)
        #expect(outcome.remaining(mode: .move, keep: false).isEmpty)
        #expect(outcome.remaining(mode: .move, keep: true) == ["/dest/1.txt", "/dest/2.txt"])
        // a copy never changes the stack
        #expect(outcome.remaining(mode: .copy, keep: false) == stack)
        #expect(outcome.remaining(mode: .copy, keep: true) == stack)
    }

    @Test func nameClashesAreReadFromTheResultNotGuessed() {
        // the file operation named the arrival "1 2.txt": that is where the kept item must point
        var result = PasteResult()
        result.moved = moved([("/a/1.txt", "/dest/1 2.txt")])
        let outcome = DropStackOutcome(stack: ["/a/1.txt"], result: result)
        #expect(outcome.remaining(mode: .move, keep: true) == ["/dest/1 2.txt"])
        #expect(outcome.arrival(of: "/a/1.txt") == "/dest/1 2.txt")
    }

    @Test func failedItemsStayWhereTheyAreWithTheirReason() {
        let stack = ["/a/ok.txt", "/a/locked.txt", "/a/never.txt"]
        var result = PasteResult()
        result.moved = moved([("/a/ok.txt", "/dest/ok.txt")])
        result.failures = [FileOpFailure(url: url("/a/locked.txt"), reason: .permissionDenied)]
        let outcome = DropStackOutcome(stack: stack, result: result)
        #expect(outcome.failedCount == 1)
        #expect(outcome.remaining(mode: .move, keep: false) == ["/a/locked.txt", "/a/never.txt"])
        #expect(outcome.remaining(mode: .move, keep: true) == ["/dest/ok.txt", "/a/locked.txt", "/a/never.txt"])
        #expect(outcome.failures.map(\.path) == ["/a/locked.txt"])
        #expect(outcome.failures.first?.sentence == FileOpFailure.Reason.permissionDenied.sentence)
    }

    @Test func aMoveAcrossDisksThatCouldNotRemoveTheOriginalStaysAsItWas() {
        var result = PasteResult()
        result.copied = moved([("/a/big.mov", "/ext/big.mov")])
        result.failures = [FileOpFailure(url: url("/a/big.mov"), reason: .originalKept("it is in use"))]
        let outcome = DropStackOutcome(stack: ["/a/big.mov"], result: result)
        #expect(outcome.arrivedCount == 0)
        #expect(outcome.failedCount == 1)
        #expect(outcome.remaining(mode: .move, keep: false) == ["/a/big.mov"])
        #expect(outcome.remaining(mode: .move, keep: true) == ["/a/big.mov"])
    }

    @Test func anItemAlreadyInTheDestinationLeavesTheStackWithoutBeingAnError() {
        var result = PasteResult()
        result.skipped = [url("/dest/here.txt")]
        let outcome = DropStackOutcome(stack: ["/dest/here.txt"], result: result)
        #expect(outcome.alreadyCount == 1)
        #expect(outcome.failedCount == 0)
        #expect(outcome.remaining(mode: .move, keep: false).isEmpty)
        #expect(outcome.remaining(mode: .move, keep: true) == ["/dest/here.txt"])
        #expect(outcome.message(mode: .move, destination: "dest") == "“here.txt” is already in dest.")
    }

    @Test func anItemInsideAMovedFolderTravelsWithIt() {
        let stack = ["/a/Dir", "/a/Dir/x.txt", "/b/y.txt"]
        var result = PasteResult()
        // only the roots went to the file operation
        result.moved = moved([("/a/Dir", "/dest/Dir"), ("/b/y.txt", "/dest/y.txt")])
        let outcome = DropStackOutcome(stack: stack, result: result)
        #expect(outcome.arrivedCount == 3)
        #expect(outcome.remaining(mode: .move, keep: true) == ["/dest/Dir", "/dest/Dir/x.txt", "/dest/y.txt"])
        #expect(outcome.remaining(mode: .move, keep: false).isEmpty)
        // when the folder failed its child stays too
        var bad = PasteResult()
        bad.failures = [FileOpFailure(url: url("/a/Dir"), reason: .diskFull)]
        let failed = DropStackOutcome(stack: ["/a/Dir", "/a/Dir/x.txt"], result: bad)
        #expect(failed.remaining(mode: .move, keep: false) == ["/a/Dir", "/a/Dir/x.txt"])
        #expect(failed.failedCount == 2)
    }

    @Test func itemsTheTransferWasNotHandedStayInTheirPlaceInTheStack() {
        // "/a/away.txt" was left out (its disk is not connected): the whole stack afterwards keeps it, in order
        let whole = ["/a/1.txt", "/a/away.txt", "/b/2.txt"]
        var result = PasteResult()
        result.moved = moved([("/a/1.txt", "/dest/1.txt"), ("/b/2.txt", "/dest/2.txt")])
        let outcome = DropStackOutcome(stack: ["/a/1.txt", "/b/2.txt"], result: result)
        #expect(outcome.updated(stack: whole, mode: .move, keep: false) == ["/a/away.txt"])
        #expect(outcome.updated(stack: whole, mode: .move, keep: true) == ["/dest/1.txt", "/a/away.txt", "/dest/2.txt"])
        #expect(outcome.updated(stack: whole, mode: .copy, keep: false) == whole)
    }

    @Test func theMessageSaysWhatHappenedInPlainWords() {
        var ok = PasteResult()
        ok.moved = moved([("/a/1", "/d/1"), ("/a/2", "/d/2"), ("/a/3", "/d/3"), ("/a/4", "/d/4")])
        #expect(DropStackOutcome(stack: ["/a/1", "/a/2", "/a/3", "/a/4"], result: ok).message(mode: .move, destination: "Documents") == "Moved 4 items to Documents.")
        var one = PasteResult()
        one.copied = moved([("/a/note.txt", "/d/note.txt")])
        #expect(DropStackOutcome(stack: ["/a/note.txt"], result: one).message(mode: .copy, destination: "Documents") == "Copied “note.txt” to Documents.")
        var mixed = PasteResult()
        mixed.copied = moved([("/a/1", "/d/1"), ("/a/2", "/d/2"), ("/a/3", "/d/3")])
        mixed.failures = [FileOpFailure(url: url("/a/4"), reason: .notFound)]
        let text = DropStackOutcome(stack: ["/a/1", "/a/2", "/a/3", "/a/4"], result: mixed).message(mode: .copy, destination: "Documents")
        #expect(text == "Copied 3 items to Documents. 1 item could not be copied.")
        var none = PasteResult()
        none.failures = [FileOpFailure(url: url("/a/1"), reason: .notFound), FileOpFailure(url: url("/a/2"), reason: .notFound)]
        let nothing = DropStackOutcome(stack: ["/a/1", "/a/2"], result: none).message(mode: .move, destination: "Documents")
        #expect(nothing == "Nothing was moved. 2 items could not be moved.")
    }
}
