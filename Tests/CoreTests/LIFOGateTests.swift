import Foundation
import Testing

@testable import SuperExplorerCore

/// Collects the order jobs ran in.
private actor Log {
    var entries: [String] = []
    func add(_ s: String) { entries.append(s) }
}

@Suite("LIFO gate (thumbnail scheduling)")
struct LIFOGateTests {
    @Test func neverRunsMoreThanTheLimit() async throws {
        let gate = LIFOGate(limit: 3)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<40 {
                group.addTask {
                    try? await gate.acquire()
                    try? await Task.sleep(for: .milliseconds(2))
                    await gate.release()
                }
            }
        }
        #expect(await gate.peakRunning == 3)
        let (running, waiting) = (await gate.runningCount, await gate.waitingCount)
        #expect(running == 0 && waiting == 0)
    }

    @Test func theNewestWaiterGoesFirst() async throws {
        let gate = LIFOGate(limit: 1)
        let log = Log()
        try await gate.acquire()  // the only slot is taken
        var tasks: [Task<Void, Never>] = []
        for name in ["first", "second", "third"] {
            tasks.append(
                Task {
                    try? await gate.acquire()
                    await log.add(name)
                    await gate.release()
                })
            // let it queue before the next asks, so the order of asking is the order of the names
            while await gate.waitingCount < tasks.count { try await Task.sleep(for: .milliseconds(1)) }
        }
        await gate.release()
        for t in tasks { await t.value }
        #expect(await log.entries == ["third", "second", "first"])
    }

    @Test func aCancelledWaiterLeavesTheQueueAndNeverRuns() async throws {
        let gate = LIFOGate(limit: 1)
        try await gate.acquire()
        let ran = Log()
        let doomed = Task { () -> Bool in
            do {
                try await gate.acquire()
                await ran.add("doomed")
                await gate.release()
                return true
            } catch { return false }
        }
        while await gate.waitingCount < 1 { try await Task.sleep(for: .milliseconds(1)) }
        doomed.cancel()
        #expect(await doomed.value == false)
        #expect(await gate.waitingCount == 0)
        await gate.release()
        #expect(await gate.runningCount == 0)
        #expect(await ran.entries.isEmpty)
    }

    @Test func aTaskCancelledBeforeAskingGetsNoSlot() async throws {
        let gate = LIFOGate(limit: 2)
        let task = Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { try await gate.acquire(); return true } catch { return false }
        }
        #expect(await task.value == false)
        #expect(await gate.runningCount == 0)
    }
}
