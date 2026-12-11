import Foundation
import Testing

@testable import SuperExplorerCore

private func entry(_ name: String, dir: Bool = false, size: Int64? = nil, modified: Double? = nil, kind: String? = nil)
    -> FileEntry
{
    FileEntry(
        url: URL(fileURLWithPath: "/t/\(name)", isDirectory: false), isDirectory: dir,
        size: dir ? nil : size, modified: modified.map { Date(timeIntervalSince1970: $0) }, kind: kind)
}

@Suite("Finder order")
struct SortingTests {
    @Test func numbersCompareAsNumbers() {
        let names = ["file10", "file2", "file1", "file20"].map { entry($0) }
        #expect(FinderOrder.sorted(names).map(\.name) == ["file1", "file2", "file10", "file20"])
    }

    @Test func caseAndAccentsAreIgnoredForPlacement() {
        let names = ["Zebra", "éclair", "apple", "Banana", "Éclat"].map { entry($0) }
        let sorted = FinderOrder.sorted(names).map(\.name)
        #expect(sorted.first == "apple")
        #expect(sorted.last == "Zebra")
        // "éclair" sits between Banana and the other e-word, not after Zebra the way a byte compare would put it
        #expect(sorted.firstIndex(of: "éclair")! > sorted.firstIndex(of: "Banana")!)
        #expect(sorted.firstIndex(of: "éclair")! < sorted.firstIndex(of: "Zebra")!)
    }

    @Test func foldersAreMixedWithFilesByDefault() {
        let list = [entry("b.txt"), entry("Alpha", dir: true), entry("a.txt"), entry("Zed", dir: true)]
        #expect(FinderOrder.sorted(list).map(\.name) == ["a.txt", "Alpha", "b.txt", "Zed"])
    }

    @Test func foldersFirstGroupsThemOnTop() {
        let list = [entry("b.txt"), entry("Zed", dir: true), entry("a.txt"), entry("Alpha", dir: true)]
        #expect(FinderOrder.sorted(list, foldersFirst: true).map(\.name) == ["Alpha", "Zed", "a.txt", "b.txt"])
    }

    @Test func descendingReversesButTiesStayByName() {
        let list = [entry("b", size: 5), entry("a", size: 5), entry("c", size: 9)]
        let sorted = FinderOrder.sorted(list, by: SortSpec(.size, ascending: false))
        #expect(sorted.map(\.name) == ["c", "a", "b"])
    }

    @Test func sizeSortsUnknownSizesFirstAscending() {
        let list = [entry("file", size: 10), entry("Folder", dir: true), entry("big", size: 1000)]
        #expect(FinderOrder.sorted(list, by: SortSpec(.size)).map(\.name) == ["Folder", "file", "big"])
    }

    @Test func dateSortUsesModificationTime() {
        let list = [entry("old", modified: 100), entry("new", modified: 900), entry("mid", modified: 500)]
        #expect(FinderOrder.sorted(list, by: SortSpec(.dateModified, ascending: false)).map(\.name) == ["new", "mid", "old"])
    }

    @Test func kindSortGroupsByKindThenName() {
        let list = [entry("z.pdf", kind: "PDF document"), entry("a.txt", kind: "Plain text"), entry("b.pdf", kind: "PDF document")]
        #expect(FinderOrder.sorted(list, by: SortSpec(.kind)).map(\.name) == ["b.pdf", "z.pdf", "a.txt"])
    }
}
