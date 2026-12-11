import Foundation
import Synchronization
import Testing

@testable import SuperExplorerCore

@Suite("Transfers — who runs side by side and who takes turns")
struct TransferLanesTests {
    // MARK: what overlaps

    @Test func overlapIsTheSameInsideOrAroundNeverJustASharedPrefix() {
        #expect(TransferLanes.overlap(["/a/b"], ["/a/b"]))
        #expect(TransferLanes.overlap(["/a/b"], ["/a/b/c"]), "inside")
        #expect(TransferLanes.overlap(["/a/b/c"], ["/a/b"]), "around")
        #expect(!TransferLanes.overlap(["/a/b"], ["/a/bc"]), "a longer NAME is not inside")
        #expect(!TransferLanes.overlap(["/a/b"], ["/x/y"]))
        #expect(TransferLanes.overlap(["/x", "/a/b"], ["/q", "/a/b/c"]), "any path of the one against any of the other")
        #expect(TransferLanes.overlap(["/"], ["/anything"]))
    }

    @Test func pathsAreComparedResolvedInOneUnicodeFormAndWithoutCase() throws {
        let box = try Sandbox()
        try box.folder("Real/Inner")
        try FileManager.default.createSymbolicLink(atPath: box.url("Link").path, withDestinationPath: box.url("Real").path)
        let viaLink = TransferLanes.keys(sources: [box.url("Link/Inner/a.txt")], destination: box.url("Elsewhere"))
        let direct = TransferLanes.keys(sources: [box.url("Real/Inner/b.txt")], destination: box.url("Elsewhere2"))
        #expect(TransferLanes.overlap(viaLink, [TransferLanes.fold(box.url("Real").realPath)]), "a link and what it points at are the same place")
        #expect(!direct.isEmpty)
        #expect(TransferLanes.fold("/Users/ÄÖ") == TransferLanes.fold("/users/A\u{308}O\u{308}"), "case and Unicode form do not tell two names apart")
    }

    @Test func aHugeSelectionInOneFolderIsRepresentedByTheFolder() throws {
        let box = try Sandbox()
        let many = (0..<40).map { box.url("Src/f\($0).txt") }
        let keys = TransferLanes.keys(sources: many, destination: box.url("Dst"))
        #expect(keys.count == 2, "the destination and the one source folder: \(keys)")
        #expect(TransferLanes.overlap(keys, TransferLanes.keys(sources: [box.url("Src/other.txt")], destination: box.url("Else"))))
    }

    // MARK: turns

    /// Resolves once `ready` returned.
    private func watch(_ lanes: TransferLanes, _ ticket: TransferLanes.Ticket, cancel: TransferTracker? = nil) -> Flag {
        let flag = Flag()
        Task {
            await lanes.ready(ticket, cancel: cancel)
            flag.set()
        }
        return flag
    }

    @Test func transfersThatShareNoFolderRunSideBySide() async {
        let lanes = TransferLanes()
        let a = lanes.enter(keys: ["/disk1/a", "/disk1/dst"])
        let b = lanes.enter(keys: ["/disk2/b", "/disk2/dst"])
        #expect(!a.isWaiting && !b.isWaiting)
        await lanes.ready(a)
        await lanes.ready(b)  // returns at once: nobody is ahead
        lanes.release(a)
        lanes.release(b)
        #expect(lanes.count == 0)
    }

    @Test func aTransferIntoTheSameFolderWaitsForTheEarlierOneAndGoesWhenItIsReleased() async throws {
        let lanes = TransferLanes()
        let first = lanes.enter(keys: ["/work/a.txt", "/work/dst"])
        let second = lanes.enter(keys: ["/work/b.txt", "/work/dst"])
        #expect(!first.isWaiting && second.isWaiting)
        let went = watch(lanes, second)
        try await Task.sleep(for: .milliseconds(80))
        #expect(!went.isSet, "it waits while the first one is still busy")
        lanes.release(first)
        try await waitFor { went.isSet }
        #expect(went.isSet)
        lanes.release(second)
    }

    @Test func aAIntoBAndBIntoATakeTurnsInsteadOfCopyingEachOther() {
        let lanes = TransferLanes()
        let aIntoB = lanes.enter(keys: ["/x/A", "/x/B"])  // reads A, writes B
        let bIntoA = lanes.enter(keys: ["/x/B", "/x/A"])
        #expect(!aIntoB.isWaiting && bIntoA.isWaiting)
    }

    @Test func theOrderIsTheOrderOfTheCallsAThirdWaitsForBoth() async throws {
        let lanes = TransferLanes()
        let one = lanes.enter(keys: ["/d"])
        let two = lanes.enter(keys: ["/d"])
        let three = lanes.enter(keys: ["/d"])
        let twoWent = watch(lanes, two)
        let threeWent = watch(lanes, three)
        lanes.release(one)
        try await waitFor { twoWent.isSet }
        try await Task.sleep(for: .milliseconds(60))
        #expect(twoWent.isSet && !threeWent.isSet, "the third is behind the second, not only behind the first")
        lanes.release(two)
        try await waitFor { threeWent.isSet }
        lanes.release(three)
    }

    @Test func aCancelEndsTheWaitButTheTransferKeepsItsPlaceUntilItLeaves() async throws {
        let lanes = TransferLanes()
        let first = lanes.enter(keys: ["/d"])
        let second = lanes.enter(keys: ["/d"])
        let third = lanes.enter(keys: ["/d"])
        let tracker = TransferTracker()
        let secondWent = watch(lanes, second, cancel: tracker)
        let thirdWent = watch(lanes, third)
        try await Task.sleep(for: .milliseconds(40))
        tracker.cancel()
        try await waitFor { secondWent.isSet }
        try await Task.sleep(for: .milliseconds(60))
        #expect(secondWent.isSet, "it stopped waiting although the first one is still busy")
        #expect(!thirdWent.isSet, "…and the third still waits: the second has not left yet")
        lanes.release(second)
        lanes.release(first)
        try await waitFor { thirdWent.isSet }
        lanes.release(third)
    }

    @Test func aCancelThatCameBeforeTheWaitStartsDoesNotWaitAtAll() async {
        let lanes = TransferLanes()
        let first = lanes.enter(keys: ["/d"])
        let second = lanes.enter(keys: ["/d"])
        let tracker = TransferTracker()
        tracker.cancel()
        await lanes.ready(second, cancel: tracker)
        lanes.release(second)
        lanes.release(first)
    }

    @Test func arrivalsKeepTheOrderOfTheCallsAlthoughTheirPathsAreWorkedOutLater() async throws {
        let box = try Sandbox()
        try box.folder("Dst")
        let lanes = TransferLanes()
        let arrivals = (0..<6).map { lanes.arrive(sources: [box.url("Src/f\($0).txt")], destination: box.url("Dst")) }
        var tickets: [TransferLanes.Ticket] = []
        for arrival in arrivals { tickets.append(await arrival.ticket()) }
        #expect(tickets.map(\.id) == tickets.map(\.id).sorted(), "ids follow the order of the calls")
        #expect(tickets.first?.isWaiting == false)
        #expect(tickets.dropFirst().allSatisfy { $0.isWaiting }, "every later one shares the destination folder with the first")
        tickets.forEach(lanes.release)
        #expect(lanes.count == 0)
    }

    @Test func releasingATicketTwiceIsHarmless() {
        let lanes = TransferLanes()
        let a = lanes.enter(keys: ["/d"])
        let b = lanes.enter(keys: ["/d"])
        lanes.release(a)
        lanes.release(a)
        lanes.release(b)
        #expect(lanes.count == 0)
    }
}

/// A flag a task sets and a test polls.
private final class Flag: Sendable {
    private let value = Synchronization.Mutex(false)
    func set() { value.withLock { $0 = true } }
    var isSet: Bool { value.withLock { $0 } }
}

/// Poll until `condition` (never a fixed sleep), up to two seconds.
private func waitFor(_ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(2)
    while !condition() {
        if Date() > deadline { Issue.record("timed out waiting"); return }
        try await Task.sleep(for: .milliseconds(10))
    }
}
