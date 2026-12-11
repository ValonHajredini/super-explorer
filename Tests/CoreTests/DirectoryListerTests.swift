import Foundation
import Testing

@testable import SuperExplorerCore

private func makeFixture() throws -> URL {
    let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        .appendingPathComponent("se-core-\(UUID().uuidString)", isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    try fm.createDirectory(at: root.appendingPathComponent("Alpha"), withIntermediateDirectories: false)
    try fm.createDirectory(at: root.appendingPathComponent("Foo.app"), withIntermediateDirectories: false)
    try fm.createDirectory(at: root.appendingPathComponent("Docs.bundle"), withIntermediateDirectories: false)
    try Data(repeating: 65, count: 1500).write(to: root.appendingPathComponent("notes.txt"))
    try Data("hidden".utf8).write(to: root.appendingPathComponent(".secret"))
    try fm.createSymbolicLink(at: root.appendingPathComponent("link-to-alpha"), withDestinationURL: root.appendingPathComponent("Alpha"))
    return root
}

@Suite("Directory listing")
struct DirectoryListerTests {
    @Test func listsEverythingAndFlagsHiddenEntries() throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let entries = try DirectoryLister.listSync(root)
        let byName = Dictionary(uniqueKeysWithValues: entries.map { ($0.name, $0) })
        #expect(Set(byName.keys) == ["Alpha", "Foo.app", "Docs.bundle", "notes.txt", ".secret", "link-to-alpha"])
        #expect(byName[".secret"]?.isHidden == true)
        #expect(byName["notes.txt"]?.isHidden == false)
    }

    @Test func packagesAreFilesAndFoldersAreFolders() throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let byName = Dictionary(uniqueKeysWithValues: try DirectoryLister.listSync(root).map { ($0.name, $0) })
        let app = try #require(byName["Foo.app"])
        #expect(app.isPackage && !app.isDirectory && app.isDirectoryOnDisk && app.kind == "Application")
        #expect(app.size == nil && Formatting.sizeText(for: app) == "--")
        let bundle = try #require(byName["Docs.bundle"])
        #expect(bundle.isPackage && !bundle.isDirectory)
        let alpha = try #require(byName["Alpha"])
        #expect(alpha.isDirectory && !alpha.isPackage && alpha.kind == "Folder")
        // a link to a folder is entered like a folder
        #expect(byName["link-to-alpha"]?.isDirectory == true && byName["link-to-alpha"]?.isSymlink == true)
    }

    @Test func filesCarrySizeAndDates() throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let notes = try #require(try DirectoryLister.listSync(root).first { $0.name == "notes.txt" })
        #expect(notes.size == 1500 && notes.modified != nil)
        #expect(notes.ext == "txt" && !notes.kind.isEmpty)
    }

    @Test func asyncListingMatchesTheSyncOne() async throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let a = try await DirectoryLister.list(root)
        #expect(Set(a.map(\.name)) == Set(try DirectoryLister.listSync(root).map(\.name)))
    }

    @Test func aMissingFolderThrows() async {
        let missing = URL(fileURLWithPath: "/private/tmp/se-does-not-exist-\(UUID().uuidString)")
        await #expect(throws: (any Error).self) { try await DirectoryLister.list(missing) }
    }

    // MARK: the stamp that lets a listing notice a change its watcher missed (a stream is blind until it is live)

    @Test func theStampIsTakenBeforeTheReadAndMovesWhenTheFolderChanges() async throws {
        let root = try makeFixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let first = try await DirectoryLister.listStamped(root)
        #expect(first.stamp != nil && first.stamp == DirectoryLister.modificationStamp(of: root))

        try await Task.sleep(for: .milliseconds(20))  // a file system's stamp is fine-grained; make sure the clock moved
        try Data("x".utf8).write(to: root.appendingPathComponent("late-arrival.txt"))
        let after = DirectoryLister.modificationStamp(of: root)
        #expect(after != first.stamp)
        #expect(DirectoryVerify.shouldRelist(listed: first.stamp, current: after))
        #expect(!first.entries.contains { $0.name == "late-arrival.txt" })
        #expect(try await DirectoryLister.listStamped(root).entries.contains { $0.name == "late-arrival.txt" })
    }

    @Test func verifyRuleListsAgainOnlyWhenTheFolderMoved() {
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(!DirectoryVerify.shouldRelist(listed: t, current: t))
        #expect(DirectoryVerify.shouldRelist(listed: t, current: t.addingTimeInterval(0.001)))
        #expect(!DirectoryVerify.shouldRelist(listed: t, current: nil), "an unreadable folder has nothing to compare")
        #expect(DirectoryVerify.shouldRelist(listed: nil, current: t), "it could not be stamped then and can now")
        #expect(!DirectoryVerify.shouldRelist(listed: nil, current: nil))
        #expect(DirectoryLister.modificationStamp(of: URL(fileURLWithPath: "/private/tmp/se-nope-\(UUID().uuidString)")) == nil)
    }
}

@Suite("Directory listing through a symlink")
struct DirectoryListerSymlinkTests {
    @Test func aFolderThatIsItselfALinkListsWhatItPointsTo() throws {
        let root = URL(fileURLWithPath: "/private/tmp/se-core-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Alpha/Sub"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: root.appendingPathComponent("Alpha/a.txt"))
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("ToAlpha").path, withDestinationPath: "Alpha")
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("Loop").path, withDestinationPath: root.path)
        try FileManager.default.createSymbolicLink(atPath: root.appendingPathComponent("dangling").path, withDestinationPath: "nowhere")
        defer { try? FileManager.default.removeItem(at: root) }

        // Foundation refuses a folder whose last name is a link; the lister lists what it points to, under the link's own path
        let link = PathUtil.url(root.path + "/ToAlpha")
        let entries = try DirectoryLister.listSync(link)
        #expect(Set(entries.map(\.url.path)) == [link.path + "/Sub", link.path + "/a.txt"])
        #expect(entries.first { $0.name == "Sub" }?.isDirectory == true)

        // a link back up lists one level — the loop is only as deep as someone walks it
        let twice = PathUtil.url(root.path + "/Loop/Loop")
        let looped = try DirectoryLister.listSync(twice)
        #expect(Set(looped.map(\.name)) == ["Alpha", "ToAlpha", "Loop", "dangling"])
        #expect(looped.allSatisfy { $0.url.parentFolder == twice })
        #expect(looped.first { $0.name == "dangling" }?.isDirectory == false, "a link to nothing is a file")

        // a link to nothing, and a plain file, still fail with the system's own error
        #expect(throws: (any Error).self) { try DirectoryLister.listSync(PathUtil.url(root.path + "/dangling")) }
        #expect(throws: (any Error).self) { try DirectoryLister.listSync(PathUtil.url(root.path + "/Alpha/a.txt")) }
    }

    @Test func entriesAreNamedUnderTheFolderThatWasAskedFor() throws {
        // /tmp is a symlink to /private/tmp: Foundation lists it with resolved URLs
        let name = "se-core-\(UUID().uuidString.prefix(8))"
        let real = URL(fileURLWithPath: "/private/tmp/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: real.appendingPathComponent("Sub"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: real.appendingPathComponent("a.txt"))
        defer { try? FileManager.default.removeItem(at: real) }

        let asked = PathUtil.url("/tmp/\(name)")
        let entries = try DirectoryLister.listSync(asked)
        #expect(Set(entries.map(\.url.path)) == ["/tmp/\(name)/Sub", "/tmp/\(name)/a.txt"])
        #expect(entries.allSatisfy { $0.url.parentFolder == asked }, "every entry sits in the folder the pane names")
        #expect(entries.first { $0.name == "Sub" }?.isDirectory == true)

        // and the plain case is untouched
        let direct = try DirectoryLister.listSync(PathUtil.url(real.path))
        #expect(Set(direct.map(\.url.path)) == ["/private/tmp/\(name)/Sub", "/private/tmp/\(name)/a.txt"])
    }
}
