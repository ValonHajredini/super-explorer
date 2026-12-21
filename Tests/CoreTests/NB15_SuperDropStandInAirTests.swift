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
        // 2 m: about -59 - 23 * log10(2) = -66 dBm, within the 2.5 dB noise (5 sigma)
        #expect(abs(Double(heardByA[0].rssi) + 66) < 13)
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
