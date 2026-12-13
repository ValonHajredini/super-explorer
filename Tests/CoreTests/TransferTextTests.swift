import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Transfers — the words and the numbers of a row")
struct TransferTextTests {
    typealias Snapshot = TransferTracker.Snapshot

    @Test func theTitleNamesTheVerbTheItemsAndTheDestination() {
        #expect(TransferText.title(kind: .copy, items: 3, destinationName: "Downloads") == "Copying 3 items to “Downloads”")
        #expect(TransferText.title(kind: .move, items: 1, destinationName: "Documents") == "Moving 1 item to “Documents”")
        #expect(TransferText.title(kind: .duplicate, items: 2, destinationName: "ignored") == "Duplicating 2 items")
        #expect(TransferText.title(kind: .extract, items: 1, destinationName: "Downloads") == "Extracting 1 item to “Downloads”")
    }

    @Test func theFractionIsKnownOnlyWhenTheTotalIsAndHonest() {
        #expect(TransferText.fraction(Snapshot(bytesDone: 50, bytesTotal: 200)) == 0.25)
        #expect(TransferText.fraction(Snapshot(bytesDone: 50, bytesTotal: nil)) == nil, "the pre-walk has no total: indeterminate")
        #expect(TransferText.fraction(Snapshot(bytesDone: 300, bytesTotal: 200)) == nil, "more written than counted: no honest percentage")
        // a tree of empty files has no bytes to go by: its files are the measure
        #expect(TransferText.fraction(Snapshot(bytesDone: 0, bytesTotal: 0, filesDone: 1, filesTotal: 4)) == 0.25)
        #expect(TransferText.fraction(Snapshot(bytesDone: 0, bytesTotal: 0, filesDone: 0, filesTotal: nil)) == nil)
    }

    @Test func theTimeLeftIsRoundedTheWayPeopleSayIt() {
        #expect(TransferText.timeLeft(seconds: 4) == "a few seconds left")
        #expect(TransferText.timeLeft(seconds: 33) == "about 35 sec left")
        #expect(TransferText.timeLeft(seconds: 119) == "about 2 min left")
        #expect(TransferText.timeLeft(seconds: 7200) == "about 2 hr left")
    }

    @Test func theLineUnderTheBarSaysWhatIsDoneWhatIsToDoAndWhenItEnds() {
        let size = { (n: Double) in TransferText.size(Int64(n * 1_000_000_000)) }
        let running = Snapshot(bytesDone: Int64(1.2 * 1e9), bytesTotal: Int64(4.8 * 1e9))
        #expect(TransferText.progressLine(running, kind: .copy, timeLeft: "about 2 min left") == "\(size(1.2)) of \(size(4.8)) — about 2 min left")
        #expect(TransferText.progressLine(running, kind: .copy, timeLeft: nil) == "\(size(1.2)) of \(size(4.8))")
        #expect(TransferText.progressLine(Snapshot(), kind: .copy, timeLeft: nil) == "Preparing…")
        #expect(TransferText.progressLine(Snapshot(bytesDone: 3_000_000), kind: .copy, timeLeft: nil).hasSuffix("copied"))
        #expect(TransferText.progressLine(Snapshot(bytesDone: 3_000_000), kind: .move, timeLeft: nil).hasSuffix("moved"))
        #expect(TransferText.progressLine(Snapshot(isWaiting: true), kind: .copy, timeLeft: nil) == "Waiting for another transfer to finish…")
    }

    @Test func zeroIsZeroKilobytesNotZeroBytes() {
        #expect(TransferText.size(0) == "Zero KB" || TransferText.size(0) == "0 KB")
        #expect(TransferText.size(1_200_000_000).contains("GB"))
    }

    @Test func theRateIsSmoothedAndNeedsTwoLooks() {
        var rate = TransferRate()
        rate.add(bytes: 0, at: 0)
        #expect(rate.secondsLeft(remaining: 1000) == nil, "one look says nothing")
        rate.add(bytes: 100_000_000, at: 1)  // 100 MB/s
        #expect(abs(rate.bytesPerSecond - 100_000_000) < 1)
        // a sudden stall pulls the estimate down gradually, not at once
        rate.add(bytes: 100_000_000, at: 2)
        #expect(rate.bytesPerSecond > 0 && rate.bytesPerSecond < 100_000_000)
        let slower = rate.bytesPerSecond
        rate.add(bytes: 100_000_000, at: 6)
        #expect(rate.bytesPerSecond < slower)
        #expect(rate.secondsLeft(remaining: 0) == nil)
        #expect((rate.secondsLeft(remaining: 1_000_000_000) ?? 0) > 10)
    }
}
