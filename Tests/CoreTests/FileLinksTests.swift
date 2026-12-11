import Foundation
import Testing

@testable import SuperExplorerCore

/// A real folder with a folder, a file, an app package, symlinks (good and broken) and Finder aliases (good and broken).
private struct LinkFixture {
    let root: URL
    let fm = FileManager.default

    init() throws {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("se-core-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        // `realpath`: what the system reports for a resolved link (`/var` is `/private/var`)
        root = URL(fileURLWithPath: tmp.realPath, isDirectory: true)
        try fm.createDirectory(at: root.appendingPathComponent("Real folder"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("Real.app"), withIntermediateDirectories: true)
        try Data("hi".utf8).write(to: root.appendingPathComponent("target.txt"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("Folder link"), withDestinationURL: root.appendingPathComponent("Real folder"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("File link.txt"), withDestinationURL: root.appendingPathComponent("target.txt"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("App link"), withDestinationURL: root.appendingPathComponent("Real.app"))
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("Broken link").path, withDestinationPath: "nowhere")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("Relative link").path, withDestinationPath: "Real folder")
        try fm.createSymbolicLink(at: root.appendingPathComponent("Link to link"), withDestinationURL: root.appendingPathComponent("Folder link"))
        try alias("Folder alias", to: "Real folder")
        try alias("File alias", to: "target.txt")
        try alias("Alias to symlink", to: "Folder link")
        try alias("Alias to alias", to: "Folder alias")
    }

    func alias(_ name: String, to target: String) throws {
        let data = try root.appendingPathComponent(target).bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(data, to: root.appendingPathComponent(name))
    }

    /// Normalised like every URL the app keeps (a plain `appendingPathComponent` of a folder grows a trailing slash).
    func url(_ name: String) -> URL { root.appendingPathComponent(name).fileNormalized }
    func cleanUp() { try? fm.removeItem(at: root) }
}

@Suite("Aliases and symbolic links")
struct FileLinksTests {
    @Test func symlinksAndAliasesAreLinks_theRestIsNot() throws {
        let fx = try LinkFixture()
        defer { fx.cleanUp() }
        for name in ["Folder link", "File link.txt", "Broken link", "Folder alias", "File alias"] {
            #expect(FileLinks.isLink(atPath: fx.url(name).path), "\(name) is a link")
        }
        for name in ["Real folder", "target.txt", "Real.app", "missing"] {
            #expect(!FileLinks.isLink(atPath: fx.url(name).path), "\(name) is not a link")
        }
        #expect(FileLinks.hasAliasFlag(atPath: fx.url("Folder alias").path))
        #expect(!FileLinks.hasAliasFlag(atPath: fx.url("target.txt").path))
        #expect(!FileLinks.hasAliasFlag(atPath: fx.url("Folder link").path), "a symlink has no Finder flag")
    }

    @Test func aLinkToAFolderLeadsToTheFolder() throws {
        let fx = try LinkFixture()
        defer { fx.cleanUp() }
        for name in ["Folder link", "Relative link", "Link to link", "Folder alias", "Alias to symlink", "Alias to alias"] {
            #expect(FileLinks.resolve(fx.url(name)) == .target(fx.url("Real folder"), .folder), "\(name)")
        }
    }

    @Test func aLinkToAFileLeadsToTheFile() throws {
        let fx = try LinkFixture()
        defer { fx.cleanUp() }
        #expect(FileLinks.resolve(fx.url("File link.txt")) == .target(fx.url("target.txt"), .file))
        #expect(FileLinks.resolve(fx.url("File alias")) == .target(fx.url("target.txt"), .file))
    }

    @Test func aLinkToAnAppIsAPackageNotAFolder() throws {
        let fx = try LinkFixture()
        defer { fx.cleanUp() }
        #expect(FileLinks.resolve(fx.url("App link")) == .target(fx.url("Real.app"), .package))
    }

    @Test func aLinkWhoseOriginalIsGoneIsBroken() throws {
        let fx = try LinkFixture()
        defer { fx.cleanUp() }
        #expect(FileLinks.resolve(fx.url("Broken link")) == .broken)
        // delete what the aliases point at: they break too, symlinks and Finder aliases alike
        try fx.fm.removeItem(at: fx.url("target.txt"))
        try fx.fm.removeItem(at: fx.url("Real folder"))
        #expect(FileLinks.resolve(fx.url("File alias")) == .broken)
        #expect(FileLinks.resolve(fx.url("File link.txt")) == .broken)
        #expect(FileLinks.resolve(fx.url("Folder alias")) == .broken)
        #expect(FileLinks.resolve(fx.url("Alias to alias")) == .broken)
    }

    @Test func aLinkLoopIsBrokenNotAnEndlessLoop() throws {
        let fx = try LinkFixture()
        defer { fx.cleanUp() }
        try fx.fm.createSymbolicLink(atPath: fx.url("loop-a").path, withDestinationPath: "loop-b")
        try fx.fm.createSymbolicLink(atPath: fx.url("loop-b").path, withDestinationPath: "loop-a")
        #expect(FileLinks.resolve(fx.url("loop-a")) == .broken)
    }

    @Test func anAliasLoopIsBrokenNotAnEndlessLoop() throws {
        let fx = try LinkFixture()
        defer { fx.cleanUp() }
        // "alias-b" points at "alias-a" (a plain file when the bookmark is made); "alias-a" then becomes an alias of "alias-b":
        // each leads to the other for ever
        try Data("x".utf8).write(to: fx.url("alias-a"))
        try fx.alias("alias-b", to: "alias-a")
        try fx.fm.removeItem(at: fx.url("alias-a"))
        try fx.alias("alias-a", to: "alias-b")
        #expect(FileLinks.isLink(atPath: fx.url("alias-a").path) && FileLinks.isLink(atPath: fx.url("alias-b").path))
        #expect(FileLinks.resolve(fx.url("alias-a")) == .broken)
        // and a symbolic link into the loop as well
        try fx.fm.createSymbolicLink(atPath: fx.url("into-loop").path, withDestinationPath: "alias-a")
        #expect(FileLinks.resolve(fx.url("into-loop")) == .broken)
    }

    @Test func aPlainFileIsNotALink() throws {
        let fx = try LinkFixture()
        defer { fx.cleanUp() }
        #expect(FileLinks.resolve(fx.url("target.txt")) == .notALink)
        #expect(FileLinks.resolve(fx.url("Real folder")) == .notALink)
        #expect(FileLinks.resolve(fx.url("missing")) == .notALink)
    }

    @Test func theListingKnowsLinksAndCallsThemAlias() throws {
        let fx = try LinkFixture()
        defer { fx.cleanUp() }
        let byName = Dictionary(uniqueKeysWithValues: try DirectoryLister.listSync(fx.root).map { ($0.name, $0) })
        for name in ["Folder link", "File link.txt", "Broken link", "App link", "Folder alias", "File alias"] {
            let entry = try #require(byName[name])
            #expect(entry.isLink && entry.kind == "Alias", "\(name): kind \(entry.kind)")
            #expect(entry.hasPathIcon, "a link's icon comes per path: that is where the arrow is")
        }
        #expect(byName["Folder link"]?.isSymlink == true && byName["Folder link"]?.isAlias == false)
        #expect(byName["Folder alias"]?.isAlias == true && byName["Folder alias"]?.isSymlink == false)
        // a link to a folder is entered like a folder; a Finder alias is a file the open step resolves
        #expect(byName["Folder link"]?.isDirectory == true)
        for name in ["Real folder", "target.txt", "Real.app"] {
            #expect(byName[name]?.isLink == false)
        }
        #expect(byName["target.txt"]?.hasPathIcon == false, "an ordinary file shares the icon of its type")
        #expect(byName["Real folder"]?.kind == "Folder")
    }
}

@Suite("What Open does with a selection")
struct OpenPlanTests {
    private func entry(_ name: String, folder: Bool = false, link: Bool = false, package: Bool = false) -> FileEntry {
        FileEntry(url: URL(fileURLWithPath: "/x/\(name)"), isDirectory: folder, isPackage: package, isSymlink: link)
    }

    private func plan(_ entries: [FileEntry], _ resolution: FileLinks.Resolution = .notALink) -> [OpenStep] {
        OpenPlan.steps(for: entries, resolve: { _ in resolution })
    }

    @Test func oneFolderIsEntered() {
        #expect(plan([entry("Alpha", folder: true)]) == [.enter(URL(fileURLWithPath: "/x/Alpha"))])
    }

    @Test func filesAndPackagesAreOpenedAndFoldersAmongThemAreLeftOut() {
        let steps = plan([entry("a.txt"), entry("Alpha", folder: true), entry("Foo.app", package: true)])
        #expect(steps == [.open(URL(fileURLWithPath: "/x/a.txt")), .open(URL(fileURLWithPath: "/x/Foo.app"))])
    }

    @Test func aLinkToAFolderEntersTheOriginal() {
        let original = URL(fileURLWithPath: "/real/Folder")
        #expect(plan([entry("Folder link", folder: true, link: true)], .target(original, .folder)) == [.enter(original)])
    }

    @Test func aLinkToAFileOrAnAppOpensTheOriginal() {
        let file = URL(fileURLWithPath: "/real/a.txt")
        #expect(plan([entry("a link", link: true)], .target(file, .file)) == [.open(file)])
        let app = URL(fileURLWithPath: "/Applications/Safari.app")
        #expect(plan([entry("Safari", folder: true, link: true)], .target(app, .package)) == [.open(app)])
    }

    @Test func aBrokenLinkSaysSo() {
        let link = entry("Broken link", link: true)
        #expect(plan([link], .broken) == [.broken(name: "Broken link", url: link.url)])
        // beside other files it does not stop them
        #expect(plan([entry("a.txt"), link], .broken) == [.open(URL(fileURLWithPath: "/x/a.txt")), .broken(name: "Broken link", url: link.url)])
    }

    @Test func nothingSelectedDoesNothing() {
        #expect(plan([]).isEmpty)
    }
}
