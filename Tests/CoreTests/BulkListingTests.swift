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
        return root
    }

    @Test func bulkAndFileManagerAgreeOnEveryField() throws {
        let root = try makeFolder()
        defer { try? FileManager.default.removeItem(at: root) }
        let viaBulk = try DirectoryLister.listSync(root).sorted { $0.name < $1.name }
        let viaFileManager = try DirectoryLister.listWithFileManager(root).sorted { $0.name < $1.name }
        #expect(viaBulk.map(\.name) == viaFileManager.map(\.name))
        for (b, f) in zip(viaBulk, viaFileManager) {
            let label = b.name
            // the folder path stays the one the user opened (`/var/…`), where FileManager hands back its real path (`/private/var/…`)
            #expect(b.url == PathUtil.url(root.path + "/" + label), "url of \(label)")
            #expect(b.url.lastPathComponent == f.url.lastPathComponent, "name of \(label)")
            #expect(b.isDirectory == f.isDirectory, "isDirectory of \(label)")
            #expect(b.isPackage == f.isPackage, "isPackage of \(label)")
            #expect(b.isSymlink == f.isSymlink, "isSymlink of \(label)")
            #expect(b.isHidden == f.isHidden, "isHidden of \(label)")
            #expect(b.size == f.size, "size of \(label): \(String(describing: b.size)) vs \(String(describing: f.size))")
            #expect(b.kind == f.kind, "kind of \(label): \(b.kind) vs \(f.kind)")
            // (a package's icon comes from its path, never from a type, so the bulk reader does not look the type up)
            #expect(b.isPackage || b.contentTypeIdentifier == f.contentTypeIdentifier, "type of \(label): \(String(describing: b.contentTypeIdentifier)) vs \(String(describing: f.contentTypeIdentifier))")
            for (x, y, what) in [(b.modified, f.modified, "modified"), (b.created, f.created, "created"), (b.dateAdded, f.dateAdded, "added")] {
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
        #expect(byName["broken-link"]?.isDirectory == false && byName["broken-link"]?.isSymlink == true)
        #expect(byName["notes.txt"]?.size == 1500 && byName["empty"]?.size == 0)
        #expect(byName["Alpha"]?.size == nil)
    }

    @Test func aFolderThatCannotBeOpenedFallsBackAndThrowsTheSystemsError() {
        let missing = URL(fileURLWithPath: "/private/tmp/se-does-not-exist-\(UUID().uuidString)")
        #expect(BulkListing.read(missing.path) == nil)
        #expect(throws: (any Error).self) { try DirectoryLister.listSync(missing) }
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
