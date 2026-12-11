import Foundation
import Testing

@testable import SuperExplorerCore

private func u(_ path: String) -> URL { PathUtil.url(path) }

@Suite("Column layout")
struct ColumnLayoutTests {
    // MARK: root and folders

    @Test func theRootStaysWhilePathIsInsideIt() {
        #expect(ColumnLayout.root(keeping: u("/a"), for: u("/a")) == u("/a"))
        #expect(ColumnLayout.root(keeping: u("/a"), for: u("/a/b/c")) == u("/a"))
    }

    @Test func aPathOutsideTheRootStartsOver() {
        #expect(ColumnLayout.root(keeping: u("/a/b"), for: u("/a")) == u("/a"))  // up past the first column
        #expect(ColumnLayout.root(keeping: u("/a"), for: u("/other/x")) == u("/other/x"))
        // a sibling that merely shares a name prefix is not inside
        #expect(ColumnLayout.root(keeping: u("/a/b"), for: u("/a/bb")) == u("/a/bb"))
        #expect(ColumnLayout.root(keeping: nil, for: u("/a/b")) == u("/a/b"))
    }

    @Test func foldersRunFromTheRootDownToThePath() {
        #expect(ColumnLayout.folders(root: u("/p"), path: u("/p")) == [u("/p")])
        #expect(ColumnLayout.folders(root: u("/p"), path: u("/p/api/src")) == [u("/p"), u("/p/api"), u("/p/api/src")])
        #expect(ColumnLayout.folders(root: u("/"), path: u("/Users/x")) == [u("/"), u("/Users"), u("/Users/x")])
        #expect(ColumnLayout.folders(root: u("/p/api"), path: u("/p")) == [u("/p")])  // outside: start over
    }

    // MARK: plan

    @Test func aPlanSelectsTheNextFolderInEveryColumnAndThePanesSelectionInTheLast() {
        let plan = ColumnPlan.make(
            root: u("/p"), path: u("/p/api/src"), selection: [u("/p/api/src/a.ts")], selectionIsFolder: false)
        #expect(plan.columns.map(\.folder) == [u("/p"), u("/p/api"), u("/p/api/src")])
        #expect(plan.columns.map(\.selected) == [[u("/p/api")], [u("/p/api/src")], [u("/p/api/src/a.ts")]])
    }

    @Test func aSelectedFolderIsShownAsOneMoreColumnWithNothingSelected() {
        let plan = ColumnPlan.make(root: u("/p"), path: u("/p"), selection: [u("/p/api")], selectionIsFolder: true)
        #expect(plan.columns.map(\.folder) == [u("/p"), u("/p/api")])
        #expect(plan.columns.map(\.selected) == [[u("/p/api")], []])
    }

    @Test func severalSelectedFoldersShowNoColumnForThem() {
        let plan = ColumnPlan.make(root: u("/p"), path: u("/p"), selection: [u("/p/a"), u("/p/b")], selectionIsFolder: true)
        #expect(plan.columns.map(\.folder) == [u("/p")])
    }

    @Test func nothingSelectedIsOneColumnWithNothingSelected() {
        let plan = ColumnPlan.make(root: u("/p"), path: u("/p"), selection: [], selectionIsFolder: false)
        #expect(plan.columns == [ColumnPlan.Column(folder: u("/p"))])
    }

    // MARK: what a plan means for the pane

    @Test func thePaneIsInTheFolderOfTheDeepestColumnThatHasASelection() {
        let plan = ColumnPlan.make(root: u("/p"), path: u("/p/api"), selection: [u("/p/api/x.txt")], selectionIsFolder: false)
        let target = plan.paneTarget
        #expect(target.path == u("/p/api"))
        #expect(target.selection == [u("/p/api/x.txt")])
    }

    @Test func aSelectedFolderMeansThePaneIsInItsParent() {
        // Finder: the folder is highlighted, its contents are the next column; the pane stays in the parent until you go in
        let plan = ColumnPlan.make(root: u("/p"), path: u("/p"), selection: [u("/p/api")], selectionIsFolder: true)
        #expect(plan.paneTarget.path == u("/p"))
        #expect(plan.paneTarget.selection == [u("/p/api")])
    }

    @Test func nothingSelectedMeansTheLastFolder() {
        let plan = ColumnPlan(columns: [.init(folder: u("/p"))])
        #expect(plan.paneTarget.path == u("/p"))
        #expect(plan.paneTarget.selection.isEmpty)
    }

    @Test func openingAFolderLooksLikeSelectingIt() {
        // (path: /p/api, nothing selected) and (path: /p, selected /p/api) show the same columns
        let opened = ColumnPlan.make(root: u("/p"), path: u("/p/api"), selection: [], selectionIsFolder: false)
        let selected = ColumnPlan.make(root: u("/p"), path: u("/p"), selection: [u("/p/api")], selectionIsFolder: true)
        #expect(opened.matches(selected))
    }

    // MARK: comparing plans

    @Test func plansMatchIgnoringTheOrderOfASelection() {
        let a = ColumnPlan(columns: [.init(folder: u("/p"), selected: [u("/p/a"), u("/p/b")])])
        let b = ColumnPlan(columns: [.init(folder: u("/p"), selected: [u("/p/b"), u("/p/a")])])
        #expect(a.matches(b))
        #expect(!a.matches(ColumnPlan(columns: [.init(folder: u("/p"), selected: [u("/p/a")])])))
    }

    @Test func theCommonPrefixCountsColumnsThatListTheSameFolder() {
        let a = ColumnPlan(columns: [.init(folder: u("/p")), .init(folder: u("/p/x")), .init(folder: u("/p/x/y"))])
        let b = ColumnPlan(columns: [.init(folder: u("/p")), .init(folder: u("/p/x")), .init(folder: u("/p/z"))])
        #expect(a.commonPrefix(with: b) == 2)
        #expect(a.commonPrefix(with: ColumnPlan(columns: [.init(folder: u("/q"))])) == 0)
    }

    // MARK: widths

    @Test func widthsAreRememberedByDepthAndDeeperColumnsUseTheLastOne() {
        var widths = ColumnWidths()
        #expect(widths.width(at: 0) == ColumnWidths.standard)
        widths.record([260, 300])
        #expect(widths.width(at: 0) == 260)
        #expect(widths.width(at: 1) == 300)
        #expect(widths.width(at: 5) == 300)
    }

    @Test func aNarrowerBrowserKeepsTheDeeperWidths() {
        var widths = ColumnWidths(widths: [200, 210, 220])
        widths.record([240])
        #expect(widths.widths == [240, 210, 220])
    }

    @Test func widthsAreClamped() {
        var widths = ColumnWidths()
        widths.record([10, 5000, .nan])
        #expect(widths.widths == [ColumnWidths.minimum, ColumnWidths.maximum, ColumnWidths.standard])
    }

    @Test func widthsRoundTripThroughJSON() throws {
        let widths = ColumnWidths(widths: [250, 180])
        let data = try JSONEncoder().encode(widths)
        #expect(try JSONDecoder().decode(ColumnWidths.self, from: data) == widths)
    }
}
