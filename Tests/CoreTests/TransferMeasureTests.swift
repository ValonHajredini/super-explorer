import Foundation
import Synchronization
import Testing

@testable import SuperExplorerCore

@Suite("Transfers — the pre-walk that gives the bar its total")
struct TransferMeasureTests {
    @Test func itCountsBytesAndFilesOfFoldersFilesAndLinks() throws {
        let box = try Sandbox()
        try box.file("Proj/a.txt", String(repeating: "a", count: 10))
        try box.file("Proj/sub/b.txt", String(repeating: "b", count: 200))
        try box.file("Proj/sub/deeper/c.txt", String(repeating: "c", count: 3000))
        try FileManager.default.createSymbolicLink(atPath: box.url("Proj/link").path, withDestinationPath: "/etc/hosts")
        try box.file("single.bin", String(repeating: "s", count: 40_000))

        let m = TransferMeasure.measure([box.url("Proj"), box.url("single.bin")], mode: .copy, destinationDevice: nil)
        #expect(m == TransferMeasure.Measure(bytes: 10 + 200 + 3000 + 40_000, files: 5), "the link counts as a file with no bytes, never followed: \(String(describing: m))")
    }

    @Test func aMoveOnTheDestinationsOwnDiskCostsNothingBecauseItIsARename() throws {
        let box = try Sandbox()
        try box.file("A/big.bin", String(repeating: "x", count: 5000))
        try box.folder("B")
        var info = stat()
        #expect(stat(box.url("B").path, &info) == 0)
        let moved = TransferMeasure.measure([box.url("A/big.bin")], mode: .move, destinationDevice: info.st_dev)
        #expect(moved == TransferMeasure.Measure(bytes: 0, files: 0))
        let copied = TransferMeasure.measure([box.url("A/big.bin")], mode: .copy, destinationDevice: info.st_dev)
        #expect(copied == TransferMeasure.Measure(bytes: 5000, files: 1), "a copy on the same disk still writes (or clones) every byte")
        let elsewhere = TransferMeasure.measure([box.url("A/big.bin")], mode: .move, destinationDevice: info.st_dev &+ 1)
        #expect(elsewhere?.bytes == 5000, "another disk: a real copy")
    }

    @Test func aVanishedSourceIsLeftToThePasteToReport() throws {
        let box = try Sandbox()
        try box.file("a.txt", "abc")
        let m = TransferMeasure.measure([box.url("gone"), box.url("a.txt")], mode: .copy, destinationDevice: nil)
        #expect(m == TransferMeasure.Measure(bytes: 3, files: 1))
    }

    @Test func itGivesUpAndSaysSoWhenItsBudgetIsUsedUp() throws {
        let box = try Sandbox()
        for i in 0..<20 { try box.file("Big/f\(i).txt", "x") }
        // a clock that jumps a second every time it is asked: the 1.5 s budget is gone after two looks
        let clock = Synchronization.Mutex(0.0)
        let m = TransferMeasure.measure(
            [box.url("Big")], mode: .copy, destinationDevice: nil, budget: 1.5,
            now: { clock.withLock { $0 += 1; return $0 } })
        #expect(m == nil, "no total is better than a wrong one: the bar stays indeterminate")
    }

    @Test func itGivesUpPastItsEntryBudget() throws {
        let box = try Sandbox()
        for i in 0..<30 { try box.file("Many/f\(i).txt", "x") }
        #expect(TransferMeasure.measure([box.url("Many")], mode: .copy, destinationDevice: nil, maxEntries: 10) == nil)
        #expect(TransferMeasure.measure([box.url("Many")], mode: .copy, destinationDevice: nil, maxEntries: 1000)?.files == 30)
    }

    @Test func aCancelStopsIt() throws {
        let box = try Sandbox()
        try box.file("Dir/a.txt", "a")
        #expect(TransferMeasure.measure([box.url("Dir")], mode: .copy, destinationDevice: nil, isCancelled: { true }) == nil)
    }

    @Test func anUnreadableFolderCountsWhatCouldBeRead() throws {
        let box = try Sandbox()
        try box.file("Dir/a.txt", "abcd")
        try box.file("Dir/Secret/b.txt", "bb")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: box.url("Dir/Secret").path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: box.url("Dir/Secret").path) }
        #expect(TransferMeasure.measure([box.url("Dir")], mode: .copy, destinationDevice: nil) == TransferMeasure.Measure(bytes: 4, files: 1))
    }
}
