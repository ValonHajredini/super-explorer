import Foundation
import Observation
import Testing

@testable import SuperExplorerCore

/// X28 · what folders hold for the launcher's "show when" conditions: read when somebody needs to know, remembered, and never the
/// start of a loop — however many folders were visited and however many bars show different ones.
@Suite("X28 · What folders hold, for the launcher bars")
@MainActor
struct LauncherFitsTests {
    /// Folders in memory, and how often each was read.
    final class Disk: Sendable {
        private struct State {
            var names: [String: [String]] = [:]
            var reads: [String: Int] = [:]
            var held = false
        }
        private let state = Mutexed(State())

        func set(_ path: String, _ names: [String]) { state.with { $0.names[path] = names } }
        func reads(of path: String) -> Int { state.with { $0.reads[path] ?? 0 } }
        var total: Int { state.with { $0.reads.values.reduce(0, +) } }
        /// While held, a read that has begun does not come back.
        func hold(_ on: Bool) { state.with { $0.held = on } }

        func read(_ folder: URL, _ patterns: Set<String>) async -> Set<String> {
            let names = state.with { state in
                state.reads[folder.path, default: 0] += 1
                return state.names[folder.path] ?? []
            }
            repeat { try? await Task.sleep(for: .microseconds(50)) } while state.with({ $0.held })
            return LauncherGlob.matched(patterns: Array(patterns), names: names)
        }
    }

    final class Mutexed<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value
        init(_ value: Value) { self.value = value }
        func with<T>(_ body: (inout Value) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            return body(&value)
        }
    }

    /// What a launcher bar does: it follows the answers of the folder it shows, asks for what it needs, and counts how often it ran.
    @MainActor
    final class Bar {
        let fits: LauncherFits
        var patterns: Set<String>
        private(set) var folder: URL
        private(set) var fit: LauncherFolderFit?
        private(set) var runs = 0
        private(set) var shows: Set<String> = []

        init(_ fits: LauncherFits, _ path: String, patterns: Set<String>) {
            self.fits = fits
            self.patterns = patterns
            folder = URL(fileURLWithPath: path, isDirectory: true)
            run()
        }

        func go(to path: String) {
            folder = URL(fileURLWithPath: path, isDirectory: true)
            run()
        }

        func run() {
            withObservationTracking {
                runs += 1
                let now = fits.fit(for: folder)
                shows = now.matched
                let moved = fit !== now
                fit = now
                fits.want(patterns, in: now)
                if moved, now.covers(patterns) { fits.readAgain(now) }
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in self?.run() }
            }
        }
    }

    static let xcode: Set<String> = ["*.xcodeproj", "Package.swift"]

    /// Let everything that is under way finish (reads, the observers' next turns): until nothing has been read for a while.
    func settle(_ disk: Disk, quietFor milliseconds: Int = 20) async {
        var last = -1
        while last != disk.total {
            last = disk.total
            try? await Task.sleep(for: .milliseconds(milliseconds))
        }
    }

    @Test("Two bars on screen and far more folders visited than are remembered: nothing is read again for ever")
    func noLoop() async {
        let disk = Disk()
        disk.set("/app", ["Package.swift"])
        disk.set("/site", ["package.json"])
        let fits = LauncherFits(capacity: 8, pause: .zero, read: disk.read)
        let app = Bar(fits, "/app", patterns: Self.xcode)
        let site = Bar(fits, "/site", patterns: Self.xcode)
        let walker = Bar(fits, "/walk/0", patterns: Self.xcode)
        await settle(disk)
        for i in 1...100 {
            walker.go(to: "/walk/\(i)")
            await settle(disk, quietFor: 2)
        }
        await settle(disk)
        #expect(app.shows == ["Package.swift"] && site.shows == [])
        #expect(disk.reads(of: "/app") == 1, "the folder on screen was read \(disk.reads(of: "/app")) times")
        #expect(disk.reads(of: "/site") == 1)
        #expect(disk.total == 103)

        let quiet = (disk.total, app.runs, site.runs, walker.runs)
        try? await Task.sleep(for: .milliseconds(300))
        #expect((disk.total, app.runs, site.runs, walker.runs) == quiet, "something still runs although nothing changed")
    }

    @Test("A bar hears of its own folder only")
    func onlyItsOwn() async {
        let disk = Disk()
        disk.set("/app", ["Package.swift"])
        let fits = LauncherFits(capacity: 8, pause: .zero, read: disk.read)
        let app = Bar(fits, "/app", patterns: Self.xcode)
        await settle(disk)
        let runs = app.runs
        for i in 0..<20 {
            disk.set("/other/\(i)", ["Package.swift"])
            _ = Bar(fits, "/other/\(i)", patterns: Self.xcode)
        }
        await settle(disk)
        #expect(app.runs == runs)
    }

    @Test("Everybody who asks about a folder gets the same answer, also one that fell out of the remembered ones while a bar shows it")
    func oneAnswer() async {
        let disk = Disk()
        disk.set("/app", ["App.xcodeproj"])
        let fits = LauncherFits(capacity: 3, pause: .zero, read: disk.read)
        let bar = Bar(fits, "/app", patterns: Self.xcode)
        await settle(disk)
        for i in 0..<20 { _ = fits.fit(for: URL(fileURLWithPath: "/walk/\(i)", isDirectory: true)) }
        // the ⌥1…⌥9 commands ask by folder
        let asked = fits.fit(for: URL(fileURLWithPath: "/app", isDirectory: true))
        #expect(asked === bar.fit)
        #expect(asked.matched == ["*.xcodeproj"])
    }

    @Test("A folder nobody shows is forgotten, the ones visited last are not")
    func forgetting() async {
        let disk = Disk()
        let fits = LauncherFits(capacity: 3, pause: .zero, read: disk.read)
        weak var first: LauncherFolderFit?
        do {
            let fit = fits.fit(for: URL(fileURLWithPath: "/walk/0", isDirectory: true))
            fits.want(["a"], in: fit)
            first = fit
        }
        await settle(disk)
        #expect(first != nil)
        for i in 1...3 { _ = fits.fit(for: URL(fileURLWithPath: "/walk/\(i)", isDirectory: true)) }
        #expect(first == nil, "three others were visited since")
        // …and coming back to one that is remembered needs no wait
        weak let second = fits.fit(for: URL(fileURLWithPath: "/walk/2", isDirectory: true))
        _ = fits.fit(for: URL(fileURLWithPath: "/walk/4", isDirectory: true))
        _ = fits.fit(for: URL(fileURLWithPath: "/walk/5", isDirectory: true))
        #expect(second != nil, "it was looked at after 3")
    }

    @Test("A folder that cannot be read, or holds nothing that is asked about, is not asked again and again")
    func nothingThere() async {
        let disk = Disk()
        let fits = LauncherFits(pause: .zero, read: disk.read)
        let bar = Bar(fits, "/gone", patterns: Self.xcode)
        await settle(disk)
        #expect(disk.total == 1)
        #expect(bar.fit?.covers(Self.xcode) == true)
        #expect(bar.shows.isEmpty)
        bar.run()
        await settle(disk)
        #expect(disk.total == 1)
    }

    @Test("A new condition is checked together with the old ones; one that was checked is not read for again")
    func newConditions() async {
        let disk = Disk()
        disk.set("/app", ["Package.swift", "package.json"])
        let fits = LauncherFits(pause: .seconds(60), read: disk.read)
        let fit = fits.fit(for: URL(fileURLWithPath: "/app", isDirectory: true))
        disk.hold(true)
        fits.want(["Package.swift"], in: fit)
        await settle(disk)
        #expect(disk.total == 1 && fit.evaluated.isEmpty)
        // …and while that is being read, another one: it does not wait for the pause of a folder that keeps changing
        fits.want(["package.json"], in: fit)
        disk.hold(false)
        await settle(disk)
        #expect(fit.matched == ["Package.swift", "package.json"])
        #expect(disk.total == 2)
        fits.want(["package.json", "Package.swift"], in: fit)
        await settle(disk)
        #expect(disk.total == 2)
    }

    @Test("A folder that keeps changing is read at a walking pace, its old answer stands meanwhile, and the last change counts")
    func busyFolder() async throws {
        let disk = Disk()
        disk.set("/app", ["Package.swift"])
        let fits = LauncherFits(pause: .milliseconds(120), read: disk.read)
        let bar = Bar(fits, "/app", patterns: Self.xcode)
        await settle(disk)
        #expect(disk.total == 1)
        // three hundred changes in a row
        for _ in 0..<300 {
            fits.readAgain(try #require(bar.fit))
            #expect(bar.shows == ["Package.swift"])
            await Task.yield()
        }
        #expect(disk.total <= 3, "read \(disk.total) times for one burst")
        disk.set("/app", ["App.xcodeproj"])
        fits.readAgain(try #require(bar.fit))
        for _ in 0..<200 where bar.shows != ["*.xcodeproj"] { try await Task.sleep(for: .milliseconds(10)) }
        #expect(bar.shows == ["*.xcodeproj"])
        let total = disk.total
        try await Task.sleep(for: .milliseconds(300))
        #expect(disk.total == total, "and then it is left alone")
    }
}
