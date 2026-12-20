import Foundation
import Testing

@testable import SuperExplorerCore

/// NB6's measurements (not promises): what resume's bookkeeping costs on the real line. `SE_BENCH_GB=1` runs the 1 GB copy.
@Suite("NB6 · speed of the line with resume bookkeeping", .serialized)
struct NB6_SuperDropSpeedTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SE_BENCH_GB"] == "1"))
    func aGigabyteOverLoopback() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let url = h.source.appendingPathComponent("Huge.bin")
        let fd = open(url.path, O_WRONLY | O_CREAT, 0o644)
        // not sparse: real bytes, so the disk and the hash do real work on both sides
        var chunk = [UInt8](repeating: 0, count: 1 << 20)
        for megabyte in 0..<1024 {
            for i in stride(from: 0, to: chunk.count, by: 509) { chunk[i] = UInt8(truncatingIfNeeded: i &+ megabyte) }
            _ = chunk.withUnsafeBytes { write(fd, $0.baseAddress, $0.count) }
        }
        close(fd)
        let (sender, log) = try h.sender(for: url, pieceBytes: SuperDropFrame.maxPieceBytes)
        let started = Date()
        sender.start()
        #expect(await h.until { h.questions.count == 1 })
        h.sessions.all[0].accept()
        #expect(await h.until({ log.end.get != nil }, seconds: 300))
        #expect(log.end.get == .done)
        let seconds = Date().timeIntervalSince(started)
        print(String(format: "NB6 MEASURE: 1 GiB over loopback (debug build): %.2f s = %.0f MB/s", seconds, 1073.741824 / seconds))
    }
}
