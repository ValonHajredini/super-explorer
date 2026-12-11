import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Status bar · selection size")
struct SelectionSizeTests {
    private func file(_ name: String, _ size: Int64?) -> FileEntry {
        FileEntry(url: PathUtil.url("/tmp/x/\(name)"), isDirectory: false, size: size)
    }
    private func folder(_ name: String) -> FileEntry { FileEntry(url: PathUtil.url("/tmp/x/\(name)"), isDirectory: true) }
    private func package(_ name: String) -> FileEntry { FileEntry(url: PathUtil.url("/tmp/x/\(name)"), isDirectory: false, isPackage: true) }

    @Test func filesAreSummedAtOnce() throws {
        let entries = [file("a", 1_000), file("b", 2_500), file("c", 7), folder("F")]
        let s = try #require(SelectionSize.summarize(selection: [entries[0].url, entries[1].url], entries: entries))
        #expect(s.files == 2 && s.folders == 0 && s.fileBytes == 3_500 && s.totalBytes == 3_500)
        #expect(s.hasKnownSize && s.isComplete && s.unlisted == 0)
    }

    @Test func foldersAndPackagesNeedASizeFromFS1() throws {
        let entries = [file("a", 100), folder("F"), package("P.app")]
        let urls = entries.map(\.url)
        // no FS1: only the file counts, the two folders are "not measured"
        let none = try #require(SelectionSize.summarize(selection: urls, entries: entries))
        #expect(none.files == 1 && none.folders == 2 && none.unmeasuredFolders == 2 && none.totalBytes == 100 && !none.isComplete)
        // FS1 measured one
        let some = try #require(SelectionSize.summarize(selection: urls, entries: entries, folderSize: { $0.lastPathComponent == "F" ? 900 : nil }))
        #expect(some.folderBytes == 900 && some.unmeasuredFolders == 1 && some.totalBytes == 1_000)
        // FS1 measured both
        let all = try #require(SelectionSize.summarize(selection: urls, entries: entries, folderSize: { _ in 50 }))
        #expect(all.isComplete && all.totalBytes == 200)
    }

    @Test func theUnmeasuredFoldersAreWhatFS1IsAskedFor() throws {
        let entries = (0..<300).map { folder("F\($0)") } + [file("a", 1)]
        let s = try #require(SelectionSize.summarize(selection: entries.map(\.url), entries: entries))
        #expect(s.unmeasuredFolders == 300 && s.unmeasuredSample.count == SelectionSummary.sampleLimit)
        #expect(s.unmeasuredSample.first == entries[0].url)
        let measured = try #require(SelectionSize.summarize(selection: entries.map(\.url), entries: entries, folderSize: { _ in 1 }))
        #expect(measured.unmeasuredSample.isEmpty)
    }

    @Test func aFolderOnlySelectionHasNoKnownSizeYet() throws {
        let entries = [folder("F"), folder("G")]
        let s = try #require(SelectionSize.summarize(selection: entries.map(\.url), entries: entries))
        #expect(!s.hasKnownSize && s.folders == 2)
    }

    @Test func aSelectedPathTheListingDoesNotHaveIsNotSized() throws {
        let entries = [file("a", 10)]
        let ghost = PathUtil.url("/tmp/x/new-file")
        let s = try #require(SelectionSize.summarize(selection: [entries[0].url, ghost], entries: entries))
        #expect(s.files == 1 && s.unlisted == 1 && s.totalBytes == 10)
    }

    @Test func aSymlinkIsTheLinkItself() throws {
        let link = FileEntry(url: PathUtil.url("/tmp/x/link"), isDirectory: false, isSymlink: true, size: 12)
        let s = try #require(SelectionSize.summarize(selection: [link.url], entries: [link]))
        #expect(s.files == 1 && s.totalBytes == 12)
    }

    @Test func nothingSelectedIsEmpty() throws {
        let s = try #require(SelectionSize.summarize(selection: [], entries: [file("a", 5)]))
        #expect(s == SelectionSummary())
    }

    @Test func aCancelledRunReturnsNothing() {
        let entries = (0..<10_000).map { file("f\($0)", 1) }
        let s = SelectionSize.summarize(selection: entries.map(\.url), entries: entries, isCancelled: { true })
        #expect(s == nil)
    }

    @Test func aHundredThousandSelectedItemsAreSummedQuickly() throws {
        let entries = (0..<100_000).map { file("file-\($0).dat", Int64($0)) }
        let urls = entries.map(\.url)
        let start = Date()
        let s = try #require(SelectionSize.summarize(selection: urls, entries: entries))
        let took = Date().timeIntervalSince(start)
        #expect(s.files == 100_000 && s.fileBytes == 4_999_950_000)
        #expect(took < 3, "took \(took) s")  // it runs off the main thread; this only guards against something quadratic
    }
}
