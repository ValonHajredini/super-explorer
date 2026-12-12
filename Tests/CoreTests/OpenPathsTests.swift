import Foundation
import Testing

@testable import SuperExplorerCore

/// R1 · what a folder / file handed over from outside means: Dock drops, `open -a`, Finder ▸ Open With (Hap's E14.5).
@Suite("Open from outside: which tabs, and when")
struct OpenPathsTests {
    /// A fake disk: `folders` and `files` exist; everything else does not.
    private func probe(folders: [String] = [], files: [String] = [], links: [String: String] = [:]) -> OpenPathProbe {
        OpenPathProbe { path in
            let resolved = links[path] ?? path
            if folders.contains(resolved) { return .init(path: resolved, isDirectory: true) }
            if files.contains(resolved) { return .init(path: resolved, isDirectory: false) }
            return nil
        }
    }

    private func urls(_ paths: String...) -> [URL] { paths.map { URL(fileURLWithPath: $0) } }

    @Test func aFolderOpensItself() {
        let targets = OpenPaths.classify(urls("/Users/a/Projects"), probe: probe(folders: ["/Users/a/Projects"]))
        #expect(targets == [OpenTarget(folder: PathUtil.url("/Users/a/Projects"))])
    }

    @Test func aFileOpensItsFolderWithTheFileSelected() {
        let targets = OpenPaths.classify(urls("/Users/a/Docs/notes.txt"), probe: probe(files: ["/Users/a/Docs/notes.txt"]))
        #expect(targets == [OpenTarget(folder: PathUtil.url("/Users/a/Docs"), select: PathUtil.url("/Users/a/Docs/notes.txt"))])
    }

    @Test func aPackageIsAFileSoItsFolderOpensWithItSelected() {
        let targets = OpenPaths.classify(urls("/Applications/Tool.app"), probe: probe(folders: ["/Applications/Tool.app"]))
        #expect(targets == [OpenTarget(folder: PathUtil.url("/Applications"), select: PathUtil.url("/Applications/Tool.app"))])
    }

    @Test func theRealPathIsWhatOpens() {
        // a link, or a path spelled with another case, opens the folder the disk calls it
        let targets = OpenPaths.classify(
            urls("/tmp/x", "/Users/a/downloads"),
            probe: probe(folders: ["/private/tmp/x", "/Users/a/Downloads"], links: ["/tmp/x": "/private/tmp/x", "/Users/a/downloads": "/Users/a/Downloads"]))
        #expect(targets.map(\.folder.path) == ["/private/tmp/x", "/Users/a/Downloads"])
    }

    @Test func severalPathsMakeSeveralTargetsInTheOrderGiven() {
        let targets = OpenPaths.classify(
            urls("/b", "/a", "/c/f.txt"), probe: probe(folders: ["/a", "/b", "/c"], files: ["/c/f.txt"]))
        #expect(targets.map(\.folder.path) == ["/b", "/a", "/c"])
        #expect(targets.map(\.select?.path) == [nil, nil, "/c/f.txt"])
    }

    @Test func missingPathsAndOtherSchemesAreSkipped() {
        let input = urls("/gone", "/a") + [URL(string: "https://example.com/a")!, URL(string: "x-apple.systempreferences:com.apple.preference.security")!]
        let targets = OpenPaths.classify(input, probe: probe(folders: ["/a"]))
        #expect(targets.map(\.folder.path) == ["/a"])
    }

    @Test func theSameTargetTwiceOpensOnce() {
        let targets = OpenPaths.classify(urls("/a", "/a", "/a/f.txt", "/a/f.txt"), probe: probe(folders: ["/a"], files: ["/a/f.txt"]))
        // the folder, and the folder with a file selected, are two different tabs; each only once
        #expect(targets == [OpenTarget(folder: PathUtil.url("/a")), OpenTarget(folder: PathUtil.url("/a"), select: PathUtil.url("/a/f.txt"))])
    }

    @Test func moreThanThirtyAreCapped() {
        let folders = (0..<80).map { "/f\($0)" }
        let targets = OpenPaths.classify(folders.map { URL(fileURLWithPath: $0) }, probe: probe(folders: folders))
        #expect(targets.count == OpenPaths.maxOpen)
        #expect(targets.first?.folder.path == "/f0" && targets.last?.folder.path == "/f29")
    }

    @Test func aCommandLineOfThousandsOfMissingNamesIsOnlyLookedAtSoFar() {
        final class Counter: @unchecked Sendable {
            let lock = NSLock()
            var n = 0
            func bump() { lock.lock(); n += 1; lock.unlock() }
        }
        let counter = Counter()
        let probe = OpenPathProbe { _ in counter.bump(); return nil }
        let targets = OpenPaths.classify((0..<5_000).map { URL(fileURLWithPath: "/missing\($0)") }, probe: probe)
        #expect(targets.isEmpty)
        #expect(counter.n == OpenPaths.maxProbed)
    }

    @Test func theRootAndNothingAtAllAreHandledWithoutCrashing() {
        #expect(OpenPaths.classify([], probe: probe()).isEmpty)
        #expect(OpenPaths.classify(urls("/"), probe: probe(folders: ["/"])) == [OpenTarget(folder: PathUtil.url("/"))])
    }

    @Test func theDisksOwnSpellingIsWhatOpens() throws {
        let base = URL(fileURLWithPath: "/private/tmp/se-R1-spelling-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: base.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let lower = base.appendingPathComponent("downloads")
        // only a case-insensitive volume (the usual one) answers to the wrong case at all
        guard FileManager.default.fileExists(atPath: lower.path) else { return }
        #expect(OpenPaths.classify([lower]).map(\.folder.path) == [base.appendingPathComponent("Downloads").path])
    }

    @Test func theRealDiskResolvesLinksAndFindsFoldersAndFiles() throws {
        let base = URL(fileURLWithPath: "/private/tmp/se-R1-openpaths-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: base.appendingPathComponent("Folder"), withIntermediateDirectories: true)
        try "x".write(to: base.appendingPathComponent("Folder/file.txt"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(atPath: base.appendingPathComponent("link").path, withDestinationPath: "Folder")
        defer { try? fm.removeItem(at: base) }

        let targets = OpenPaths.classify([
            base.appendingPathComponent("Folder"), base.appendingPathComponent("link"), base.appendingPathComponent("Folder/file.txt"),
            base.appendingPathComponent("missing"),
        ])
        // the link and the folder are one tab; the file is its folder with it selected
        #expect(targets.map(\.folder.path) == [base.appendingPathComponent("Folder").path, base.appendingPathComponent("Folder").path])
        #expect(targets.map(\.select?.path) == [nil, base.appendingPathComponent("Folder/file.txt").path])
    }
}

@Suite("Open from outside: waiting for the launch")
struct OpenQueueTests {
    private func t(_ path: String) -> OpenTarget { OpenTarget(folder: PathUtil.url(path)) }

    @Test func nothingOpensBeforeTheAppIsReadyThenEverythingDoesInOrder() {
        var queue = OpenQueue()
        #expect(queue.submit([t("/a")]).isEmpty)
        #expect(queue.submit([t("/b"), t("/c")]).isEmpty)
        #expect(queue.pending.count == 3)
        #expect(queue.markReady() == [t("/a"), t("/b"), t("/c")])
        #expect(queue.pending.isEmpty && queue.isReady)
    }

    @Test func onceReadyEverythingGoesThroughAtOnce() {
        var queue = OpenQueue()
        _ = queue.markReady()
        #expect(queue.submit([t("/a"), t("/b")]) == [t("/a"), t("/b")])
        #expect(queue.submit([]).isEmpty)
    }

    @Test func theQueueDoesNotGrowWithoutEnd() {
        var queue = OpenQueue()
        for i in 0..<100 { _ = queue.submit([t("/f\(i)")]) }
        #expect(queue.pending.count == OpenPaths.maxOpen)
        let opened = queue.markReady()
        #expect(opened.first == t("/f0") && opened.last == t("/f29"), "the first ones win")
    }
}
