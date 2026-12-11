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

            // --- open the folder: the first rows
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
            print("L1 PERF open: first rows \(rowsAfter!) ms, all \(total) rows \(allRows) ms (app: listing \(perf["listMs"].double.map { Int($0) } ?? -1) ms, filter+sort \(perf["processMs"].double.map { Int($0) } ?? -1) ms)")
            #expect(rowsAfter! < 6_000, "first rows: \(rowsAfter!) ms")
            #expect(try await app.state(light: true).feature("list")["entryCount"].int == total)

            // --- ⌘A on 100,300 items
            let all = clock.now
            try await app.key("cmd+a")
            // the status bar groups the digits ("100 300 selected")
            try await app.waitForElement(timeout: 20, "the status bar counts \(total) selected") {
                $0.identifier == "status.selection" && $0.text.filter(\.isNumber) == String(total)
            }
            let selectAll = ms(clock.now - all)
            print("L1 PERF ⌘A: \(selectAll) ms to \"\(total) selected\" in the status bar (includes the driver's own 80 ms settle)")
            #expect(selectAll < 4_000, "⌘A: \(selectAll) ms")
            #expect(try await app.state(light: true).pane.selectionCount == total)

            // --- sorting: by size (the biggest first), then back by name
            let beforeSort = try await firstRow(app)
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
            print("L1 PERF sort by size: \(bySize) ms until the first row is the new one (app: filter+sort \(Int(sortPerf["processMs"].double ?? -1)) ms)")
            #expect(bySize < 8_000, "sort by size: \(bySize) ms")
            // with 100,300 rows selected: the app's own time for filter + sort (it once also hashed every URL to check the selection)
            #expect((sortPerf["processMs"].double ?? 99_999) < 1_200, "filter + sort with everything selected: \(sortPerf["processMs"])")
            #expect(try await app.state(light: true).pane.selectionCount == total, "re-sorting keeps the selection of every row")

            let byName = clock.now
            try await app.click(identifier: "column:name")
            try await app.waitUntil(timeout: 60, light: true, "sorted by name") { $0.pane.sortKey == "name" }
            var back = false
            while !back {
                back = (try await firstRow(app)) == beforeSort
                if ms(clock.now - byName) > 20_000 { throw E2EError.timeout("first row after sorting by name") }
            }
            print("L1 PERF sort by name: \(ms(clock.now - byName)) ms")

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
            print("L1 PERF type \"zürich\": \(typedMs) ms (selected \"\(selectedName)\")")
            #expect(selectedName.hasPrefix("Zürich"), "accents ignored: \(selectedName)")
            #expect(typedMs < 4_000, "type to select in 100,300 rows: \(typedMs) ms")

            // --- scrolling to the bottom and back
            let end = clock.now
            try await app.key("end")
            var atEnd = false
            while !atEnd {
                let range = try await app.state(light: true).feature("list")["visibleRange"]
                atEnd = (range["last"].int ?? 0) >= total - 2
                if ms(clock.now - end) > 10_000 { throw E2EError.timeout("End") }
            }
            print("L1 PERF End: \(ms(clock.now - end)) ms to the last row")
            try await app.key("home")

            // --- the screenshot: a screenful of a big folder
            try await app.click(identifier: try #require(try await firstRow(app)))
            try await app.screenshot("L1-big-folder")
        }
    }
}
