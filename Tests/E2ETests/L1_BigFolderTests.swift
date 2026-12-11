import Darwin
import E2EKit
import Foundation
import Testing

/// L1 — "a 100,000-file folder shows its first rows in well under a second and scrolls without a hitch". The folder is real
/// (100,000 files + 300 folders on disk), the app is the real bundle (a DEBUG build by default; the numbers in CLAUDE.md come
/// from `CONFIG=release make app`), and every number below is printed as `L1 PERF …`.
///
/// The budgets asserted are generous on purpose — a debug app on a busy machine — and they still bite: before the bulk reader,
/// the off-main sort and the cheap selection push this folder took 10 s to list and several seconds per ⌘A.
@Suite("L1 · 100,000 files", .serialized)
struct L1_BigFolderTests {
    static let fileCount = 100_000
    static let folderCount = 300

    /// Names like a real folder: words, numbers, some with accents.
    static func makeBigFolder(at path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        let words = ["report", "invoice", "photo", "Résumé", "résumé", "notes", "budget", "Übergröße", "draft", "scan", "IMG", "backup", "meeting", "plan", "summary", "data", "export", "Zürich", "été", "archive"]
        let extensions = ["txt", "pdf", "jpg", "png", "md", "xlsx", "docx", "csv", "json", "zip", "mov", "mp3"]
        var state: UInt64 = 7
        func next(_ n: Int) -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int((state >> 33) % UInt64(n))
        }
        for i in 0..<fileCount {
            let name = "\(words[next(words.count)]) \(next(9_999)) \(i).\(extensions[next(extensions.count)])"
            let fd = open("\(path)/\(name)", O_CREAT | O_WRONLY, 0o644)
            if fd >= 0 {
                if next(3) == 0 { _ = write(fd, "x", 1) }
                close(fd)
            }
        }
        for d in 0..<folderCount { try FileManager.default.createDirectory(atPath: "\(path)/Folder \(d)", withIntermediateDirectories: true) }
    }

    @Test("open it, ⌘A, sort, type to select, End — with the time each takes")
    func bigFolder() async throws {
        let fx = try Fixture.make(["small.txt": "x"], prefix: "se-fixture-big")
        defer { fx.delete() }
        try Self.makeBigFolder(at: fx.path("Big"))
        let total = Self.fileCount + Self.folderCount
        let clock = ContinuousClock()

        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            func ms(_ d: Duration) -> Int { Int(d.components.seconds * 1000 + d.components.attoseconds / 1_000_000_000_000_000) }
            func firstRow(_ app: SuperExplorerApp) async throws -> String? {
                try await app.elements().identifiers(withPrefix: "entry:").first
            }
            // the longest stretch the main thread held (no frame drawn) since the last reset, and how many took over a 60 Hz frame
            var stalls: [(String, Int, Int)] = []
            func resetStalls() async throws { try await app.command("list.debug.reset-stalls") }
            func noteStalls(_ what: String) async throws -> String {
                let perf = try await app.state(light: true).feature("list")["perf"]
                let longest = Int(perf["longestStallMs"].double ?? -1), over = perf["stallsOverFrame"].int ?? -1
                stalls.append((what, longest, over))
                return "longest main-thread stall \(longest) ms, \(over) over a frame"
            }

            // --- open the folder: the first rows
            try await resetStalls()
            let started = clock.now
            try await app.click(identifier: "entry:\(fx.path("Big"))", count: 2)
            var rowsAfter: Int?
            while rowsAfter == nil {
                if try await app.elements().identifiers(withPrefix: "entry:").contains(where: { $0.contains("/Big/") }) { rowsAfter = ms(clock.now - started) }
                if ms(clock.now - started) > 20_000 { throw E2EError.timeout("the first rows of the big folder") }
            }
            try await app.waitUntil(timeout: 60, light: true, "the whole folder is listed and sorted") { $0.pane.visibleCount == total }
            let allRows = ms(clock.now - started)
            let perf = try await app.state(light: true).feature("list")["perf"]
            print("L1 PERF open: first rows \(rowsAfter!) ms, all \(total) rows \(allRows) ms (app: listing \(perf["listMs"].double.map { Int($0) } ?? -1) ms, filter+sort \(perf["processMs"].double.map { Int($0) } ?? -1) ms); \(try await noteStalls("open"))")
            #expect(rowsAfter! < 6_000, "first rows: \(rowsAfter!) ms")
            #expect(try await app.state(light: true).feature("list")["entryCount"].int == total)

            // --- ⌘A on 100,300 items
            try await resetStalls()
            let all = clock.now
            try await app.key("cmd+a")
            // the status bar groups the digits ("100 300 selected")
            try await app.waitForElement(timeout: 20, "the status bar counts \(total) selected") {
                $0.identifier == "status.selection" && $0.text.filter(\.isNumber) == String(total)
            }
            let selectAll = ms(clock.now - all)
            print("L1 PERF ⌘A: \(selectAll) ms to \"\(total) selected\" in the status bar (includes the driver's own 80 ms settle); \(try await noteStalls("⌘A"))")
            #expect(selectAll < 4_000, "⌘A: \(selectAll) ms")
            #expect(try await app.state(light: true).pane.selectionCount == total)

            // --- sorting: by size (the biggest first), then back by name
            let beforeSort = try await firstRow(app)
            try await resetStalls()
            let sorted = clock.now
            try await app.click(identifier: "column:size")
            try await app.waitUntil(timeout: 60, light: true, "sorted by size") { $0.pane.sortKey == "size" }
            var changed = false
            while !changed {
                changed = (try await firstRow(app)) != beforeSort
                if ms(clock.now - sorted) > 20_000 { throw E2EError.timeout("first row after sorting by size") }
            }
            let bySize = ms(clock.now - sorted)  // measured before anything else is asked of the app
            let sortPerf = try await app.state(light: true).feature("list")["perf"]
            print("L1 PERF sort by size: \(bySize) ms until the first row is the new one (app: filter+sort \(Int(sortPerf["processMs"].double ?? -1)) ms); \(try await noteStalls("sort by size"))")
            #expect(bySize < 8_000, "sort by size: \(bySize) ms")
            // with 100,300 rows selected: the app's own time for filter + sort (it once also hashed every URL to check the selection)
            #expect((sortPerf["processMs"].double ?? 99_999) < 1_200, "filter + sort with everything selected: \(sortPerf["processMs"])")
            #expect(try await app.state(light: true).pane.selectionCount == total, "re-sorting keeps the selection of every row")

            try await resetStalls()
            let byName = clock.now
            try await app.click(identifier: "column:name")
            try await app.waitUntil(timeout: 60, light: true, "sorted by name") { $0.pane.sortKey == "name" }
            var back = false
            while !back {
                back = (try await firstRow(app)) == beforeSort
                if ms(clock.now - byName) > 20_000 { throw E2EError.timeout("first row after sorting by name") }
            }
            print("L1 PERF sort by name: \(ms(clock.now - byName)) ms; \(try await noteStalls("sort by name"))")

            // --- two more sorts before the first of them is done (a double-click on the header): the rows must end in the order
            // the header says. Z → A is worked out first and A → Z comes back "same rows as when I started" — which was true
            // when it started and is not any more.
            let twice = clock.now
            try await app.command("list.sort.name")
            try await app.command("list.sort.name")
            try await app.waitUntil(timeout: 60, light: true, "ascending again") { $0.pane.sortKey == "name" && $0.pane.sortAscending }
            var settled = false
            while !settled {
                // both results have long arrived after 1.5 s; from then on the first row has to be the A → Z one
                let first = try await firstRow(app)
                settled = ms(clock.now - twice) > 1_500 && first == beforeSort
                if ms(clock.now - twice) > 15_000 { throw E2EError.timeout("rows in A → Z order after two quick sorts (first row: \(first ?? "-"))") }
            }

            // --- click one row (drops the 100,300-row selection), then type to select a name near the end of the list
            try await app.click(identifier: try #require(try await firstRow(app)))
            try await app.waitUntil(light: true, "one row selected") { $0.pane.selectionCount == 1 }
            try await Task.sleep(for: .milliseconds(1200))
            try await resetStalls()
            let typed = clock.now
            try await app.type("zürich")
            try await app.waitUntil(timeout: 20, light: true, "a Zürich is selected") { $0.pane.selectionCount == 1 }
            var landed = false
            while !landed {
                let name = try await app.state(light: true).pane.selectedNames.first ?? ""
                landed = name.lowercased().hasPrefix("z") && name != (beforeSort.map { ($0 as NSString).lastPathComponent } ?? "")
                if ms(clock.now - typed) > 20_000 { throw E2EError.timeout("type to select") }
            }
            let typedMs = ms(clock.now - typed)
            let selectedName = try await app.state(light: true).pane.selectedNames.first ?? ""
            print("L1 PERF type \"zürich\": \(typedMs) ms (selected \"\(selectedName)\"); \(try await noteStalls("type to select"))")
            #expect(selectedName.hasPrefix("Zürich"), "accents ignored: \(selectedName)")
            #expect(typedMs < 4_000, "type to select in 100,300 rows: \(typedMs) ms")

            // --- scrolling to the bottom and back
            try await resetStalls()
            let end = clock.now
            try await app.key("end")
            var atEnd = false
            while !atEnd {
                let range = try await app.state(light: true).feature("list")["visibleRange"]
                atEnd = (range["last"].int ?? 0) >= total - 2
                if ms(clock.now - end) > 10_000 { throw E2EError.timeout("End") }
            }
            print("L1 PERF End: \(ms(clock.now - end)) ms to the last row; \(try await noteStalls("End"))")
            try await app.key("home")

            // --- the screenshot: a screenful of a big folder
            try await app.click(identifier: try #require(try await firstRow(app)))
            try await app.screenshot("L1-big-folder")

            // --- the main thread, measured with nobody asking it anything: each action, then a quiet pause, then one look at the
            // longest stretch it held without drawing a frame (polling the app while it works would measure the polling)
            // Budgets: one row's worth of work (a click, an arrow, End, a typed letter) must stay well under the 50 ms that hashing every
            // row's URL cost per selection change before `EntryIndex`; work on all 100,300 rows (open, ⌘A, a re-sort with everything
            // selected — 212 ms before the index and the reordered selection) gets more. A debug app on a busy Mac: generous, and still biting.
            var quiet: [(String, Int, Int)] = []
            func quietly(_ what: String, pause: Int = 1500, budget: Int, _ action: () async throws -> Void) async throws {
                try await resetStalls()
                try await action()
                try await Task.sleep(for: .milliseconds(pause))
                print("L1 STALL \(what): \(try await noteStalls(what))")
                if let measured = stalls.last {
                    quiet.append(measured)
                    // several worktrees run the whole suite at once on one Mac: on a machine busier than half its cores, a stall is the
                    // scheduler's as much as ours — the budget grows ×2.5 (still catching a regression like the 212 ms re-sort), and says so
                    var load = [Double](repeating: 0, count: 1)
                    let busy = getloadavg(&load, 1) == 1 && load[0] > Double(ProcessInfo.processInfo.activeProcessorCount) / 2
                    let allowed = busy ? budget * 5 / 2 : budget
                    #expect(
                        measured.1 >= 0 && measured.1 < allowed,
                        "\(what): the main thread held \(measured.1) ms (budget \(allowed) ms\(busy ? ", ×2.5 at load \(load[0])" : ""))")
                }
            }
            try await app.key("cmd+up")
            try await app.waitUntil(light: true, "back in the fixture") { $0.pane.path == fx.path }
            try await quietly("open again (cached rows, then a fresh listing)", pause: 3000, budget: 160) {
                try await app.doubleClick(identifier: "entry:\(fx.path("Big"))")
            }
            try await quietly("⌘A", budget: 160) { try await app.key("cmd+a") }
            try await quietly("sort by size, everything selected", pause: 2500, budget: 160) { try await app.command("list.sort.size") }
            try await quietly("sort by name, everything selected", pause: 2500, budget: 160) { try await app.command("list.sort.name") }
            try await quietly("click one row", budget: 80) { try await app.click(identifier: try #require(try await firstRow(app))) }
            try await quietly("type \"zürich\"", budget: 80) { try await app.type("zürich") }
            try await quietly("arrow down", budget: 80) { try await app.key("down") }
            try await quietly("End", budget: 80) { try await app.key("end") }
            print("L1 STALL worst while nobody polls: \(quiet.map(\.1).max() ?? -1) ms (one 60 Hz frame is 17 ms)")
        }
    }
}
