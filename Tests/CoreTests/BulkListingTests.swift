import Foundation
import Testing

@testable import SuperExplorerCore

/// The `getattrlistbulk` reader must tell exactly what the per-URL `FileManager` route tells — it is only a faster way to ask.
@Suite("Bulk listing")
struct BulkListingTests {
    private func makeFolder() throws -> URL {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("se-core-\(UUID().uuidString)", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        for dir in ["Alpha", "Foo.app", "Docs.bundle", "Proj.xcodeproj", "v1.2 notes", "Ünï Fõlder"] {
            try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: false)
        }
        for (name, size) in [
            ("notes.txt", 1500), ("Report.PDF", 40), ("photo.jpg", 3), ("empty", 0), ("Makefile", 12), ("archive.tar.gz", 7),
            ("Résumé.pdf", 9), ("no extension", 5), ("data.20240101", 4), (".secret", 6), ("movie.mov", 100),
        ] {
            try Data(repeating: 65, count: size).write(to: root.appendingPathComponent(name))
        }
        try Data("#!/bin/sh\n".utf8).write(to: root.appendingPathComponent("run"))
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("run").path)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link-to-alpha"), withDestinationURL: root.appendingPathComponent("Alpha"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("link-to-notes"), withDestinationURL: root.appendingPathComponent("notes.txt"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("broken-link"), withDestinationURL: URL(fileURLWithPath: "/private/tmp/se-nowhere-\(UUID().uuidString)"))
        // a file Finder hides without a dot in its name
        var hidden = root.appendingPathComponent("flagged.txt")
        try Data("x".utf8).write(to: hidden)
        var values = URLResourceValues()
        values.isHidden = true
        try hidden.setResourceValues(values)
        // names the kernel hands back byte for byte: decomposed accents (NFD) next to composed ones (NFC), a line break, the longest
        // name the file system takes (255 bytes)
        for name in ["Cafe\u{301} menu.txt", "Caf\u{E9} card.txt", "line\nbreak.txt", String(repeating: "x", count: 251) + ".txt", "tab\there.md"] {
            try Data("n".utf8).write(to: root.appendingPathComponent(name))
        }
        // Finder aliases: one named as Finder names them, one that kept a real extension (its Kind is still "Alias")
        for name in ["Alpha alias", "alias-of-notes.pdf"] {
            let bookmark = try root.appendingPathComponent(name == "Alpha alias" ? "Alpha" : "notes.txt")
                .bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
            try URL.writeBookmarkData(bookmark, to: root.appendingPathComponent(name))
        }
        // Finder flags kept in the FinderInfo attribute: a folder with the bundle bit (a package without an extension), a file with
        // the invisible bit (hidden without a dot and without the `hidden` flag)
        try fm.createDirectory(at: root.appendingPathComponent("Bundled"), withIntermediateDirectories: false)
        try Self.setFinderFlags(0x2000, at: root.appendingPathComponent("Bundled"))
        try Data("i".utf8).write(to: root.appendingPathComponent("invisible.txt"))
        try Self.setFinderFlags(0x4000, at: root.appendingPathComponent("invisible.txt"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("link-to-app"), withDestinationURL: root.appendingPathComponent("Foo.app"))
        return root
    }

    /// Write the 16-bit Finder flags (big-endian, at offset 8 of the 32-byte FinderInfo) of a file or folder.
    private static func setFinderFlags(_ flags: UInt16, at url: URL) throws {
        var info = [UInt8](repeating: 0, count: 32)
        info[8] = UInt8(flags >> 8)
        info[9] = UInt8(flags & 0xFF)
        guard setxattr(url.path, "com.apple.FinderInfo", &info, info.count, 0, 0) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    @Test func bulkAndFileManagerAgreeOnEveryField() throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        // the bulk reader itself answered (`listSync` would quietly have used FileManager otherwise, and the test would compare
        // FileManager with FileManager)
        let raws = try #require(BulkListing.read(root.path))
        expectSameEntries(DirectoryLister.entries(from: raws, in: root.fileNormalized), try DirectoryLister.listWithFileManager(root), in: root)
    }

    /// Any folder, named by `SE_TEST_LISTING_DIR` — a mounted exFAT / FAT / network volume, a folder of 100,000 files: both routes
    /// must agree there too (or the bulk reader must say "not me" and leave the folder to FileManager). Prints how long each took.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["SE_TEST_LISTING_DIR"] != nil))
    func bulkAndFileManagerAgreeOnTheFolderTheEnvironmentNames() throws {
        let root = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SE_TEST_LISTING_DIR"] ?? "/", isDirectory: true)
        let clock = ContinuousClock()
        var raws: [BulkListing.Raw]?
        let readTime = clock.measure { raws = BulkListing.read(root.fileNormalized.path) }
        var viaBulk: [FileEntry] = []
        let buildTime = clock.measure { viaBulk = raws.map { DirectoryLister.entries(from: $0, in: root.fileNormalized) } ?? [] }
        var viaFileManager: [FileEntry] = []
        let fileManagerTime = try clock.measure { viaFileManager = try DirectoryLister.listWithFileManager(root) }
        print("SE_TEST_LISTING_DIR \(root.path): bulk \(raws.map { "\($0.count) entries" } ?? "declined") read \(readTime) + entries \(buildTime); FileManager \(viaFileManager.count) entries \(fileManagerTime)")
        if raws != nil { expectSameEntries(viaBulk, viaFileManager, in: root) }
        #expect(try DirectoryLister.listSync(root).count == viaFileManager.count)
    }

    private func expectSameEntries(_ bulk: [FileEntry], _ fileManager: [FileEntry], in root: URL) {
        let viaBulk = bulk.sorted { $0.name < $1.name }
        let viaFileManager = fileManager.sorted { $0.name < $1.name }
        #expect(viaBulk.map(\.name) == viaFileManager.map(\.name))
        for (b, f) in zip(viaBulk, viaFileManager) {
            let label = b.name
            // the folder path stays the one the user opened (`/var/…`), never the real path (`/private/var/…`), on both routes
            #expect(b.url == PathUtil.url(root.path + "/" + label), "url of \(label)")
            #expect(b.url == f.url, "url of \(label): \(b.url.path) vs \(f.url.path)")
            #expect(b.isDirectory == f.isDirectory, "isDirectory of \(label)")
            #expect(b.isPackage == f.isPackage, "isPackage of \(label)")
            #expect(b.isSymlink == f.isSymlink, "isSymlink of \(label)")
            #expect(b.isAlias == f.isAlias, "isAlias of \(label)")
            #expect(b.isHidden == f.isHidden, "isHidden of \(label)")
            #expect(b.size == f.size, "size of \(label): \(String(describing: b.size)) vs \(String(describing: f.size))")
            #expect(b.kind == f.kind, "kind of \(label): \(b.kind) vs \(f.kind)")
            // (a package's icon comes from its path, never from a type, so the bulk reader does not look the type up)
            #expect(b.isPackage || b.contentTypeIdentifier == f.contentTypeIdentifier, "type of \(label): \(String(describing: b.contentTypeIdentifier)) vs \(String(describing: f.contentTypeIdentifier))")
            for (x, y, what) in [(b.modified, f.modified, "modified"), (b.created, f.created, "created"), (b.dateAdded, f.dateAdded, "added"), (b.lastOpened, f.lastOpened, "last opened")] {
                #expect(
                    (x == nil) == (y == nil) && abs((x ?? .distantPast).timeIntervalSince(y ?? .distantPast)) < 0.001,
                    "\(what) of \(label)")
            }
        }
    }

    @Test func theBulkReaderSeesHiddenFlagsAndPackages() throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let byName = Dictionary(uniqueKeysWithValues: try DirectoryLister.listSync(root).map { ($0.name, $0) })
        #expect(byName["flagged.txt"]?.isHidden == true, "the hidden flag, not only a leading dot")
        #expect(byName[".secret"]?.isHidden == true)
        #expect(byName["Foo.app"]?.isPackage == true && byName["Foo.app"]?.kind == "Application")
        #expect(byName["Alpha"]?.isDirectory == true && byName["Alpha"]?.kind == "Folder")
        #expect(byName["link-to-alpha"]?.isDirectory == true && byName["link-to-alpha"]?.isSymlink == true)
        #expect(byName["link-to-notes"]?.isDirectory == false && byName["link-to-notes"]?.isSymlink == true)
        // C1: a Finder alias is `isAlias` from its Finder flag; every link (a folder's too) says "Alias"
        #expect(byName["Alpha alias"]?.isAlias == true && byName["alias-of-notes.pdf"]?.isAlias == true)
        #expect(byName["alias-of-notes.pdf"]?.kind == "Alias")
        #expect(byName["link-to-alpha"]?.isAlias == false && byName["link-to-alpha"]?.isLink == true)
        #expect(byName["link-to-alpha"]?.kind == "Alias" && byName["link-to-notes"]?.kind == "Alias")
        #expect(byName["notes.txt"]?.isAlias == false)
        #expect(byName["broken-link"]?.isDirectory == false && byName["broken-link"]?.isSymlink == true)
        #expect(byName["notes.txt"]?.size == 1500 && byName["empty"]?.size == 0)
        #expect(byName["Alpha"]?.size == nil)
    }

    @Test func aFolderThatCannotBeOpenedFallsBackAndThrowsTheSystemsError() {
        let missing = URL(fileURLWithPath: "/private/tmp/se-does-not-exist-\(UUID().uuidString)")
        #expect(BulkListing.read(missing.path) == nil)
        #expect(throws: (any Error).self) { try DirectoryLister.listSync(missing) }
    }

    @Test func aFolderThatMayNotBeReadFallsBackToFileManagersError() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("se-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("a.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
        #expect(BulkListing.read(root.path) == nil, "permission denied is not the bulk reader's to explain")
        #expect(throws: (any Error).self) { try DirectoryLister.listSync(root) }
    }

    @Test func aFolderThatChangesWhileItIsReadNeverListsANameTwice() async throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("se-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<3000 { try Data().write(to: root.appendingPathComponent("steady-\(i).txt")) }
        // files come and go while the folder is read, again and again
        let churn = Task.detached {
            var round = 0
            while !Task.isCancelled {
                for i in 0..<200 { try? Data().write(to: root.appendingPathComponent("churn-\(round)-\(i).tmp")) }
                for i in 0..<200 { try? FileManager.default.removeItem(at: root.appendingPathComponent("churn-\(round)-\(i).tmp")) }
                round += 1
            }
        }
        defer { churn.cancel() }
        for _ in 0..<40 {
            let entries = try DirectoryLister.listSync(root)
            #expect(Set(entries.map(\.url)).count == entries.count, "a URL listed twice")
            #expect(entries.filter { $0.name.hasPrefix("steady-") }.count == 3000, "a file that was there all along is listed")
        }
        churn.cancel()
        _ = await churn.value
    }

    @Test func repeatedNamesAreDroppedInOrder() {
        func raw(_ name: String) -> BulkListing.Raw {
            BulkListing.Raw(name: name, objectType: BulkListing.regular, created: nil, modified: nil, accessed: nil, added: nil, flags: 0, finderFlags: 0, size: 1)
        }
        #expect(BulkListing.withoutRepeats([raw("a"), raw("b"), raw("a"), raw("c"), raw("b")]).map(\.name) == ["a", "b", "c"])
    }

    @Test func oneAnswerPerExtensionNotPerFile() throws {
        // 600 files with 600 different "extensions" (log.20240101…): the budget stops the questions, the table answers
        let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("se-core-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for i in 0..<600 { try Data().write(to: root.appendingPathComponent("log.q\(i)")) }
        for i in 0..<50 { try Data().write(to: root.appendingPathComponent("a\(i).txt")) }
        let entries = try DirectoryLister.listSync(root)
        #expect(entries.count == 650)
        #expect(entries.allSatisfy { !$0.kind.isEmpty })
        #expect(Set(entries.filter { $0.ext == "txt" }.map(\.kind)).count == 1)
    }
}
