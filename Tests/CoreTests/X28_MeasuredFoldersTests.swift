import Foundation
import SuperExplorerCore
import Testing

@Suite("X28 · Which measured folders a batch of changes concerns")
struct MeasuredFoldersTests {
    static func url(_ path: String) -> URL { PathUtil.url(path) }

    // MARK: the way up

    @Test func theWayUpIsReadFromTheText() {
        #expect(PathUtil.upwards(from: "/Users/me/Projects").map(String.init) == ["/Users/me/Projects", "/Users/me", "/Users", "/"])
        #expect(PathUtil.upwards(from: "/").map(String.init) == ["/"])
        #expect(PathUtil.upwards(from: "").map(String.init) == [])
        #expect(PathUtil.upwards(from: "name").map(String.init) == ["name"])
        // a name that begins with a combining accent makes "/" and the accent one character of a String: the slash still counts
        #expect(PathUtil.upwards(from: "/a/\u{301}b").map(String.init) == ["/a/\u{301}b", "/a", "/"])
        #expect(PathUtil.parent(of: "/a/b") == "/a")
        #expect(PathUtil.parent(of: "/a") == "/")
        #expect(PathUtil.parent(of: "/") == "/")
    }

    @Test func insideIsByWholeNames() {
        #expect(PathUtil.lies("/a/b", atOrBelow: ["/a/b"]))
        #expect(PathUtil.lies("/a/b/c/d", atOrBelow: ["/x", "/a/b"]))
        #expect(!PathUtil.lies("/a/bc", atOrBelow: ["/a/b"]))
        #expect(!PathUtil.lies("/a", atOrBelow: ["/a/b"]))
        #expect(PathUtil.lies("/a", atOrBelow: ["/"]))
        #expect(!PathUtil.lies("/a", atOrBelow: []))
    }

    // MARK: a batch

    @Test func manyChangesLeadToOneFolder() {
        let folders = MeasuredFolders()
        #expect(folders.nearest(above: ["/p/app/src"]).isEmpty, "nothing is measured")
        folders.insert(Self.url("/p/app"))
        folders.insert(Self.url("/p/app/node_modules"))
        folders.insert(Self.url("/other"))
        let changed = (0..<500).map { "/p/app/node_modules/package-\($0)/dist" } + ["/p/app/src", "/p/app/src/deep/er", "/elsewhere/x"]
        #expect(Set(folders.nearest(above: changed)) == [Self.url("/p/app/node_modules"), Self.url("/p/app")])
        #expect(folders.nearest(above: changed).count == 2, "each of them once")
        #expect(folders.nearest(above: ["/p/app"]) == [Self.url("/p/app")])
        #expect(folders.nearest(above: ["/p", "/", "/elsewhere"]).isEmpty)
        #expect(folders.nearest(above: ["/p/application"]).isEmpty, "a name that only begins alike")
    }

    /// The folder comes back as the app spells it, whatever form the disk reports the name in.
    @Test func theNameIsTheApps() {
        let folders = MeasuredFolders()
        let composed = Self.url("/p/Pr\u{E9}sentation")
        folders.insert(composed)
        #expect(folders.nearest(above: ["/p/Pre\u{301}sentation/a"]) == [composed])
    }

    @Test func whenTheSystemLostTrackEverythingInThereIsAsked() {
        let folders = MeasuredFolders()
        for path in ["/p", "/p/app", "/p/app/a", "/p/app/b/c", "/p/apple"] { folders.insert(Self.url(path)) }
        #expect(Set(folders.all(in: "/p/app")) == Set(["/p/app", "/p/app/a", "/p/app/b/c"].map(Self.url)))
        #expect(Set(folders.all(in: "/p/app/b")) == Set(["/p/app/b/c", "/p/app"].map(Self.url)), "a root that is not measured: the one above it")
        #expect(folders.all(in: "/q").isEmpty)
    }

    @Test func itCanBeCleanedUp() {
        let folders = MeasuredFolders()
        for i in 0..<100 { folders.insert(Self.url("/p/\(i)")) }
        #expect(folders.count == 100)
        folders.replace(with: [Self.url("/p/3"), Self.url("/p/4")])
        #expect(folders.count == 2)
        #expect(folders.nearest(above: ["/p/3/x", "/p/5/x"]) == [Self.url("/p/3")])
    }

    /// Random trees, compared with the plain way: for every change, up the folders until one is measured.
    @Test func theShortcutFindsWhatThePlainWayFinds() {
        var random = SystemRandomNumberGenerator()
        for _ in 0..<60 {
            func path() -> String { "/" + (0..<Int.random(in: 1...6, using: &random)).map { _ in "n\(Int.random(in: 0...3, using: &random))" }.joined(separator: "/") }
            let known = Set((0..<8).map { _ in path() }), changed = (0..<80).map { _ in path() }
            let folders = MeasuredFolders()
            for path in known { folders.insert(Self.url(path)) }
            var plain = Set<URL>()
            for place in changed {
                var folder = Self.url(place)
                while !known.contains(folder.path), !folder.isFilesystemRoot { folder = folder.parentFolder }
                if known.contains(folder.path) { plain.insert(folder) }
            }
            let found = folders.nearest(above: changed)
            #expect(Set(found) == plain && found.count == plain.count)
        }
    }

    // MARK: the scheduler takes them all at once

    private static func measured(_ paths: [String]) -> FolderSizeScheduler {
        var scheduler = FolderSizeScheduler()
        scheduler.setSelected(owner: "w", paths.map(url), now: 0)
        for t in 1...paths.count {
            for folder in scheduler.plan(now: Double(t)).start {
                scheduler.finished(folder, totals: FolderTotals(), now: Double(t) + 0.5)
            }
        }
        return scheduler
    }

    @Test func aBatchMarksWhatSingleChangesMark() {
        let paths = ["/p", "/p/a", "/p/a/b", "/p/c", "/q", "/q/r"]
        var one = Self.measured(paths), all = one
        #expect(one.results.count == paths.count)
        let changed = ["/p/a/b/x/y", "/p/a", "/q/r"].map(Self.url)
        for place in changed { one.invalidate(under: place, now: 50) }
        all.invalidate(under: changed, now: 50)
        #expect(one.results == all.results)
        #expect(Set(all.results.filter(\.value.isStale).keys) == Set(["/p", "/p/a", "/p/a/b", "/q", "/q/r"].map(Self.url)))
        let version = all.version
        all.invalidate(under: [URL](), now: 60)
        #expect(all.version == version, "no change, nothing marked")
    }

    @Test func manyFoldersAreForgottenAtOnce() {
        var scheduler = Self.measured(["/p", "/p/a", "/p/a/b", "/p/ab", "/q", "/q/r"])
        scheduler.forget(under: ["/p/a", "/q"].map(Self.url))
        #expect(Set(scheduler.results.keys) == Set(["/p", "/p/ab"].map(Self.url)))
    }

    /// What was 0.3 s of the main thread: an install below one of a dozen measured projects.
    @Test func anInstallCostsTheMainThreadNothing() {
        let projects = (0..<14).map { "/Users/me/Projects/project-\($0)" }
        var scheduler = Self.measured(projects)
        let folders = MeasuredFolders()
        for folder in scheduler.results.keys { folders.insert(folder) }
        let changed = (0..<4_000).map { "/Users/me/Projects/project-3/node_modules/package-\($0 / 20)/dist/esm/internal/part-\($0 % 20)" }
        let clock = ContinuousClock()
        var due: [URL] = []
        let onTheWatchersQueue = clock.measure { due = folders.nearest(above: changed) }
        let onTheMainThread = clock.measure { scheduler.invalidate(under: due, now: 100) }
        print("X28 4,000 changed folders: \(onTheWatchersQueue) on the watcher's queue, \(onTheMainThread) on the main thread")
        #expect(due == [Self.url(projects[3])])
        #expect(onTheMainThread < .milliseconds(10))
        #expect(onTheWatchersQueue < .milliseconds(500))
    }
}
