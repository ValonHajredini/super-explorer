import Foundation
import Testing

@testable import SuperExplorerCore

/// X19 · Updates: the swap at quit leaves a working app at the original path whatever fails.
@Suite("Updates · the swap")
struct UpdatesSwapTests {
    struct Bench {
        let root: URL
        var apps: URL { root.appendingPathComponent("Apps") }
        var trash: URL { root.appendingPathComponent("Trash") }
        var app: URL { apps.appendingPathComponent("Super Explorer.app") }
        var staged: URL { apps.appendingPathComponent(UpdateStaging.name(pid: 4242)) }
        func version(at url: URL) -> String? { try? String(contentsOf: url.appendingPathComponent("Contents/version.txt"), encoding: .utf8) }
        func delete() {
            // a test may have made a folder read-only
            for folder in [apps, root] { chmod(folder.path, 0o755) }
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func makeBench() throws -> Bench {
        let bench = Bench(root: URL(fileURLWithPath: "/private/tmp/se-swap-test-\(UUID().uuidString.prefix(8))", isDirectory: true))
        let fm = FileManager.default
        for app in [bench.app, bench.staged] { try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true) }
        try "old".write(to: bench.app.appendingPathComponent("Contents/version.txt"), atomically: true, encoding: .utf8)
        try "new".write(to: bench.staged.appendingPathComponent("Contents/version.txt"), atomically: true, encoding: .utf8)
        return bench
    }

    private func trashContents(_ bench: Bench) -> [String] { ((try? FileManager.default.contentsOfDirectory(atPath: bench.trash.path)) ?? []).sorted() }

    @Test func theNewVersionTakesTheOldOnesPlaceAndTheOldGoesToTheTrash() throws {
        let bench = try makeBench()
        defer { bench.delete() }
        let record = bench.root.appendingPathComponent("relaunch.json")
        let result = UpdateSwap.perform(
            staged: bench.staged, running: bench.app, trasher: .folder(bench.trash), relaunch: .after(pid: 4242), testRecord: record)
        #expect(result == .replaced)
        #expect(bench.version(at: bench.app) == "new")
        #expect(trashContents(bench) == ["Super Explorer.app"])
        #expect(bench.version(at: bench.trash.appendingPathComponent("Super Explorer.app")) == "old")
        #expect(!FileManager.default.fileExists(atPath: bench.staged.path))
        let written = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: record)) as? [String: Any])
        #expect(written["path"] as? String == bench.app.path)
        #expect(written["pid"] as? Int == 4242)
    }

    @Test func noRelaunchWritesNothing() throws {
        let bench = try makeBench()
        defer { bench.delete() }
        let record = bench.root.appendingPathComponent("relaunch.json")
        #expect(UpdateSwap.perform(staged: bench.staged, running: bench.app, trasher: .folder(bench.trash), relaunch: .none, testRecord: record) == .replaced)
        #expect(!FileManager.default.fileExists(atPath: record.path))
    }

    @Test func aCopyThatVanishedChangesNothing() throws {
        let bench = try makeBench()
        defer { bench.delete() }
        try FileManager.default.removeItem(at: bench.staged)
        #expect(UpdateSwap.perform(staged: bench.staged, running: bench.app, trasher: .folder(bench.trash), relaunch: .none, testRecord: nil) == .nothingToDo)
        #expect(bench.version(at: bench.app) == "old")
        #expect(trashContents(bench).isEmpty)
    }

    @Test func anOldAppThatCannotBeTrashedStaysAndTheHiddenCopyGoes() throws {
        let bench = try makeBench()
        defer { bench.delete() }
        struct Refused: Error {}
        let result = UpdateSwap.perform(
            staged: bench.staged, running: bench.app, trasher: Trasher { _ in throw Refused() }, relaunch: .after(pid: 1), testRecord: nil)
        guard case .failed = result else { Issue.record("expected a failure, got \(result)"); return }
        #expect(bench.version(at: bench.app) == "old", "the running app is still where it was")
        #expect(!FileManager.default.fileExists(atPath: bench.staged.path), "no leftover")
    }

    /// The new copy cannot be renamed into place (its folder is read-only: a rename OUT of it fails) — the old app, already in the Trash, comes back.
    @Test func aRenameThatFailsPutsTheOldAppBack() throws {
        let bench = try makeBench()
        defer { bench.delete() }
        let elsewhere = bench.root.appendingPathComponent("Locked", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let staged = elsewhere.appendingPathComponent("new.app")
        try FileManager.default.moveItem(at: bench.staged, to: staged)
        chmod(elsewhere.path, 0o555)
        defer { chmod(elsewhere.path, 0o755) }
        let result = UpdateSwap.perform(staged: staged, running: bench.app, trasher: .folder(bench.trash), relaunch: .after(pid: 1), testRecord: nil)
        guard case .failed = result else { Issue.record("expected a failure, got \(result)"); return }
        #expect(bench.version(at: bench.app) == "old", "the old app is back at its path")
        #expect(trashContents(bench).isEmpty, "and no longer in the Trash")
    }

    /// The Trash did not say where the old app went and the rename failed: the hidden new copy is the only app left, so it is kept.
    @Test func whenTheOldAppCannotBeFoundAgainTheNewCopyIsKept() throws {
        let bench = try makeBench()
        defer { bench.delete() }
        let elsewhere = bench.root.appendingPathComponent("Locked", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        let staged = elsewhere.appendingPathComponent("new.app")
        try FileManager.default.moveItem(at: bench.staged, to: staged)
        chmod(elsewhere.path, 0o555)
        defer { chmod(elsewhere.path, 0o755) }
        let silent = Trasher { url in
            try FileManager.default.createDirectory(at: bench.trash, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: url, to: bench.trash.appendingPathComponent("gone.app"))
            return nil
        }
        let result = UpdateSwap.perform(staged: staged, running: bench.app, trasher: silent, relaunch: .none, testRecord: nil)
        guard case .failed = result else { Issue.record("expected a failure, got \(result)"); return }
        #expect(FileManager.default.fileExists(atPath: staged.path), "the new copy was not thrown away")
    }
}
