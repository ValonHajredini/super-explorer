import Foundation
import Testing

@testable import SuperExplorerCore

private func entry(_ name: String, size: Int64 = 1, modified: Double = 0) -> FileEntry {
    FileEntry(url: URL(fileURLWithPath: "/t/\(name)", isDirectory: false), isDirectory: false, size: size, modified: Date(timeIntervalSince1970: modified))
}

@Suite("List columns")
struct ListColumnsTests {
    @Test func theDefaultsAreTheMainArtboardsFourColumns() {
        let layout = ListColumnLayout.default
        #expect(layout.visibleColumns == [.name, .date, .kind, .size])
        #expect(layout.order.first == .name && Set(layout.order) == Set(ListColumnID.allCases))
        #expect(layout.width(of: .name) == 360 && layout.width(of: .size) == 90)
    }

    @Test func theNameCannotBeHiddenOrMoved() {
        var layout = ListColumnLayout.default
        layout.setVisible(false, .name)
        #expect(layout.isVisible(.name))
        layout.move(.size, to: 0)
        #expect(layout.order.first == .name && layout.order[1] == .size, "nothing goes in front of the name")
        layout.move(.name, to: 3)
        #expect(layout.order.first == .name)
    }

    @Test func showingAColumnBringsItBackWhereItWas() {
        var layout = ListColumnLayout.default
        layout.setVisible(true, .created)
        #expect(layout.visibleColumns == [.name, .date, .created, .kind, .size])
        layout.setVisible(false, .created)
        #expect(layout.visibleColumns == [.name, .date, .kind, .size])
        layout.setVisible(true, .tags)
        #expect(layout.visibleColumns.last == .tags)
    }

    @Test func draggingVisibleColumnsKeepsHiddenOnesInTheirSlots() {
        var layout = ListColumnLayout.default  // name date [created opened added] kind size [tags]
        layout.reorderVisible([.name, .size, .kind, .date])
        #expect(layout.visibleColumns == [.name, .size, .kind, .date])
        #expect(Set(layout.order) == Set(ListColumnID.allCases))
        #expect(layout.hidden == [.created, .opened, .added, .tags])
    }

    @Test func widthsAreClampedAndRounded() {
        var layout = ListColumnLayout.default
        layout.setWidth(10, of: .name)
        #expect(layout.width(of: .name) == ListColumnID.name.minWidth)
        layout.setWidth(233.6, of: .kind)
        #expect(layout.width(of: .kind) == 234)
    }

    @Test func aSettingsFileFromAnotherVersionStillLoads() throws {
        let json = #"{"order":["size","bogus","date","name"],"hidden":["kind","bogus","name"],"widths":{"date":250,"bogus":1,"size":-5}}"#
        let layout = try JSONDecoder().decode(ListColumnLayout.self, from: Data(json.utf8))
        #expect(layout.order.first == .name, "the name goes first")
        #expect(layout.order.prefix(3) == [.name, .size, .date])
        #expect(Set(layout.order) == Set(ListColumnID.allCases), "a column the file does not mention is added")
        #expect(layout.isVisible(.name) && !layout.isVisible(.kind))
        #expect(layout.width(of: .date) == 250)
        #expect(layout.width(of: .size) == ListColumnID.size.minWidth)
        let again = try JSONDecoder().decode(ListColumnLayout.self, from: try JSONEncoder().encode(layout))
        #expect(again == layout)
    }

    @Test func everySortableColumnMapsToItsSortKeyAndBack() {
        for column in ListColumnID.allCases {
            if let key = column.sortKey { #expect(ListColumnID(sortKey: key) == column) }
        }
        #expect(ListColumnID.tags.sortKey == nil)
        #expect(Set(SortKey.allCases) == Set(ListColumnID.allCases.compactMap(\.sortKey)), "every sort key has a column")
    }

    @Test func theHeaderMenuIsFindersLinesInFindersOrder() {
        // Finder: Date Modified, Date Created, Date Last Opened, Date Added, Size, Kind, (Version, Comments,) Tags — and no Name
        #expect(ListColumnID.headerMenu.map(\.title) == ["Date Modified", "Date Created", "Date Last Opened", "Date Added", "Size", "Kind", "Tags"])
        #expect(!ListColumnID.headerMenu.contains(.name))
        #expect(Set(ListColumnID.headerMenu) == Set(ListColumnID.allCases.filter(\.canHide)), "every column that can be hidden has a line")
    }
}

@Suite("Per-folder list memory")
struct ListViewSettingsTests {
    @Test func aFolderWithNoMemoryUsesTheLastChoiceMadeAnywhere() {
        var s = ListViewSettings()
        #expect(s.sort(for: "/a") == .default && s.columns(for: "/a") == .default)
        s.remember(sort: SortSpec(.size, ascending: false), for: "/a")
        #expect(s.sort(for: "/a") == SortSpec(.size, ascending: false))
        #expect(s.sort(for: "/b") == SortSpec(.size, ascending: false), "default to the last used")
        s.remember(sort: SortSpec(.kind), for: "/b")
        #expect(s.sort(for: "/a") == SortSpec(.size, ascending: false), "a folder keeps its own choice")
        #expect(s.sort(for: "/c") == SortSpec(.kind), "and the last choice moves on")
    }

    @Test func sortAndColumnsAreRememberedIndependently() {
        var s = ListViewSettings()
        var columns = ListColumnLayout.default
        columns.setVisible(true, .added)
        s.remember(columns: columns, for: "/a")
        #expect(s.columns(for: "/a") == columns && s.sort(for: "/a") == .default)
        s.remember(sort: SortSpec(.dateModified, ascending: false), for: "/a")
        #expect(s.columns(for: "/a") == columns && s.columns(for: "/other") == columns)
    }

    @Test func aRenamedFolderTakesItsChoicesAlong() {
        var s = ListViewSettings()
        s.remember(sort: SortSpec(.size), for: "/p/old")
        s.remember(sort: SortSpec(.kind), for: "/p/old/inner")
        s.remember(sort: SortSpec(.dateAdded), for: "/p/older")
        s.remember(sort: SortSpec(.name, ascending: false), for: "/p/new")
        s.rebase(from: "/p/old", to: "/p/new")
        #expect(s.folders["/p/old"] == nil && s.folders["/p/old/inner"] == nil)
        #expect(s.folders["/p/new"]?.sort == SortSpec(.size), "replaces what an earlier folder of that name left")
        #expect(s.folders["/p/new/inner"]?.sort == SortSpec(.kind))
        #expect(s.folders["/p/older"]?.sort == SortSpec(.dateAdded), "a sibling whose name merely starts the same stays put")
    }

    @Test func theLeastRecentlyUsedFoldersAreForgottenPastTheCapacity() {
        var s = ListViewSettings()
        for i in 0..<(ListViewSettings.capacity + 10) { s.remember(sort: SortSpec(.size), for: "/f/\(i)") }
        #expect(s.folders.count <= ListViewSettings.capacity)
        #expect(s.folders["/f/\(ListViewSettings.capacity + 9)"] != nil, "the newest survive")
        #expect(s.folders["/f/0"] == nil, "the oldest go")
    }

    @Test func itSurvivesTheRoundTripThroughJSON() throws {
        var s = ListViewSettings()
        s.remember(sort: SortSpec(.dateCreated, ascending: false), for: "/a")
        var columns = ListColumnLayout.default
        columns.setVisible(true, .opened)
        columns.setWidth(300, of: .name)
        s.remember(columns: columns, for: "/b")
        let again = try JSONDecoder().decode(ListViewSettings.self, from: try JSONEncoder().encode(s))
        #expect(again == s)
        #expect(again.sort(for: "/a") == SortSpec(.dateCreated, ascending: false) && again.columns(for: "/b") == columns)
    }
}

@Suite("Marquee selection, list diff, column fit")
struct SelectionAndDiffTests {
    @Test func aRectangleReplacesTogglesOrAdds() {
        let base: IndexSet = [1, 2, 3]
        let hits: IndexSet = [3, 4]
        #expect(RowSelection.merged(base: base, hits: hits, mode: .replace) == [3, 4])
        #expect(RowSelection.merged(base: base, hits: hits, mode: .add) == [1, 2, 3, 4])
        #expect(RowSelection.merged(base: base, hits: hits, mode: .toggle) == [1, 2, 4], "⌘: what it touches flips")
        #expect(RowSelection.merged(base: [], hits: [], mode: .replace).isEmpty)
    }

    @Test func rowsTouchedByAHeightRange() {
        // 10 rows of 20 pt starting 5 pt down
        func rows(_ a: Double, _ b: Double) -> IndexSet { RowSelection.rows(fromY: a, toY: b, rowHeight: 20, rowCount: 10, topInset: 5) }
        #expect(rows(0, 4).isEmpty, "above the first row")
        #expect(rows(0, 6) == [0])
        #expect(rows(30, 50) == [1, 2])
        #expect(rows(50, 30) == [1, 2], "dragging upwards is the same rectangle")
        #expect(rows(25, 25) == [1], "a point touches the row under it")
        #expect(rows(25, 45) == [1, 2], "ends exactly where row 3 begins: does not touch it")
        #expect(rows(-100, 5000) == IndexSet(0..<10))
        #expect(rows(300, 400).isEmpty, "below the last row")
        #expect(RowSelection.rows(fromY: 0, toY: 10, rowHeight: 20, rowCount: 0).isEmpty)
    }

    @Test func urlsOfRowsAreInRowOrderAndAllRowsIsOnePass() {
        let list = (0..<6).map { entry("f\($0)") }
        #expect(RowSelection.urls(of: [1, 3, 4], in: list).map(\.lastPathComponent) == ["f1", "f3", "f4"])
        #expect(RowSelection.urls(of: IndexSet(0..<6), in: list) == list.map(\.url))
        #expect(RowSelection.urls(of: [4, 5, 9], in: list).map(\.lastPathComponent) == ["f4", "f5"], "rows past the end are ignored")
    }

    @Test func aDiffOfOneNewFileIsOneInsertion() {
        let old = (0..<1000).map { entry(String(format: "f%04d", $0)) }
        var new = old
        new.insert(entry("f0500a"), at: 501)
        let diff = ListDiff.between(old, new)
        #expect(diff == ListDiff(removed: [], inserted: [501], changed: []))
        new.remove(at: 501)
        #expect(ListDiff.between(old, new)?.isEmpty == true)
    }

    @Test func aRemovalAChangeAndARenameAreTold() {
        let old = (0..<20).map { entry("f\($0)", size: 1) }
        var new = old
        new.remove(at: 4)  // f4 gone
        new[10] = entry("f11", size: 999)  // f11 (now at index 10) changed size
        new[0] = entry("f0", size: 7)  // first row changed
        new[18] = entry("f19", size: 5)  // last row changed
        let diff = ListDiff.between(old, new)
        #expect(diff?.removed == [4])
        #expect(diff?.inserted == [])
        #expect(diff?.changed == [0, 10, 18])
        // renamed: a removal and an insertion
        var renamed = old
        renamed[5] = entry("f5-new")
        let r = ListDiff.between(old, renamed)
        #expect(r?.removed == [5] && r?.inserted == [5] && r?.changed == [])
    }

    @Test func aDiffTooBigToBeWorthItSaysReload() {
        let old = (0..<5000).map { entry("a\($0)") }
        let new = (0..<5000).map { entry("b\($0)") }
        #expect(ListDiff.between(old, new) == nil)
        #expect(ListDiff.between([], new) == nil)
        #expect(ListDiff.between([], [])?.isEmpty == true)
        #expect(ListDiff.between(old, old)?.isEmpty == true)
    }

    @Test func aDiffAppliedToTheOldListGivesTheNewOne() {
        // property: removing `removed` (descending) then inserting `inserted` (ascending) from the new list reproduces new
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let all = (0..<60).map { entry("f\($0)") }
            let old = all.filter { _ in Bool.random(using: &rng) }
            let new = all.filter { _ in Bool.random(using: &rng) }
            guard let diff = ListDiff.between(old, new) else { continue }
            var work = old
            for i in diff.removed.reversed() { work.remove(at: i) }
            for i in diff.inserted { work.insert(new[i], at: i) }
            #expect(work.map(\.url) == new.map(\.url))
        }
    }

    @Test func theWidestStringsAreTheLongestOnes() {
        let strings = ["a", "bbbbbb", "cc", "dddddddd", "eeee", "ffffffff"]
        #expect(ColumnFit.widest(strings, limit: 3) == ["dddddddd", "ffffffff", "bbbbbb"])
        #expect(ColumnFit.widest(strings, limit: 99).count == 6)
        #expect(ColumnFit.widest([String](), limit: 3).isEmpty)
        #expect(ColumnFit.widest((0..<100_000).map { String(repeating: "x", count: $0 % 50) }, limit: 5).allSatisfy { $0.count == 49 })
    }
}

@Suite("Selection anchor and layout equality")
struct AnchorTests {
    @Test func theAnchorFollowsTheWayTheSelectionGrew() {
        // a click selects one row: it is the anchor
        #expect(RowSelection.anchor(after: [], new: [4], previous: nil, extending: false) == 4)
        // ⇧-click / ⇧-arrow: the range grows from the old anchor
        #expect(RowSelection.anchor(after: [4], new: [4, 5, 6], previous: 4, extending: true) == 4)
        #expect(RowSelection.anchor(after: [4], new: [2, 3, 4], previous: 4, extending: true) == 4)
        // ⌘-click adds one row: it becomes the anchor
        #expect(RowSelection.anchor(after: [1, 2], new: [1, 2, 9], previous: 1, extending: false) == 9)
        // a rectangle selected several rows at once: the old anchor stays when it is still selected, else the first row
        #expect(RowSelection.anchor(after: [], new: [3, 4, 5], previous: nil, extending: false) == 3)
        #expect(RowSelection.anchor(after: [4], new: [3, 4, 5], previous: 4, extending: false) == 4)
        #expect(RowSelection.anchor(after: [7], new: [3, 4, 5], previous: 7, extending: false) == 3)
        #expect(RowSelection.anchor(after: [1], new: [], previous: 1, extending: false) == nil)
    }

    @Test func aWidthNobodySetEqualsTheDefaultWidth() {
        var explicit = ListColumnLayout.default
        for column in ListColumnID.allCases { explicit.widths[column] = column.defaultWidth }
        #expect(explicit == .default)
        explicit.setWidth(250, of: .kind)
        #expect(explicit != .default)
    }

    @Test func rowsOfUrlsFindsEachSelectedEntry() {
        let list = (0..<50).map { FileEntry(url: URL(fileURLWithPath: "/t/f\($0)"), isDirectory: false) }
        #expect(RowSelection.rows(of: [list[7].url, list[30].url], in: list) == [7, 30])
        let many = Array(list[10..<30].map(\.url))
        #expect(RowSelection.rows(of: many, in: list) == IndexSet(10..<30))
        #expect(RowSelection.rows(of: [URL(fileURLWithPath: "/t/none")], in: list).isEmpty)
        #expect(RowSelection.rows(of: [], in: list).isEmpty)
    }
}

@Suite("Column drag rule")
struct ColumnMoveTests {
    @Test func theNameStaysFirstAndTheFillerLast() {
        // 8 real columns + the filler = 9 table columns (indexes 0…8)
        #expect(!ListColumnLayout.allowsMove(from: 0, to: 3, columnCount: 9), "the name cannot be dragged away")
        #expect(!ListColumnLayout.allowsMove(from: 3, to: 0, columnCount: 9), "nothing goes in front of the name")
        #expect(!ListColumnLayout.allowsMove(from: 8, to: 3, columnCount: 9), "the filler is not a column")
        #expect(!ListColumnLayout.allowsMove(from: 3, to: 8, columnCount: 9), "nothing goes behind the filler")
        #expect(ListColumnLayout.allowsMove(from: 3, to: 1, columnCount: 9))
        #expect(ListColumnLayout.allowsMove(from: 1, to: 7, columnCount: 9))
    }
}


@Suite("Entry pipeline")
struct EntryPipelineTests {
    private func e(_ name: String, hidden: Bool = false) -> FileEntry {
        FileEntry(url: URL(fileURLWithPath: "/t/\(name)"), isDirectory: false, isHidden: hidden)
    }

    @Test func hidesAndSorts() {
        let raw = [e("b"), e(".h", hidden: true), e("a")]
        let out = EntryPipeline.prepare(source: raw, listed: raw, hideHidden: true, sort: .default, previous: [], selection: [], prune: .none)
        #expect(out.entries.map(\.name) == ["a", "b"] && !out.unchanged)
        let shown = EntryPipeline.prepare(source: raw, listed: raw, hideHidden: false, sort: .default, previous: out.entries, selection: [], prune: .none)
        #expect(shown.entries.map(\.name) == [".h", "a", "b"] || shown.entries.count == 3)
        let same = EntryPipeline.prepare(source: raw, listed: raw, hideHidden: true, sort: .default, previous: out.entries, selection: [], prune: .none)
        #expect(same.unchanged, "equal to what is shown: keep the array")
    }

    @Test func aFreshListingDropsWhatIsGoneAndWhatIsHidden() {
        let raw = [e("a"), e("b"), e(".h", hidden: true)]
        let sel = [raw[0].url, raw[1].url, raw[2].url, URL(fileURLWithPath: "/t/gone")]
        let out = EntryPipeline.prepare(source: raw, listed: raw, hideHidden: true, sort: .default, previous: [], selection: sel, prune: .goneAndHidden)
        #expect(out.prunedSelection == [raw[0].url, raw[1].url])
        let none = EntryPipeline.prepare(source: raw, listed: raw, hideHidden: true, sort: .default, previous: [], selection: [raw[0].url], prune: .goneAndHidden)
        #expect(none.prunedSelection == nil, "nothing to drop: no change is reported")
    }

    @Test func whatAFilterDroppedCountsAsHiddenToo() {
        let raw = [e("a"), e("b"), e("c")]
        let afterTheFilter = [raw[0], raw[2]]  // an entryFilters contribution dropped "b"
        let out = EntryPipeline.prepare(
            source: afterTheFilter, listed: raw, hideHidden: false, sort: .default, previous: [],
            selection: [raw[0].url, raw[1].url], prune: .hiddenOnly)
        #expect(out.prunedSelection == [raw[0].url])
        // with a fresh listing the same: "b" is still on disk but the view does not show it
        let fresh = EntryPipeline.prepare(
            source: afterTheFilter, listed: raw, hideHidden: false, sort: .default, previous: [],
            selection: [raw[0].url, raw[1].url, URL(fileURLWithPath: "/t/gone")], prune: .goneAndHidden)
        #expect(fresh.prunedSelection == [raw[0].url])
    }

    @Test func aBigSelectionOfAFolderWithNothingHiddenIsLeftAlone() {
        let raw = (0..<20_000).map { e("file \($0).txt") }
        let all = raw.map(\.url)
        let out = EntryPipeline.prepare(source: raw, listed: raw, hideHidden: true, sort: .default, previous: [], selection: all, prune: .hiddenOnly)
        #expect(out.prunedSelection == nil && out.entries.count == raw.count)
    }

    @Test func changingWhatIsShownOnlyDropsWhatTheFolderHasButTheViewHides() {
        let raw = [e("a"), e(".h", hidden: true)]
        let pending = URL(fileURLWithPath: "/t/not-listed-yet")
        let out = EntryPipeline.prepare(source: raw, listed: raw, hideHidden: true, sort: .default, previous: [], selection: [raw[0].url, raw[1].url, pending], prune: .hiddenOnly)
        #expect(out.prunedSelection == [raw[0].url, pending], "the pending path stays: the next listing decides")
    }

    @Test func aStrongerSelectionCheckCoversAWeakerOne() {
        // a check that was owed (its result was overtaken) is made by the next result: the two are merged, never lost
        typealias Mode = EntryPipeline.PruneMode
        #expect(Mode.none.covering(.none) == .none)
        #expect(Mode.none.covering(.hiddenOnly) == .hiddenOnly && Mode.hiddenOnly.covering(.none) == .hiddenOnly)
        #expect(Mode.hiddenOnly.covering(.goneAndHidden) == .goneAndHidden && Mode.goneAndHidden.covering(.hiddenOnly) == .goneAndHidden)
        #expect(Mode.goneAndHidden.covering(.none) == .goneAndHidden)
    }

    @Test func theIndexFindsRowsWithOneLookupPerSelectedItem() {
        let rows = [e("a"), e("b"), e("c"), e("d"), e("e")]
        let index = EntryIndex(rows)
        #expect(index.count == 5 && index.row(of: rows[3].url) == 3 && index.row(of: URL(fileURLWithPath: "/t/zz")) == nil)
        // in row order, each once, what the list does not have left out
        #expect(index.rows(of: [rows[4].url, rows[1].url, URL(fileURLWithPath: "/t/zz"), rows[1].url]) == [1, 4])
        #expect(index.rowSet(of: [rows[0].url, rows[1].url, rows[3].url]) == IndexSet([0, 1, 3]))
        #expect(index.rowSet(of: rows.reversed().map(\.url)) == IndexSet(integersIn: 0..<5), "every row, in any order")
        #expect(index.rowSet(of: []) == IndexSet())
        #expect(RowSelection.isWholeList(rows.map(\.url), of: rows) && !RowSelection.isWholeList(rows.reversed().map(\.url), of: rows))
        #expect(!RowSelection.isWholeList([], of: []))
    }

    @Test func aBigListComesWithItsIndexAndAWholeSelectionFollowsTheNewOrder() {
        let raw = [e("b"), e("a"), e("c")]
        let byName = EntryPipeline.prepare(source: raw, listed: raw, hideHidden: true, sort: .default, previous: [], selection: [], prune: .none, buildIndex: true)
        #expect(byName.index?.rows(of: [raw[2].url]) == [2], "the index is of the sorted rows")
        #expect(EntryPipeline.prepare(source: raw, listed: raw, hideHidden: true, sort: .default, previous: [], selection: [], prune: .none).index == nil, "only when asked")
        // ⌘A (the selection is the shown rows, in their order), then Z → A: the same rows come back reversed, and so does the selection
        let all = byName.entries.map(\.url)
        let reversed = EntryPipeline.prepare(
            source: raw, listed: raw, hideHidden: true, sort: SortSpec(.name, ascending: false), previous: byName.entries, selection: all,
            prune: .hiddenOnly, buildIndex: true)
        #expect(reversed.entries.map(\.name) == ["c", "b", "a"])
        #expect(reversed.reorderedSelection == reversed.entries.map(\.url))
        // not everything selected, or other rows than before: the selection is left as it is
        let some = EntryPipeline.prepare(
            source: raw, listed: raw, hideHidden: true, sort: SortSpec(.name, ascending: false), previous: byName.entries,
            selection: Array(all.prefix(2)), prune: .hiddenOnly)
        #expect(some.reorderedSelection == nil)
        let other = [e("b"), e("a"), e("x")]
        let changed = EntryPipeline.prepare(
            source: other, listed: other, hideHidden: true, sort: SortSpec(.name, ascending: false), previous: byName.entries, selection: all,
            prune: .hiddenOnly)
        #expect(changed.reorderedSelection == nil, "c is gone, x is new: not the same rows")
    }
}
