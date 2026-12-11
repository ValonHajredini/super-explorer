import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Status bar · wording")
struct StatusTextTests {
    @Test func itemsAndGroups() {
        #expect(StatusText.items(0) == "0 items")
        #expect(StatusText.items(1) == "1 item")
        #expect(StatusText.items(7) == "7 items")
        #expect(StatusText.items(7, groups: 3) == "7 items, 3 groups")
        #expect(StatusText.items(7, groups: 1) == "7 items, 1 group")
        #expect(StatusText.items(7, groups: 0) == "7 items")
        // the short wording drops the groups part
        #expect(StatusText.items(7, groups: 3, short: true) == "7 items")
    }

    @Test func aBigNumberIsGroupedTheWayTheRegionWritesIt() {
        let text = StatusText.items(100_000)
        #expect(text != "100000 items" && text.filter(\.isNumber) == "100000" && text.hasSuffix("items"), "\(text)")
    }

    @Test func selectedLongAndShort() {
        #expect(StatusText.selected(1) == "1 selected")
        #expect(StatusText.selected(12) == "12 selected")
        #expect(StatusText.selected(1, short: true) == "1 sel.")
        #expect(StatusText.selected(12, short: true) == "12 sel.")
    }

    private func summary(files: Int = 0, folders: Int = 0, fileBytes: Int64 = 0, folderBytes: Int64 = 0, unmeasured: Int? = nil) -> SelectionSummary {
        var s = SelectionSummary()
        s.files = files
        s.folders = folders
        s.fileBytes = fileBytes
        s.folderBytes = folderBytes
        s.unmeasuredFolders = unmeasured ?? folders
        return s
    }

    @Test func theSelectionSizeInBrackets() {
        #expect(StatusText.selectionSize(nil) == nil, "still adding up")
        #expect(StatusText.selectionSize(summary()) == nil, "nothing selected")
        let gb = StatusText.selectionSize(summary(files: 2, fileBytes: 3_200_000_000))!
        #expect(gb.hasPrefix("(3") && gb.hasSuffix("GB)") && gb.contains("2"), "\(gb)")
        #expect(StatusText.selectionSize(summary(files: 1, fileBytes: 184_000)) == "(184 KB)")
        #expect(StatusText.selectionSize(summary(files: 1, fileBytes: 0)) == "(Zero bytes)")
    }

    @Test func foldersNobodyHasMeasuredAreADashUntilFS1Exists() {
        #expect(StatusText.selectionSize(summary(folders: 2)) == "(—)")
        // files and folders: the files' size, as far as it is known
        #expect(StatusText.selectionSize(summary(files: 1, folders: 1, fileBytes: 184_000)) == "(184 KB)")
        // a measured folder counts
        #expect(StatusText.selectionSize(summary(folders: 1, folderBytes: 5_000_000, unmeasured: 0)) == "(5 MB)")
    }

    @Test func theSpokenSizeSaysWhyThereIsNone() {
        #expect(StatusText.selectionSizeSpoken(summary(folders: 1)) == "Folder sizes are not counted")
        #expect(StatusText.selectionSizeSpoken(summary(files: 1, fileBytes: 184_000)) == "184 KB")
        let partial = StatusText.selectionSizeSpoken(summary(files: 1, folders: 1, fileBytes: 184_000))!
        #expect(partial.hasPrefix("184 KB") && partial.contains("not counted"), "\(partial)")
    }

    @Test func volumeWording() {
        #expect(StatusText.volume(name: "Macintosh HD", available: 412_300_000_000, total: 994_000_000_000) == "Macintosh HD · 412 GB of 994 GB free")
        #expect(StatusText.volume(name: "Macintosh HD", available: 412_300_000_000, total: 994_000_000_000, short: true) == "412 GB free")
        // under a gigabyte the formatter's own unit
        #expect(StatusText.volume(name: "Stick", available: 640_000_000, total: 8_000_000_000, short: true) == "640 MB free")
        // nothing is said until both numbers are known, and free space never exceeds the volume
        #expect(StatusText.volume(name: "X", available: nil, total: 10) == nil)
        #expect(StatusText.volume(name: "X", available: 10, total: nil) == nil)
        #expect(StatusText.volume(name: "X", available: 5, total: 0) == nil)
        #expect(StatusText.volume(name: "Stick", available: 9_000_000_000, total: 8_000_000_000, short: true) == "8 GB free")
    }
}
