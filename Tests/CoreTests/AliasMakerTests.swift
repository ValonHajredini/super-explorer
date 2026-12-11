import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Make Alias")
struct AliasMakerTests {
    static func folder() throws -> URL {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("se-alias-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // the path the file system reports (`/private/var/…`), which is what a resolved alias answers with
        guard let real = realpath(url.path, nil) else { return url.fileNormalized }
        defer { free(real) }
        return URL(fileURLWithPath: String(cString: real), isDirectory: true).fileNormalized
    }

    @Test func namesAreFinders() {
        #expect(AliasMaker.aliasName("report.pdf", n: 1) == "report.pdf alias")
        #expect(AliasMaker.aliasName("report.pdf", n: 2) == "report.pdf alias 2")
        #expect(AliasMaker.aliasName("Photos", n: 3) == "Photos alias 3")
    }

    @Test func anAliasOfAFileAndOfAFolderResolveToTheirOriginals() throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        let sub = dir.appendingPathComponent("Sub", isDirectory: true)
        try Data("a".utf8).write(to: file)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        let result = AliasMaker.makeAliases(of: [file, sub, file])  // the same item twice makes one alias
        #expect(result.failures.isEmpty)
        #expect(result.landed.map(\.lastPathComponent) == ["a.txt alias", "Sub alias"])
        #expect(result.items.allSatisfy { $0.from == nil })
        for alias in result.landed { #expect(FileLinks.hasAliasFlag(atPath: alias.path), "\(alias.lastPathComponent) is an alias file") }
        #expect(FileLinks.resolve(result.landed[0]) == .target(file.fileNormalized, .file))
        #expect(FileLinks.resolve(result.landed[1]) == .target(sub.fileNormalized, .folder))
        // the lister sees them as aliases
        let listed = try DirectoryLister.listSync(dir)
        #expect(Set(listed.filter(\.isAlias).map(\.name)) == ["a.txt alias", "Sub alias"])
    }

    @Test func aSecondAliasNeverOverwritesTheFirst() throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.txt")
        try Data("a".utf8).write(to: file)
        // a file that already has the alias's name is left alone
        let taken = dir.appendingPathComponent("a.txt alias")
        try Data("mine".utf8).write(to: taken)

        let first = AliasMaker.makeAliases(of: [file])
        let second = AliasMaker.makeAliases(of: [file])
        #expect(first.landed.map(\.lastPathComponent) == ["a.txt alias 2"])
        #expect(second.landed.map(\.lastPathComponent) == ["a.txt alias 3"])
        #expect(try Data(contentsOf: taken) == Data("mine".utf8))
    }

    @Test func anItemThatIsGoneIsAFailureNotACrash() throws {
        let dir = try Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let result = AliasMaker.makeAliases(of: [dir.appendingPathComponent("nowhere.txt")])
        #expect(result.items.isEmpty && result.failures.count == 1)
        #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    }
}
