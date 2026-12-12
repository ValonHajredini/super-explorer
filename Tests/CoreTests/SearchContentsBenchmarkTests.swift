import Darwin
import Foundation
import Synchronization
import Testing

@testable import SuperExplorerCore

/// S2 — a contents search over a 20,000-file tree: it streams, it finishes inside a budget, and cancelling lets go of everything at once
/// (no work left running, no threads left behind). The budgets are generous on purpose (a debug build, a busy Mac): they catch a walk
/// that went quadratic or one that cannot be stopped, not a few percent.
@Suite("Search contents benchmark", .serialized)
struct SearchContentsBenchmarkTests {
    /// 20,000 text files of 1–3 KB in 400 folders; one file in 50 holds the needle.
    ///
    /// Written by a few threads of its own, which are gone when it returns — not by the test's task: that would hold one of the
    /// cooperative pool's threads for the seconds 20,000 files take on a busy Mac (every other test's `await` shares that pool), and
    /// the whole unit run then waited for this one tree (FLK: 5 s became 12–18 s). Plain threads, not a dispatch queue: they leave
    /// nothing in the pool `threadCount()` looks at.
    static func makeBigTree(files: Int = 20_000) async throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("se-contents-bench-\(UUID().uuidString)", isDirectory: true)
        let perFolder = 50
        let folders = files / perFolder
        let builders = 4
        let failure = Mutex<(any Error)?>(nil)
        let left = Mutex(builders)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            for builder in 0..<builders {
                let thread = Thread {
                    do {
                        for folder in stride(from: builder, to: folders, by: builders) { try writeFolder(folder, of: root, files: perFolder) }
                    } catch {
                        failure.withLock { $0 = $0 ?? error }
                    }
                    let last = left.withLock { left in
                        left -= 1
                        return left == 0
                    }
                    if last { done.resume() }
                }
                thread.name = "se-contents-bench-builder"
                thread.start()
            }
        }
        if let error = failure.withLock({ $0 }) { throw error }
        return root.fileNormalized
    }

    private static func writeFolder(_ folder: Int, of root: URL, files perFolder: Int) throws {
        let fm = FileManager.default
        let line = "The quick brown fox jumps over the lazy dog while the build server compiles another module of the app.\n"
        let dir = root.appendingPathComponent("group-\(folder / 20)/module-\(folder)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        for i in 0..<perFolder {
            let index = folder * perFolder + i
            var text = String(repeating: line, count: 10 + index % 20)
            if index % 50 == 7 { text += "// TODO ship Quick Look preview here\n" }
            fm.createFile(atPath: dir.appendingPathComponent("file-\(i).txt").path, contents: Data(text.utf8))
        }
    }

    static func threadCount() -> Int {
        var list: thread_act_array_t?
        var count: mach_msg_type_number_t = 0
        guard task_threads(mach_task_self_, &list, &count) == KERN_SUCCESS, let list else { return -1 }
        defer { vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: list)), vm_size_t(Int(count) * MemoryLayout<thread_t>.size)) }
        return Int(count)
    }

    @Test func contentSearchOfTwentyThousandFilesStreamsAndFinishesInsideABudget() async throws {
        let root = try await Self.makeBigTree()
        defer { try? FileManager.default.removeItem(at: root) }
        var request = SearchRequest(root: root, query: "quick look", contents: ContentSearchOptions())
        request.maxResults = 5000

        var firstBatchAt: Duration?
        var batches = 0
        var hits = 0
        var summary = SearchSummary()
        let started = ContinuousClock.now
        for await event in SearchEngine.run(request) {
            switch event {
            case .hits(let batch):
                batches += 1
                hits += batch.count
                if firstBatchAt == nil { firstBatchAt = ContinuousClock.now - started }
            case .finished(let s): summary = s
            }
        }
        let total = ContinuousClock.now - started
        let seconds = Double(total.components.seconds) + Double(total.components.attoseconds) / 1e18
        print("S2 benchmark: 20,000 files, contents search: \(String(format: "%.2f", seconds)) s, first batch \(firstBatchAt.map { "\($0)" } ?? "-"), \(hits) hits in \(batches) batches")

        #expect(hits == 400, "one file in 50 holds the text")
        #expect(summary.total == 400 && !summary.cancelled && !summary.truncated && summary.contentTooLarge == 0 && !summary.contentLimited)
        #expect(summary.foldersScanned == 1 + 20 + 400)
        #expect(batches > 1, "results stream in batches, not all at the end")
        #expect(seconds < 10, "the whole tree inside 10 s (debug build; measured ~1 s): \(seconds)")
        let first = try #require(firstBatchAt)
        #expect(first < .seconds(2), "the first results show up long before the end: \(first)")
    }

    @Test func cancellingStopsTheWalkAtOnceAndLeavesNoThreadsBehind() async throws {
        let root = try await Self.makeBigTree(files: 12_000)
        defer { try? FileManager.default.removeItem(at: root) }
        let request = SearchRequest(root: root, query: "no-such-text-anywhere", contents: ContentSearchOptions())

        // a cancelled walk returns promptly and says it was cut short
        let task = Task { await SearchEngine.walk(request) { _ in } }
        try await Task.sleep(for: .milliseconds(60))
        let cancelledAt = ContinuousClock.now
        task.cancel()
        let summary = await task.value
        let latency = ContinuousClock.now - cancelledAt
        #expect(summary.cancelled, "the walk had not finished when it was cancelled")
        #expect(latency < .seconds(1), "it let go within a second of the cancel: \(latency)")
        #expect(summary.foldersScanned < 1 + 12_000 / 50 + 12_000 / 1000 + 5, "and did not read everything")

        // typing again and again: start a search, cancel it by dropping its stream — nothing keeps running, no thread piles up
        func churn(_ n: Int) async {
            for _ in 0..<n {
                let consumer = Task {
                    for await _ in SearchEngine.run(request) {}
                }
                try? await Task.sleep(for: .milliseconds(15))
                consumer.cancel()
                await consumer.value
            }
        }
        await churn(5)
        try await Task.sleep(for: .milliseconds(300))
        let before = Self.threadCount()
        await churn(40)
        try await Task.sleep(for: .milliseconds(500))
        // The count is the whole process's, and the threads of the pool the searches ran on are the kernel's to retire: it does that
        // 4–5 s after their last work (measured: 15 threads for eight half-seconds, then 10, then 5). The five searches before `before`
        // do not always bring the pool to its full width, so half a second after the forty it can be four wider than "before" without
        // anything having been left behind (FLK: "threads before 10, after 14" failed 1 unit run in 7, and this suite run alone). A
        // thread a search left behind never goes: forty of them stay forty. So the count is given the time to come back — and only what
        // is still there then is a leak.
        var after = Self.threadCount()
        let atFirst = after
        let counted = ContinuousClock.now
        while after > before + 3, ContinuousClock.now - counted < .seconds(15) {
            try await Task.sleep(for: .milliseconds(100))
            after = Self.threadCount()
        }
        if after != atFirst { print("S2 benchmark: \(atFirst) threads right after the searches, \(after) once the pool had settled (\(ContinuousClock.now - counted))") }
        print("S2 benchmark: threads before \(before), after 40 cancelled searches \(after)")
        #expect(after <= before + 3, "threads before \(before), after \(after)")
    }
}
