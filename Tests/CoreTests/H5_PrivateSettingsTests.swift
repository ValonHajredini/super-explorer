import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("H5 · Settings are the owner's alone")
struct H5_PrivateSettingsTests {
    static func mode(_ url: URL) -> Int {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    static func root() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("se-core-private-\(UUID().uuidString.prefix(8))", isDirectory: true)
    }

    @Test("a written setting and its folder are closed to everybody else")
    func written() throws {
        let root = Self.root()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SettingsStore(userData: root)
        try store.set("session", ["/Users/demo/Secret"])
        try store.set("session", ["/Users/demo/Other"])  // an atomic replace keeps it closed
        #expect(Self.mode(store.directory) == 0o700)
        #expect(Self.mode(try store.file("session")) == 0o600)
    }

    @Test("what an earlier version left open is closed, and a link is not followed")
    func earlier() throws {
        let root = Self.root(), outside = Self.root()
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: outside)
        }
        let store = SettingsStore(userData: root)
        let open: [FileAttributeKey: Any] = [.posixPermissions: 0o755]
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true, attributes: open)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true, attributes: open)
        let old = store.directory.appendingPathComponent("favorites.json")
        let target = outside.appendingPathComponent("not-ours.json")
        for file in [old, target] {
            #expect(FileManager.default.createFile(atPath: file.path, contents: Data("[]".utf8), attributes: [.posixPermissions: 0o644]))
        }
        try FileManager.default.createSymbolicLink(at: store.directory.appendingPathComponent("linked.json"), withDestinationURL: target)

        store.closeToOthers()

        #expect(Self.mode(root) == 0o700)
        #expect(Self.mode(store.directory) == 0o700)
        #expect(Self.mode(old) == 0o600)
        #expect(Self.mode(target) == 0o644)
        #expect(store.get("favorites", as: [String].self) == [])
    }
}
