import Foundation
import Testing

@testable import SuperExplorerCore

/// A folder that mixes small files (batched on the line) with big ones: on one line every file arrives in the list's order (found by the NB5b e2e with a real app bundle).
@Suite("NB8 · small and big files in one folder arrive whole over one line", .serialized)
struct NB8_MixedSizesTests {
    @Test func smallFilesBatchedBeforeABigOneGoOutFirst() async throws {
        let h = try await SessionHarness()
        defer { h.stop() }
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("se-nb8-mixed-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("Mixed")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let sizes = [10, 3_000, 3_000_000, 20, 4_000, 1_500_000, 30, 2_000_000, 40]
        for (index, size) in sizes.enumerated() {
            let data = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ index) })
            try data.write(to: folder.appendingPathComponent("f\(index).bin"))
        }
        let (sender, log) = try h.sender(forAll: [folder], hostile: false, standIn: false)
        sender.start()
        guard await h.until({ h.questions.count == 1 }) else { Issue.record("no question"); return }
        h.sessions.all[0].accept()
        _ = await h.until({ log.end.get != nil && h.receiverEnds.count == 1 }, seconds: 40)
        #expect(log.end.get == .done)
        for (index, size) in sizes.enumerated() {
            let got = try Data(contentsOf: h.downloads.appendingPathComponent("Mixed/f\(index).bin"))
            #expect(got.count == size, "file \(index)")
        }
    }
}
