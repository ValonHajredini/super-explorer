import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("FS1 · what a folder's size says, the disk card's bar, sorting by size")
struct FolderSizeRulesTests {
    private func folder(_ name: String, size: Int64? = nil) -> FileEntry { FileEntry(url: PathUtil.url("/tmp/fs1/\(name)"), isDirectory: true, size: size) }
    private func file(_ name: String, _ size: Int64) -> FileEntry { FileEntry(url: PathUtil.url("/tmp/fs1/\(name)"), isDirectory: false, size: size) }
    private func package(_ name: String) -> FileEntry { FileEntry(url: PathUtil.url("/tmp/fs1/\(name)"), isDirectory: false, isPackage: true) }
    private func result(_ bytes: Int64, items: Int = 1, unreadable: Int = 0) -> FolderSizeResult {
        FolderSizeResult(totals: FolderTotals(items: items, logicalBytes: bytes, allocatedBytes: bytes, unreadableFolders: unreadable), measuredAt: 0, walkSeconds: 0)
    }

    // MARK: text

    @Test func theListCellSaysCalculatingThenTheSize() {
        #expect(FolderSizeText.listCell(nil) == "Calculating…")
        #expect(FolderSizeText.listCell(result(3_200_000)) == Formatting.formatSize(3_200_000))
        #expect(FolderSizeText.listCell(result(0, items: 0)) == "Zero bytes", "an empty folder weighs nothing")
        #expect(FolderSizeText.listCell(result(0, items: 0, unreadable: 1)) == "--", "a folder nobody may open has no size")
        #expect(FolderSizeText.listCell(result(5_000, items: 3, unreadable: 1)) == Formatting.formatSize(5_000), "partly readable: what could be read")
    }

    @Test func calculatingShowsWhatTheWalkHasFoundSoFar() {
        #expect(FolderSizeText.calculating(soFar: nil) == "Calculating…")
        #expect(FolderSizeText.calculating(soFar: 0) == "Calculating…")
        #expect(FolderSizeText.calculating(soFar: 1_200_000_000) == "Calculating… \(Formatting.formatSize(1_200_000_000))")
    }

    @Test func thePreviewRowSaysCalculatingThenTheSizeAndLeavesThePlaceholderWhereThereIsNothingToSay() {
        #expect(FolderSizeText.previewRow(nil, isManualOnly: false, soFar: nil) == "Calculating…")
        #expect(FolderSizeText.previewRow(nil, isManualOnly: false, soFar: 1_200_000_000) == "Calculating… \(Formatting.formatSize(1_200_000_000))")
        #expect(FolderSizeText.previewRow(result(3_200_000), isManualOnly: false, soFar: nil) == Formatting.formatSize(3_200_000))
        #expect(FolderSizeText.previewRow(result(0, items: 0), isManualOnly: false, soFar: nil) == "Zero bytes")
        #expect(FolderSizeText.previewRow(nil, isManualOnly: true, soFar: nil) == nil, "a volume's root nobody asked to measure keeps the pane's own --")
        #expect(FolderSizeText.previewRow(result(9_000), isManualOnly: true, soFar: nil) == Formatting.formatSize(9_000), "once Calculate measured it, it is shown")
        #expect(FolderSizeText.previewRow(result(0, items: 0, unreadable: 1), isManualOnly: false, soFar: nil) == nil, "a folder nobody may open")
    }

    // MARK: policy

    @Test func aVolumeRootIsNotMeasuredOnItsOwn() {
        let mounts = ["/", "/Volumes/Samsung T7"]
        #expect(FolderSizePolicy.isManualOnly(PathUtil.url("/"), mounts: mounts))
        #expect(FolderSizePolicy.isManualOnly(PathUtil.url("/Volumes/Samsung T7"), mounts: mounts))
        #expect(FolderSizePolicy.isManualOnly(PathUtil.url("/Volumes/Anything"), mounts: []))
        #expect(!FolderSizePolicy.isManualOnly(PathUtil.url("/Volumes/Samsung T7/Photos"), mounts: mounts))
        #expect(!FolderSizePolicy.isManualOnly(PathUtil.url("/Users/demo/Documents"), mounts: mounts))
    }

    @Test func theCardFollowsTheOneSelectedFolderElseTheFoldersOwnPlace() {
        let here = PathUtil.url("/tmp/fs1")
        #expect(FolderSizePolicy.target(paneFolder: here, selectedEntry: folder("Documents")) == .init(url: folder("Documents").url, kind: .selected))
        #expect(FolderSizePolicy.target(paneFolder: here, selectedEntry: package("Tool.app")).kind == .selected, "a package weighs what its folder weighs")
        #expect(FolderSizePolicy.target(paneFolder: here, selectedEntry: file("a.txt", 1)) == .init(url: here, kind: .current))
        #expect(FolderSizePolicy.target(paneFolder: here, selectedEntry: nil) == .init(url: here, kind: .current))
    }

    @Test func theSelectionDemandNamesTheCardsFolderFirstAndLeavesVolumesOut() {
        let target = PathUtil.url("/tmp/fs1/Documents")
        let others = (0..<300).map { PathUtil.url("/tmp/fs1/f\($0)") }
        let demand = FolderSizePolicy.selectionDemand(target: target, selectedFolders: [target] + others, mounts: ["/"])
        #expect(demand.first == target && demand.count == 1 + FolderSizePolicy.selectionLimit - 1, "the target once, then the first selected folders up to the limit")
        #expect(FolderSizePolicy.selectionDemand(target: PathUtil.url("/"), selectedFolders: [], mounts: ["/"]).isEmpty, "a volume root waits for the Calculate button")
    }

    @Test func aListSortedBySizeReSortsInStepsNotOncePerAnswer() {
        #expect(FolderSizePolicy.sortInterval(forCount: 50) == 0.4)
        #expect(FolderSizePolicy.sortInterval(forCount: 100_000) == 2.5)
        #expect(FolderSizePolicy.sortInterval(forCount: 10_000_000) == 4)
    }

    // MARK: the bar

    @Test func theFoldersSliceIsTakenOutOfTheUsedSpace() {
        // the artboard: 582 GB of 994 GB used, 49 GB of it Documents → 53.7 % dark + 4.9 % light
        let bar = DiskBar.segments(total: 994_000_000_000, used: 582_000_000_000, highlight: 48_700_000_000)
        #expect(abs(bar.used - 0.5366) < 0.001 && abs(bar.highlight - 0.0490) < 0.001)
        #expect(abs(bar.usedTotal - 582.0 / 994.0) < 1e-9, "the dark and the light part together are the used space")
        #expect(!bar.highlightTooSmall)
    }

    @Test func aTinyFolderIsNotDrawn() {
        let tiny = DiskBar.segments(total: 994_000_000_000, used: 582_000_000_000, highlight: 1_300_000)
        #expect(tiny.highlight == 0 && tiny.highlightTooSmall)
        #expect(abs(tiny.used - 582.0 / 994.0) < 1e-9)
    }

    @Test func aSmallFolderIsAtLeastAVisibleSliver() {
        // 3.2 GB on a 1 TB disk is 0.32 %: drawn, never thinner than the minimum
        let bar = DiskBar.segments(total: 1_000_000_000_000, used: 500_000_000_000, highlight: 1_000_000_000)
        #expect(bar.highlight == DiskBar.minimumVisibleFraction && !bar.highlightTooSmall)
    }

    @Test func aFolderBiggerThanTheUsedSpaceIsClamped() {
        // logical sizes (sparse files, clones) can exceed what the disk holds
        let bar = DiskBar.segments(total: 100, used: 40, highlight: 90)
        #expect(bar.highlight == 0.4 && bar.used == 0)
    }

    @Test func noHighlightIsJustTheUsedBar() {
        let bar = DiskBar.segments(total: 100, used: 25, highlight: nil)
        #expect(bar == .init(used: 0.25, highlight: 0, highlightTooSmall: false))
        #expect(DiskBar.segments(total: 0, used: 0, highlight: 5) == .init(used: 0, highlight: 0, highlightTooSmall: false))
    }

    @Test func theCardsWords() {
        #expect(DiskBar.kicker(.selected) == "Selected folder" && DiskBar.kicker(.current) == "This folder")
        #expect(DiskBar.legend(name: "Documents", tooSmall: false) == "Light blue in the bar = Documents")
        #expect(DiskBar.legend(name: "Documents", tooSmall: true) == "Too small to show in the bar")
    }

    // MARK: sorting

    @Test func foldersSortByTheirMeasuredSizeAndUnmeasuredOnesGoLastBothWays() {
        let list = [
            file("big.bin", 5_000), file("small.txt", 10), folder("Media"), folder("Notes"), folder("Empty"), folder("Locked"),
        ]
        let sizes: [URL: Int64] = [folder("Media").url: 3_200, folder("Notes").url: 120, folder("Empty").url: 0]  // Locked: not measured
        let up = FolderSizeRanking.sorted(list, by: SortSpec(.size, ascending: true), sizes: sizes).map(\.name)
        #expect(up == ["Empty", "small.txt", "Notes", "Media", "big.bin", "Locked"])
        let down = FolderSizeRanking.sorted(list, by: SortSpec(.size, ascending: false), sizes: sizes).map(\.name)
        #expect(down == ["big.bin", "Media", "Notes", "small.txt", "Empty", "Locked"])
    }

    @Test func aLinkToAFolderIsNeverGivenItsTargetsSize() {
        let link = FileEntry(url: PathUtil.url("/tmp/fs1/link"), isDirectory: true, isSymlink: true)
        #expect(!link.hasMeasurableSize)
        let sorted = FolderSizeRanking.sorted([folder("big"), link], by: SortSpec(.size, ascending: false), sizes: [link.url: 99, folder("big").url: 5])
        #expect(sorted.map(\.name) == ["big", "link"], "the number under the link's URL is not used")
        #expect(FolderSizePolicy.target(paneFolder: PathUtil.url("/tmp/fs1"), selectedEntry: link).kind == .current)
    }

    @Test func theSortDoesNotLeaveMadeUpSizesOnTheEntries() {
        let list = [folder("A"), file("f", 1)]
        let sorted = FolderSizeRanking.sorted(list, by: SortSpec(.size), sizes: [folder("A").url: 99])
        #expect(sorted.first { $0.name == "A" }?.size == nil, "other views read entry.size: a folder keeps the nothing the listing gave it")
    }

    @Test func unmeasuredFoldersKeepTheirNameOrderAmongThemselves() {
        let list = [folder("b"), folder("c"), folder("a"), file("f", 1)]
        for ascending in [true, false] {
            let order = FolderSizeRanking.sorted(list, by: SortSpec(.size, ascending: ascending), sizes: [:]).map(\.name)
            #expect(order == ["f", "a", "b", "c"], "ascending \(ascending)")
        }
    }

    @Test func aBigListSortsTheSameThroughTheFastPath() {
        // above the fast-order threshold the entries are laid out by FastOrder first: the same rule must hold there
        var list: [FileEntry] = (0..<3_000).map { file("f\($0)", Int64($0 % 50) * 10) }
        var sizes: [URL: Int64] = [:]
        for i in 0..<300 {
            let dir = folder("d\(i)")
            list.append(dir)
            if i % 3 != 0 { sizes[dir.url] = Int64(i) * 7 }
        }
        for ascending in [true, false] {
            let fast = FolderSizeRanking.sorted(list, by: SortSpec(.size, ascending: ascending), sizes: sizes)
            let exact = FinderOrder.exactSorted(
                list.map { $0.isDirectoryOnDisk ? $0.withSize(sizes[$0.url] ?? -1) : $0 }, by: SortSpec(.size, ascending: ascending)
            ).map(\.name)
            #expect(fast.map(\.name) == exact, "ascending \(ascending)")
            let tail = fast.suffix(100)
            #expect(tail.allSatisfy { $0.isDirectory && sizes[$0.url] == nil }, "the 100 unmeasured folders are the last 100 rows")
        }
    }

    @Test func aNilSizeStillSortsFirstAscendingWhenNothingIsMeasuring() {
        // the plain listing (Show Folder Sizes off) is unchanged: a folder has no size and comes first ascending
        let list = [file("file", 10), folder("Folder"), file("big", 1000)]
        #expect(FinderOrder.sorted(list, by: SortSpec(.size)).map(\.name) == ["Folder", "file", "big"])
    }

    @Test func entryPipelineSortsByMeasuredSizesWhenGiven() {
        let list = [file("a", 50), folder("F"), folder("G")]
        let out = EntryPipeline.prepare(
            source: list, listed: list, hideHidden: false, sort: SortSpec(.size, ascending: false), previous: [], selection: [], prune: .none,
            folderSizes: [folder("F").url: 100, folder("G").url: 10])
        #expect(out.entries.map(\.name) == ["F", "a", "G"])
        let plain = EntryPipeline.prepare(
            source: list, listed: list, hideHidden: false, sort: SortSpec(.size, ascending: false), previous: [], selection: [], prune: .none)
        #expect(plain.entries.map(\.name) == ["a", "F", "G"], "without sizes the folders sort as before")
    }
}
