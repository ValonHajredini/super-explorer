import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Settings and environment")
struct SettingsAndEnvironmentTests {
    private func tempRoot() -> URL {
        URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("se-settings-\(UUID().uuidString)")
    }

    struct UI: Codable, Equatable { var previewWidth: Int; var names: [String] }

    @Test func roundTripsPerNamespaceAndSurvivesAFreshStore() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SettingsStore(userData: root)
        #expect(store.get("ui", fallback: UI(previewWidth: 440, names: [])) == UI(previewWidth: 440, names: []))
        try store.set("ui", UI(previewWidth: 300, names: ["a"]))
        try store.set("other", [1, 2, 3])
        // a second store over the same folder sees it (windows share the files, nothing is cached)
        let again = SettingsStore(userData: root)
        #expect(again.get("ui", as: UI.self) == UI(previewWidth: 300, names: ["a"]))
        #expect(again.get("other", as: [Int].self) == [1, 2, 3])
        #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("settings/ui.json").path))
        try store.remove("ui")
        #expect(again.get("ui", as: UI.self) == nil)
    }

    @Test func badNamespacesAreRefused() {
        let store = SettingsStore(userData: tempRoot())
        #expect(throws: (any Error).self) { try store.set("../escape", 1) }
        #expect(throws: (any Error).self) { try store.set("", 1) }
        #expect(throws: (any Error).self) { try store.set(".hidden", 1) }
    }

    @Test func corruptFilesFallBack() throws {
        let root = tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = SettingsStore(userData: root)
        try FileManager.default.createDirectory(at: store.directory, withIntermediateDirectories: true)
        try Data("{ not json".utf8).write(to: store.directory.appendingPathComponent("ui.json"))
        #expect(store.get("ui", fallback: 7) == 7)
    }

    @Test func environmentVariables() {
        let real = URL(fileURLWithPath: "/Users/real", isDirectory: true)
        let plain = AppEnvironment(env: [:], realHome: real)
        #expect(plain.home == PathUtil.url("/Users/real") && plain.startPath == plain.home)
        #expect(plain.userData.path == "/Users/real/Library/Application Support/Super Explorer")
        #expect(plain.appearance == nil && !plain.isE2E && plain.e2eSocketPath == nil)

        let env = AppEnvironment(
            env: [
                "SE_START_PATH": "/private/tmp/x/", "SE_HOME": "/private/tmp/home", "SE_USER_DATA": "/private/tmp/ud",
                "SE_APPEARANCE": "dark", "SE_E2E": "1", "SE_E2E_SOCKET": "/private/tmp/s.sock",
            ], realHome: real)
        #expect(env.startPath == PathUtil.url("/private/tmp/x"))
        #expect(env.home == PathUtil.url("/private/tmp/home") && env.userData == PathUtil.url("/private/tmp/ud"))
        #expect(env.appearance == .dark && env.isE2E && env.e2eSocketPath == "/private/tmp/s.sock")
        #expect(AppEnvironment(env: ["SE_APPEARANCE": "sepia"], realHome: real).appearance == nil)
    }

    @Test func watchStartDelayIsAnE2EOnlySeam() {
        let real = URL(fileURLWithPath: "/Users/real", isDirectory: true)
        #expect(AppEnvironment(env: [:], realHome: real).watchStartDelayMilliseconds == 0)
        #expect(AppEnvironment(env: ["SE_E2E": "1", "SE_WATCH_START_DELAY_MS": "1500"], realHome: real).watchStartDelayMilliseconds == 1500)
        // outside e2e the variable is ignored: a stray export must never make a real user's list go stale
        #expect(AppEnvironment(env: ["SE_WATCH_START_DELAY_MS": "1500"], realHome: real).watchStartDelayMilliseconds == 0)
        #expect(AppEnvironment(env: ["SE_E2E": "1", "SE_WATCH_START_DELAY_MS": "-5"], realHome: real).watchStartDelayMilliseconds == 0)
        #expect(AppEnvironment(env: ["SE_E2E": "1", "SE_WATCH_START_DELAY_MS": "soon"], realHome: real).watchStartDelayMilliseconds == 0)
    }

    @Test func favoritesAreHomeDesktopDocumentsDownloadsApplications() {
        let favs = FavoriteSpec.defaults(home: PathUtil.url("/private/tmp/fix-home"))
        #expect(favs.map(\.title) == ["fix-home", "Desktop", "Documents", "Downloads", "Applications"])
        #expect(favs[2].url == PathUtil.url("/private/tmp/fix-home/Documents"))
        #expect(favs[4].url == PathUtil.url("/Applications"))
    }

    @Test func normalizingNeverRewritesPrivatePrefixes() throws {
        // `standardizedFileURL` turns /private/tmp/x into /tmp/x when it exists; a model path must stay what it was said to be
        let dir = "/private/tmp/se-norm-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        #expect(PathUtil.url(dir).path == dir)
        #expect(PathUtil.url(dir + "/../" + (dir as NSString).lastPathComponent).path == dir)
        #expect(PathUtil.normalize("/a/./b//c/../d/") == "/a/b/d")
        #expect(PathUtil.normalize("/..") == "/")
    }

    /// A path that looks normal is not taken apart (X28): the look must say yes to exactly those paths that come out as they went in.
    @Test func aLookSaysWhetherAPathIsNormal() {
        func takenApart(_ path: String) -> String {
            var parts: [String] = []
            for part in path.components(separatedBy: "/") where !part.isEmpty && part != "." {
                if part == ".." { _ = parts.popLast() } else { parts.append(part) }
            }
            return "/" + parts.joined(separator: "/")
        }
        let parts = ["", ".", "..", "...", "a", ".a", "a.", "..a", "a..", "Caf\u{E9}", "Cafe\u{301}", "\u{1F4C1} x", " "]
        for first in parts {
            for second in parts {
                for third in parts {
                    for path in ["/\(first)", "\(first)/\(second)", "/\(first)/\(second)", "/\(first)/\(second)/\(third)", "/\(first)/\(second)/\(third)/"] {
                        #expect(Array(PathUtil.normalize(path).utf8) == Array(takenApart(path).utf8), "\(path)")
                    }
                }
            }
        }
        for (path, parent) in [("/a/b/c.txt", "/a/b"), ("/a", "/"), ("/", "/"), ("/a/b/", "/a"), ("/a/../b/c", "/b"), ("/Caf\u{E9}/x", "/Caf\u{E9}")] {
            #expect(URL(fileURLWithPath: path, isDirectory: false).parentFolder.path == parent, "\(path)")
            #expect(URL(fileURLWithPath: path, isDirectory: true).parentFolder == PathUtil.url(parent) || parent == "/", "\(path)")
        }
    }

    @Test func realPathResolvesSymlinksTheWayFSEventsReportsThem() throws {
        // /tmp is a symlink to /private/tmp; `resolvingSymlinksInPath()` would answer /tmp again
        let dir = "/private/tmp/se-real-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let viaLink = PathUtil.url(dir.replacingOccurrences(of: "/private/tmp", with: "/tmp"))
        #expect(viaLink.realPath == dir)
        #expect(PathUtil.url(dir).realPath == dir)
        #expect(PathUtil.url("/private/tmp/se-no-such-\(UUID().uuidString)").realPath.hasPrefix("/private/tmp/se-no-such-"))
    }

    @Test func pathHelpers() {
        #expect(PathUtil.url("/a/b/../c/") == PathUtil.url("/a/c"))
        #expect(PathUtil.url("/").isFilesystemRoot && PathUtil.url("/").parentFolder == PathUtil.url("/"))
        #expect(PathUtil.url("/a/b").parentFolder == PathUtil.url("/a"))
        #expect(PathUtil.isInside(PathUtil.url("/a/b/c"), of: PathUtil.url("/a")))
        #expect(!PathUtil.isInside(PathUtil.url("/ab/c"), of: PathUtil.url("/a")))  // not a name prefix
        #expect(!PathUtil.isInside(PathUtil.url("/a"), of: PathUtil.url("/a")))
        #expect(PathUtil.folderTitle(PathUtil.url("/")) == "Macintosh HD" && PathUtil.folderTitle(PathUtil.url("/a/b")) == "b")
    }
}
