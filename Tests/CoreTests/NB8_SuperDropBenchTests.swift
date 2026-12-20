import Foundation
import Testing

@testable import SuperExplorerCore

/// NB8's speed measurements over loopback (the real line, TLS, real files). `SE_BENCH=1` runs them (`make superdrop-bench` does); `SE_BENCH_RESUME=1` makes the receiver speak
/// resume as the app does (a held transfer: its working folder, fsync per finished file, the record), `SE_BENCH_GB=1` adds the big copy.
@Suite("NB8 · speed of the line", .serialized)
struct NB8_SuperDropBenchTests {
    static var enabled: Bool { ProcessInfo.processInfo.environment["SE_BENCH"] == "1" }
    static var withResume: Bool { ProcessInfo.processInfo.environment["SE_BENCH_RESUME"] != "0" }

    static func makeTree(_ h: SessionHarness, name: String, count: Int, bytes: Int, perFolder: Int = 100) throws -> URL {
        let root = h.source.appendingPathComponent(name)
        var data = Data(count: bytes)
        for g in 0..<(count / perFolder) {
            let dir = root.appendingPathComponent("g\(g)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for i in 0..<perFolder {
                for k in stride(from: 0, to: bytes, by: 4093) { data[k] = UInt8(truncatingIfNeeded: g &+ i &+ k) }
                data[0] = UInt8(g & 0xFF)
                try data.write(to: dir.appendingPathComponent("f\(i).bin"))
            }
        }
        return root
    }

    /// One transfer, seconds from `start()` to the sender's end (after an immediate accept).
    nonisolated(unsafe) static var lastPeak = 1  // the most lines the last run used (one test at a time: the suite is serialized)

    static func run(_ h: SessionHarness, _ selection: [URL], pieceBytes: Int = 1 << 20) async throws -> Double {
        let before = h.questions.count
        let (sender, log) = try h.sender(forAll: selection, pieceBytes: pieceBytes)
        let started = Date()
        sender.start()
        #expect(await h.until { h.questions.count == before + 1 })
        h.sessions.all[before].accept()
        #expect(await h.until({ log.end.get != nil }, seconds: 300))
        #expect(log.end.get == .done)
        let seconds = Date().timeIntervalSince(started)
        lastPeak = sender.peakLines
        print("NB8 BENCH lines: peak \(sender.peakLines), opened \(sender.linesOpened)")
        return seconds
    }

    static func median(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.sorted()[values.count / 2] }

    @Test(.enabled(if: NB8_SuperDropBenchTests.enabled))
    func theThreeCases() async throws {
        var oneBig: [Double] = [], hundredK: [Double] = [], twoK: [Double] = []
        var peakBig = 1, peakMid = 1
        let only = ProcessInfo.processInfo.environment["SE_BENCH_CASE"] ?? ""
        let runs = Int(ProcessInfo.processInfo.environment["SE_BENCH_RUNS"] ?? "") ?? 3
        for _ in 0..<runs {
            if only.isEmpty || only == "big" {
                let h = try await SessionHarness()
                defer { h.stop() }
                if Self.withResume { h.book = SuperDropReceiveBook() }
                let big = try h.makeFile("Big.bin", bytes: 1 << 30)
                oneBig.append(try await Self.run(h, [big], pieceBytes: SuperDropFrame.maxPieceBytes))
                peakBig = max(peakBig, Self.lastPeak)
            }
            if only.isEmpty || only == "k100" {
                let h = try await SessionHarness()
                defer { h.stop() }
                if Self.withResume { h.book = SuperDropReceiveBook() }
                let root = try Self.makeTree(h, name: "K100", count: 10_000, bytes: 100 * 1024)
                hundredK.append(try await Self.run(h, [root]))
                peakMid = max(peakMid, Self.lastPeak)
            }
            if only.isEmpty || only == "k2" {
                let h = try await SessionHarness()
                defer { h.stop() }
                if Self.withResume { h.book = SuperDropReceiveBook() }
                let root = try Self.makeTree(h, name: "K2", count: 10_000, bytes: 2048)
                twoK.append(try await Self.run(h, [root]))
            }
        }
        let load = ProcessInfo.processInfo.environment["SE_BENCH_LOAD"] ?? ""
        let big = Self.median(oneBig), mid = Self.median(hundredK), small = Self.median(twoK)
        print(String(format: "NB8 BENCH resume=%@ load=%@ | 1 GiB file %.2f s (%.0f MB/s) | 10,000 x 100 KiB %.2f s (%.0f MB/s, %.2fx) | 10,000 x 2 KiB %.2f s",
                     Self.withResume ? "on" : "off", load, big, 1073.741824 / big, mid, 1024.0 / mid, mid / big, small))
        print("NB8 BENCH runs:", oneBig, hundredK, twoK)
        // the budgets (§15.7): the table is printed, and a missed budget fails the run (`make superdrop-bench` exits non-zero)
        guard ProcessInfo.processInfo.environment["SE_BENCH_BUDGET"] == "1", only.isEmpty else { return }
        func row(_ name: String, _ value: String, _ budget: String, _ ok: Bool) { print("NB8 BENCH | \(name.padding(toLength: 28, withPad: " ", startingAt: 0)) | \(value.padding(toLength: 22, withPad: " ", startingAt: 0)) | \(budget.padding(toLength: 26, withPad: " ", startingAt: 0)) | \(ok ? "ok" : "MISSED")") }
        print("NB8 BENCH | case                         | measured (median of \(runs))   | budget                     | result")
        // the budgets come from main before NB8, measured back to back on this Mac under a load of 7 to 17 (six runs each, medians): 1 GiB 1.52 s, 10,000 x 2 KiB 1.36 s —
        // a quarter of margin on top of those, never "just above what this branch measured" (the branch: 1.65 s and 1.25 s)
        let okBig = big <= 1.9, okMid = mid <= big * 1.5, okSmall = small <= 1.7, okLines = peakBig == 1 && peakMid >= 2
        row("1 GiB, one file", String(format: "%.2f s (%.0f MB/s)", big, 1073.741824 / big), "<= 1.9 s (main 1.52 s)", okBig)
        row("10,000 x 100 KiB", String(format: "%.2f s (%.2fx the 1 GiB)", mid, mid / big), "<= 1.5x the 1 GiB file", okMid)
        row("10,000 x 2 KiB", String(format: "%.2f s", small), "<= 1.7 s (main 1.36 s)", okSmall)
        row("lines: big / many files", "\(peakBig) / \(peakMid)", "1 / at least 2", okLines)
        #expect(okBig && okMid && okSmall && okLines)
    }
}
