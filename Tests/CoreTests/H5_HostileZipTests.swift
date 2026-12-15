import Foundation
import Testing

@testable import SuperExplorerCore

/// H5 — archives made to hurt the app's own ZIP reader: entries that share their data, link targets no file system takes,
/// and names that would be copied over and over.
@Suite("H5 · Hostile archives")
struct H5_HostileZipTests {
    private func plan(_ build: (inout ZipBuilder) -> Void) throws -> ZipExtractor.Plan {
        var zip = ZipBuilder()
        build(&zip)
        return try ZipExtractor.plan(ZipMemorySource(zip.build()), archiveName: "x.zip")
    }

    /// A few kilobytes of data listed a thousand times unpacks to a thousand times that: only the free space would stop it.
    @Test func entriesThatShareTheirDataAreRefused() {
        #expect(throws: ZipError.self) {
            _ = try plan {
                $0.file("a.bin", bytes: [UInt8](repeating: 0, count: 100_000), deflate: true)
                for i in 1...20 {
                    $0.items.append(ZipBuilder.Item(name: "b\(i).bin", method: 8, mode: 0o100644, sharesDataOf: 0))
                }
            }
        }
    }

    /// An ordinary archive — empty files, folders, links, one after the other — has nothing shared.
    @Test func entriesOneAfterTheOtherAreNotCalledShared() throws {
        let made = try plan {
            $0.folder("d")
            $0.file("d/empty", "")
            $0.file("d/empty2", "")
            $0.file("d/a.txt", "one")
            $0.link("d/l", to: "a.txt")
        }
        #expect(made.items.count == 5)
    }

    /// A link's target is compressible to almost nothing, and checking it costs the square of its length: thousands of them
    /// held the extraction for hours. A target longer than a path can be is no link macOS could make.
    @Test(.timeLimit(.minutes(1))) func aLinkTargetLongerThanAPathIsRefusedAtOnce() {
        let target = [UInt8](String(repeating: "a/", count: 2000).utf8)
        #expect(throws: ZipError.self) {
            _ = try plan {
                for i in 0..<2000 { $0.items.append(ZipBuilder.Item(name: "l\(i)", data: target, method: 8, mode: 0o120777)) }
            }
        }
    }

    /// The longest target a path can hold, many times over, is still checked in seconds.
    @Test(.timeLimit(.minutes(1))) func manyLongLinksAreCheckedQuickly() throws {
        let target = [UInt8](String(repeating: "a/", count: 500).utf8)
        let started = Date()
        _ = try? plan {
            for i in 0..<1000 { $0.items.append(ZipBuilder.Item(name: "l\(i)", data: target, method: 8, mode: 0o120777)) }
        }
        #expect(Date().timeIntervalSince(started) < 10)
    }

    @Test func aCancelledExtractionStopsWhileTheArchiveIsStillBeingRead() {
        let tracker = TransferTracker()
        tracker.cancel()
        var zip = ZipBuilder()
        zip.file("a", "x")
        #expect(throws: TransferCancelled.self) {
            _ = try ZipExtractor.plan(ZipMemorySource(zip.build()), archiveName: "x.zip", tracker: tracker)
        }
    }

    /// The preview's tree keeps each row's whole path: a long name under thirty folders was stored thirty times over.
    @Test func theTreeDoesNotMultiplyLongNames() {
        let entries = (0..<50).map {
            ZipEntry(name: "\($0)" + String(repeating: "n", count: 5_000) + String(repeating: "/a", count: 31), isDirectory: false, size: 1)
        }
        let tree = ZipTree(ZipDirectory(entries: entries, total: entries.count, truncated: false))
        func pathBytes(_ node: ZipNode) -> Int { node.id.utf8.count + node.name.utf8.count + node.children.reduce(0) { $0 + pathBytes($1) } }
        let kept = tree.roots.reduce(0) { $0 + pathBytes($1) }
        let given = entries.reduce(0) { $0 + $1.name.utf8.count }
        #expect(kept <= given * 3, "\(kept) bytes of paths for \(given) bytes of names")
        #expect(tree.roots.count == 50)
    }
}
