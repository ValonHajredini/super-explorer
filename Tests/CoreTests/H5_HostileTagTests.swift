import Darwin
import Foundation
import Testing

@testable import SuperExplorerCore

/// Tags are an attribute anyone who makes a disk image or a share can write, and every folder listing reads them.
@Suite("H5 · Hostile tags")
struct H5HostileTagTests {
    /// A binary property list naming ONE string `times` times: a few kilobytes that stand for `times × length` characters.
    private func repeatedString(length: Int, times: Int) -> [UInt8] {
        func be(_ value: Int, _ width: Int) -> [UInt8] { (0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * (width - 1 - $0))) } }
        var out = Array("bplist00".utf8)
        let array = out.count
        out += [0xAF, 0x12] + be(times, 4) + [UInt8](repeating: 1, count: times)
        let string = out.count
        out += [0x5F, 0x12] + be(length, 4) + [UInt8](repeating: 0x61, count: length - 2) + Array("\n1".utf8)
        let table = out.count
        out += be(array, 4) + be(string, 4)
        out += [0, 0, 0, 0, 0, 0, 4, 1] + be(2, 8) + be(0, 8) + be(table, 8)
        return out
    }

    private func file(holding bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("se-h5-tags-\(UUID().uuidString.prefix(8))")
        try Data().write(to: url)
        let status = bytes.withUnsafeBytes { setxattr(url.path, TagStorage.attribute, $0.baseAddress, $0.count, 0, 0) }
        try #require(status == 0)
        return url
    }

    @Test func oneLongNameListedThousandsOfTimesIsNotCopiedOut() throws {
        // 110 KB on disk, 1 GB of names if each is copied
        let url = try file(holding: repeatedString(length: 100_000, times: 10_000))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(TagStorage.readRaw(url) == .unreadable)
        #expect(TagStorage.read(url).isEmpty)
        #expect(!TagStorage.systemMayRead(url))
        #expect(GetInfoReader.read(url)?.tagNames == [])
        // an edit leaves such a file alone rather than writing back less than it holds
        #expect(TagStorage.change(url) { $0 + ["Red\n6"] } == .failed)
    }

    @Test func manyOrdinaryTagsAreStillRead() throws {
        let names = (0..<200).map { "Project number \($0) with a rather long name\n\($0 % 8)" }
        let data = try PropertyListSerialization.data(fromPropertyList: names, format: .binary, options: 0)
        let url = try file(holding: Array(data))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(TagStorage.readRaw(url) == .tags(names))
    }
}
