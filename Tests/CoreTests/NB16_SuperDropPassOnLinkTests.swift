import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("NB16 · the first frame of a link says what it carries; the stand-in air has a range")
struct SuperDropPassOnLinkTests {
    private func envelope(_ size: Int = 100) -> [UInt8] { [UInt8](repeating: 7, count: size) }

    @Test("0x10 is an envelope, in any chunking")
    func envelopeAnyChunking() {
        let frame = [UInt8](SuperDropPassOnLink.encode(envelope: envelope()))
        for chunk in [1, 3, 7, 64, frame.count] {
            var d = SuperDropPassOnLink.Dispatcher()
            var last = SuperDropPassOnLink.Verdict.needMore
            var i = 0
            while i < frame.count {
                last = d.append(Array(frame[i..<min(frame.count, i + chunk)]))
                i += chunk
            }
            #expect(last == .envelope(envelope()), "chunk \(chunk)")
        }
    }

    @Test("NB14's frame types go to NB14 with every byte read so far")
    func shareGoesOn() {
        for type in [SuperDropShareFrame.typeInit, SuperDropShareFrame.typeResponse, SuperDropShareFrame.typeSealed] {
            var d = SuperDropPassOnLink.Dispatcher()
            let frame = [UInt8](SuperDropShareFrame.encode(type: type, body: [UInt8](repeating: 1, count: 195)))
            #expect(d.append(Array(frame[0..<3])) == .needMore)
            #expect(d.append(Array(frame[3..<10])) == .shareChannel(replay: Array(frame[0..<10])))
        }
    }

    @Test("0x11 is a who-is-near message, with its own size window")
    func whoIsNearFrame() {
        let message = [UInt8](repeating: 3, count: SuperDropWhoIsNear.headerBytes + 2 * SuperDropWhoIsNear.entryBytes)
        var d = SuperDropPassOnLink.Dispatcher()
        #expect(d.append([UInt8](SuperDropPassOnLink.encode(whoIsNear: message))) == .whoIsNear(message))
        var small = SuperDropPassOnLink.Dispatcher()
        #expect(small.append([UInt8](SuperDropPassOnLink.encode(whoIsNear: [1, 2, 3]))) == .close("message size"))
        var big = SuperDropPassOnLink.Dispatcher()
        let tooBig = [UInt8](repeating: 0, count: SuperDropWhoIsNear.headerBytes + SuperDropWhoIsNear.maxEntries * SuperDropWhoIsNear.entryBytes + 1)
        #expect(big.append([UInt8](SuperDropPassOnLink.encode(whoIsNear: tooBig))) == .close("message size"))
    }

    @Test("an unknown first type, a bad size and bytes after the envelope close the link")
    func closes() {
        var unknown = SuperDropPassOnLink.Dispatcher()
        #expect(unknown.append([0, 0, 0, 5, 0x42, 1, 2, 3, 4]) == .close("unknown first frame"))
        var zero = SuperDropPassOnLink.Dispatcher()
        #expect(zero.append([0, 0, 0, 0, 0x10]) == .close("envelope size"))
        var small = SuperDropPassOnLink.Dispatcher()
        #expect(small.append([0, 0, 0, 10, 0x10]) == .close("envelope size"))
        var big = SuperDropPassOnLink.Dispatcher()
        #expect(big.append([0, 0, 0x08, 0x02, 0x10]) == .close("envelope size"), "2049 bytes of body")
        var huge = SuperDropPassOnLink.Dispatcher()
        #expect(huge.append([0xff, 0xff, 0xff, 0xff, 0x10]) == .close("envelope size"))
        var extra = SuperDropPassOnLink.Dispatcher()
        let frame = [UInt8](SuperDropPassOnLink.encode(envelope: envelope())) + [9]
        #expect(extra.append(frame) == .close("bytes after the envelope"))
        var again = SuperDropPassOnLink.Dispatcher()
        _ = again.append([0, 0, 0, 5, 0x42])
        #expect(again.append([1]) == .close("after the end"))
    }

    @Test("the largest allowed envelope passes, one byte more does not")
    func limits() {
        var ok = SuperDropPassOnLink.Dispatcher()
        #expect(ok.append([UInt8](SuperDropPassOnLink.encode(envelope: envelope(SuperDropPassOn.maxEnvelopeBytes)))) == .envelope(envelope(SuperDropPassOn.maxEnvelopeBytes)))
        var over = SuperDropPassOnLink.Dispatcher()
        let verdict = over.append([UInt8](SuperDropPassOnLink.encode(envelope: envelope(SuperDropPassOn.maxEnvelopeBytes + 1))))
        #expect(verdict == .close("envelope size"))
        #expect(SuperDropPassOnLink.idleSeconds == 10)
    }

    @Test("the stand-in's range: who hears whom, and who may open a link")
    func range() throws {
        let dir = URL(fileURLWithPath: "/private/tmp/se-nb16-air-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let adv = { (n: UInt8) in SuperDropSignal.advertisement(key: Data(repeating: n, count: 32), epoch: 5) }
        SuperDropStandInAir.write(advertisement: adv(1), at: [0, 0], directory: dir, pid: 1)
        SuperDropStandInAir.write(advertisement: adv(2), at: [4, 0], directory: dir, pid: 2)
        SuperDropStandInAir.write(advertisement: adv(3), at: [8, 0], directory: dir, pid: 3)
        #expect(SuperDropStandInAir.heard(directory: dir, listener: 1, at: [0, 0], step: 1, range: 5).map(\.bytes) == [adv(2)], "A hears B, not C")
        #expect(Set(SuperDropStandInAir.heard(directory: dir, listener: 2, at: [4, 0], step: 1, range: 5).map(\.bytes)) == [adv(1), adv(3)])
        #expect(SuperDropStandInAir.heard(directory: dir, listener: 1, at: [0, 0], step: 1).count == 2, "no range = everybody")
        #expect(SuperDropStandInAir.inRange([0, 0], [4, 0], range: 5))
        #expect(!SuperDropStandInAir.inRange([0, 0], [8, 0], range: 5))
        #expect(SuperDropStandInAir.inRange([0, 0], [8, 0], range: nil))
        #expect(!SuperDropStandInAir.inRange(nil, [8, 0], range: 5), "a missing place is in range of nothing under a range")
        #expect(SuperDropStandInAir.inRange([0, 0], [5, 0], range: 5), "exactly on the edge is heard")
    }
}
