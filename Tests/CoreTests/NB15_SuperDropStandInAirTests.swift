import Foundation
import Testing

@testable import SuperExplorerCore

/// NB15 review: the stand-in's air is ONE implementation in Core (the app's and the helper's stand-in radios both call it).
@Suite("NB15 · the stand-in air is one implementation")
struct SuperDropStandInAirTests {
    @Test("What one process writes the other hears, with the same strength both ways at the same distance, and never its own")
    func writeAndHear() throws {
        let dir = URL(fileURLWithPath: "/private/tmp/se-nb15-air-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = SuperDropSignal.advertisement(key: Data(repeating: 1, count: 32), epoch: 5)
        let b = SuperDropSignal.advertisement(key: Data(repeating: 2, count: 32), epoch: 5)
        SuperDropStandInAir.write(advertisement: a, at: [0, 0], directory: dir, pid: 101)
        SuperDropStandInAir.write(advertisement: b, at: [2, 0], directory: dir, pid: 202)
        let heardByA = SuperDropStandInAir.heard(directory: dir, listener: 101, at: [0, 0], step: 1)
        #expect(heardByA.map(\.bytes) == [b])
        let heardByB = SuperDropStandInAir.heard(directory: dir, listener: 202, at: [2, 0], step: 1)
        #expect(heardByB.map(\.bytes) == [a])
        // 2 m: -59 - 23 * log10(2) = -65.9 dBm plus 2.5 dB of the seeded noise: the model's exact number, so a changed model or noise fails
        let expected = (-59.0 - 10 * 2.3 * log10(2.0) + SuperDropStandInAir.noise(listener: 101, speaker: 202, step: 1) * 2.5).rounded()
        #expect(heardByA[0].rssi == Int(expected))
        #expect(SuperDropRanging.p1m == -59 && SuperDropRanging.exponent == 2.3, "the stand-in's model is the ranging's")
        #expect(SuperDropStandInAir.live(directory: dir).count == 2)
        SuperDropStandInAir.remove(directory: dir, pid: 202)
        #expect(SuperDropStandInAir.heard(directory: dir, listener: 101, at: [0, 0], step: 2).isEmpty)
    }

    @Test("A stale heartbeat is nobody; a listener with no place hears nothing")
    func stale() throws {
        let dir = URL(fileURLWithPath: "/private/tmp/se-nb15-air-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = SuperDropSignal.advertisement(key: Data(repeating: 1, count: 32), epoch: 5)
        SuperDropStandInAir.write(advertisement: a, at: [1, 1], directory: dir, pid: 7, now: Date().addingTimeInterval(-10))
        #expect(SuperDropStandInAir.heard(directory: dir, listener: 9, at: [0, 0], step: 1).isEmpty)
        SuperDropStandInAir.write(advertisement: a, at: [1, 1], directory: dir, pid: 7)
        #expect(SuperDropStandInAir.heard(directory: dir, listener: 9, at: [], step: 1).isEmpty)
        #expect(SuperDropStandInAir.heard(directory: dir, listener: 9, at: [0, 0], step: 1).count == 1)
    }
}
