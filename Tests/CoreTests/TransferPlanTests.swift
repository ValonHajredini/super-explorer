import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Transfers — what a cancelled move leaves to do")
struct TransferPlanTests {
    private func url(_ name: String) -> URL { URL(fileURLWithPath: "/work/\(name)") }

    @Test func theItemsNeitherMovedNorSkippedNorFailedStayCut() {
        var result = PasteResult()
        result.moved = [JournalItem(from: url("a"), to: url("dst/a"))]
        result.skipped = [url("b")]
        result.failures = [FileOpFailure(url: url("c"), reason: .notFound)]
        result.cancelled = true
        let left = TransferPlan.unfinishedSources([url("a"), url("b"), url("c"), url("d"), url("e")], after: result)
        #expect(left == [url("d"), url("e")])
    }

    @Test func anItemCopiedButNotYetDeletedIsDoneToo() {
        // a cross-disk move that copied `a` and was cancelled before it got to `b`
        var result = PasteResult()
        result.copied = [JournalItem(from: url("a"), to: url("dst/a"))]
        result.cancelled = true
        #expect(TransferPlan.unfinishedSources([url("a"), url("b")], after: result) == [url("b")])
    }

    @Test func nothingFinishedLeavesEverythingAndDuplicatesCountOnce() {
        var result = PasteResult()
        result.cancelled = true
        #expect(TransferPlan.unfinishedSources([url("a"), url("b"), url("a")], after: result) == [url("a"), url("b")])
    }

    @Test func everythingAccountedForLeavesNothing() {
        var result = PasteResult()
        result.moved = [JournalItem(from: url("a"), to: url("dst/a"))]
        #expect(TransferPlan.unfinishedSources([url("a")], after: result).isEmpty)
    }
}
