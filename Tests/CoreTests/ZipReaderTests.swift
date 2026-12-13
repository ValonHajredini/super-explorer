import Foundation
import Testing

@testable import SuperExplorerCore

/// Reading an archive's table of contents (P4): names, sizes, folders and dates from the central directory alone, ZIP64, a stub in
/// front, the limit and the count past it, and an archive that is not one.
@Suite("ZIP — the table of contents")
struct ZipReaderTests {
    @Test func listsNamesSizesFoldersAndDates() throws {
        var zip = ZipBuilder()
        zip.folder("fonts/")
        zip.file("fonts/LICENSE.txt", String(repeating: "L", count: 4000), deflate: true)
        zip.file("fonts/Inter/Inter.ttf", String(repeating: "I", count: 804_000), deflate: true)
        let listing = try ZipReader.list(ZipMemorySource(zip.build()), limit: 100)

        #expect(listing.total == 3 && !listing.truncated)
        #expect(listing.entries.map(\.name) == ["fonts/", "fonts/LICENSE.txt", "fonts/Inter/Inter.ttf"])
        #expect(listing.entries.map(\.isDirectory) == [true, false, false])
        #expect(listing.entries[2].size == 804_000)
        #expect(listing.entries[2].packedSize < 20_000, "deflate: the packed size is what the archive holds, not the file's size")
        #expect(listing.entries[0].size == 0 && listing.entries[0].packedSize == 0)
        let modified = try #require(listing.entries[1].modified)
        #expect(abs(modified.timeIntervalSince1970 - 1_700_000_000) < 24 * 3600, "the DOS date, read back")
    }

    @Test func macOSMetadataIsNeitherListedNorCounted() throws {
        var zip = ZipBuilder()
        zip.file("a.txt", "a")
        zip.file("__MACOSX/._a.txt", "meta")
        zip.file("._b.txt", "meta")
        zip.file("sub/._c.txt", "meta")
        zip.file("b.txt", "b")
        let listing = try ZipReader.list(ZipMemorySource(zip.build()), limit: 100)
        #expect(listing.entries.map(\.name) == ["a.txt", "b.txt"] && listing.total == 2)
    }

    @Test func utf8NamesAreRead() throws {
        var zip = ZipBuilder()
        zip.file("Übersicht/größe.txt", "x")
        zip.file("日本語/ファイル.txt", "x")
        let listing = try ZipReader.list(ZipMemorySource(zip.build()), limit: 100)
        #expect(listing.entries.map(\.name) == ["Übersicht/größe.txt", "日本語/ファイル.txt"])
    }

    @Test func zip64RecordsAreFollowed() throws {
        var zip = ZipBuilder()
        zip.zip64 = true
        zip.file("big/one.bin", String(repeating: "1", count: 5000), deflate: true)
        zip.file("big/two.txt", "two")
        let listing = try ZipReader.list(ZipMemorySource(zip.build()), limit: 100)
        #expect(listing.entries.map(\.name) == ["big/one.bin", "big/two.txt"])
        #expect(listing.entries.map(\.size) == [5000, 3], "sizes come from the ZIP64 extra field, not the 0xFFFFFFFF in the record")
        #expect(listing.entries[1].localHeaderOffset > 0)
        // and it extracts: the offsets are right too
        let plan = try ZipExtractor.plan(ZipMemorySource(zip.build()), archiveName: "z.zip")
        #expect(plan.items.count == 2)
    }

    @Test func aStubInFrontOfTheArchiveMovesEveryOffset() throws {
        var zip = ZipBuilder()
        zip.stub = Array("#!/bin/sh\nexec unzip\n".utf8) + [UInt8](repeating: 0, count: 100)
        zip.file("a.txt", "alpha")
        zip.file("b.txt", "beta", deflate: true)
        let bytes = zip.build()
        let listing = try ZipReader.list(ZipMemorySource(bytes), limit: 10)
        #expect(listing.entries.map(\.name) == ["a.txt", "b.txt"])
        #expect(listing.entries[0].localHeaderOffset == UInt64(zip.stub.count), "corrected by what sits in front")
    }

    @Test func theLimitKeepsTheFirstEntriesAndCountsTheRest() throws {
        var zip = ZipBuilder()
        for i in 0..<1000 { zip.file("many/f\(i).txt", "\(i)") }
        let listing = try ZipReader.list(ZipMemorySource(zip.build()), limit: 100)
        #expect(listing.entries.count == 100 && listing.total == 1000 && listing.truncated)
        #expect(listing.entries.first?.name == "many/f0.txt" && listing.entries.last?.name == "many/f99.txt")
        #expect(ArchiveText.moreNote(shown: 100, total: 1000) == "and 900 more")
        #expect(ArchiveText.moreNote(shown: 100, total: 100) == nil)
    }

    @Test func aThousandEntriesAreAllThereWhenTheLimitAllowsIt() throws {
        var zip = ZipBuilder()
        for i in 0..<1000 { zip.file("d\(i % 10)/f\(i).txt", "\(i)") }
        let listing = try ZipReader.list(ZipMemorySource(zip.build()), limit: 10_000)
        #expect(listing.entries.count == 1000 && listing.total == 1000 && !listing.truncated)
    }

    @Test func anEmptyArchiveHasNoEntries() throws {
        let listing = try ZipReader.list(ZipMemorySource(ZipBuilder().build()), limit: 10)
        #expect(listing.entries.isEmpty && listing.total == 0)
    }

    @Test func theArchiveCommentDoesNotHideTheEndRecord() throws {
        var zip = ZipBuilder()
        zip.file("a.txt", "a")
        zip.comment = String(repeating: "PK\u{05}\u{06} not a record ", count: 400)  // contains the end signature itself
        let listing = try ZipReader.list(ZipMemorySource(zip.build()), limit: 10)
        #expect(listing.entries.map(\.name) == ["a.txt"])
    }

    // MARK: not an archive

    @Test func textThatIsNotAnArchiveIsNotAZip() {
        #expect(throws: ZipError.notAZip) { try ZipReader.list(ZipMemorySource(Array("this is text, not a zip archive".utf8)), limit: 10) }
        #expect(throws: ZipError.notAZip) { try ZipReader.list(ZipMemorySource([]), limit: 10) }
        #expect(throws: ZipError.notAZip) { try ZipReader.list(ZipMemorySource([UInt8](repeating: 0, count: 5000)), limit: 10) }
    }

    @Test func anArchiveCutShortIsRefusedNotCrashed() throws {
        var zip = ZipBuilder()
        for i in 0..<20 { zip.file("f\(i).txt", String(repeating: "x", count: 200)) }
        let whole = zip.build()
        // every prefix of the file: some are "not a zip", some "damaged" — none may crash or hang
        for cut in stride(from: 0, to: whole.count, by: 37) {
            _ = try? ZipReader.list(ZipMemorySource(Array(whole[0..<cut])), limit: 100)
        }
        #expect(throws: ZipError.self) { try ZipReader.list(ZipMemorySource(Array(whole[0..<(whole.count - 30)])), limit: 100) }
    }

    @Test func aDirectoryThatLiesAboutItsPlaceIsDamagedNotARead() throws {
        var zip = ZipBuilder()
        zip.file("a.txt", "a")
        var bytes = zip.build()
        // the end record's "directory offset" points far beyond the file
        let eocd = bytes.count - 22
        bytes[eocd + 16] = 0xFF; bytes[eocd + 17] = 0xFF; bytes[eocd + 18] = 0xFF; bytes[eocd + 19] = 0x7F
        #expect(throws: ZipError.self) { try ZipReader.list(ZipMemorySource(bytes), limit: 10) }
        // a record whose signature is wrong
        var broken = zip.build()
        let start = broken.count - 22 - 46 - 5
        broken[start] = 0x00
        #expect(throws: ZipError.self) { try ZipReader.list(ZipMemorySource(broken), limit: 10) }
    }

    @Test func aHugeArchiveIsListedWithoutReadingItsData() throws {
        // a sparse file: a 5 GB "archive" whose table of contents is at the far end — reading it must cost a few KB, not 5 GB
        let box = try Sandbox()
        let url = box.url("huge.zip")
        let size: UInt64 = 5 * 1024 * 1024 * 1024
        var big = ZipBuilder()
        big.zip64 = true
        big.items = [ZipBuilder.Item(name: "movie.bin", data: [], method: 0, mode: 0o100644, declaredSize: size)]
        let tail = big.build()
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: size)          // the middle is a hole: no disk is used
        try handle.seek(toOffset: size)
        try handle.write(contentsOf: Data(tail))
        let started = Date()
        let listing = try ZipReader.list(url: url, limit: 10_000)
        #expect(Date().timeIntervalSince(started) < 1, "reading the table of contents of a 5 GB file is instant")
        #expect(listing.entries.map(\.name) == ["movie.bin"] && listing.entries[0].size == size)
    }

    @Test func archiveExtensionsAreWhatTheRendererClaims() {
        #expect(ZipNames.isArchiveExtension("zip") && ZipNames.isArchiveExtension("JAR") && ZipNames.isArchiveExtension("epub"))
        #expect(!ZipNames.isArchiveExtension("docx") && !ZipNames.isArchiveExtension("xlsx"), "documents keep their own previews")
        #expect(!ZipNames.isArchiveExtension("txt") && !ZipNames.isArchiveExtension(""))
    }

    @Test func legacyNamesAreReadAsCodePage437() {
        // 0x82 = é, 0x81 = ü in CP437, and not valid UTF-8
        #expect(ZipNames.decode([0x63, 0x61, 0x66, 0x82, 0x2E, 0x74, 0x78, 0x74], utf8Flag: false) == "café.txt")
        #expect(ZipNames.decode(Array("plain.txt".utf8), utf8Flag: false) == "plain.txt")
        #expect(ZipNames.decode(Array("é.txt".utf8), utf8Flag: false) == "é.txt", "valid UTF-8 is read as UTF-8 even without the flag")
    }
}

@Suite("ZIP — the tree the preview shows")
struct ZipTreeTests {
    func tree(_ build: (inout ZipBuilder) -> Void, limit: Int = 10_000) throws -> ZipTree {
        var zip = ZipBuilder()
        build(&zip)
        return ZipTree(try ZipReader.list(ZipMemorySource(zip.build()), limit: limit))
    }

    @Test func foldersComeFirstAndNamesSortTheWayFinderDoes() throws {
        let t = try tree {
            $0.file("file10.txt", "x"); $0.file("file2.txt", "x"); $0.file("Zeta.txt", "x"); $0.file("alpha.txt", "x")
            $0.folder("zdir/"); $0.folder("Adir/")
        }
        #expect(t.roots.map(\.name) == ["Adir", "zdir", "alpha.txt", "file2.txt", "file10.txt", "Zeta.txt"])
    }

    @Test func foldersTheArchiveNeverListedAreImpliedByTheirFiles() throws {
        let t = try tree { $0.file("a/b/c.txt", "12345"); $0.file("a/d.txt", "123") }
        #expect(t.roots.map(\.name) == ["a"])
        let a = try #require(t.node("a"))
        #expect(a.isFolder && a.size == 8 && a.descendantCount == 3, "b, c.txt, d.txt")
        #expect(a.children.map(\.name) == ["b", "d.txt"])
        #expect(t.node("a/b/c.txt")?.size == 5 && t.node("a/b/c.txt")?.isFolder == false)
        #expect(t.node("a/zzz") == nil)
    }

    @Test func aLoneTopLevelFolderIsOpenedAndSoIsALoneFolderInIt() throws {
        let one = try tree { $0.file("fonts/Inter/x.ttf", "x"); $0.file("fonts/Inter/y.ttf", "y") }
        #expect(one.initiallyExpanded == ["fonts", "fonts/Inter"])
        let two = try tree { $0.file("a.txt", "x"); $0.file("d/b.txt", "y") }
        #expect(two.initiallyExpanded.isEmpty, "several top-level rows: nothing is opened")
        let mixed = try tree { $0.file("d/a.txt", "x"); $0.file("d/sub/b.txt", "x") }
        #expect(mixed.initiallyExpanded == ["d"], "d holds a file as well, so the opening stops there")
    }

    @Test func aFileAndAFolderOfTheSameNameShareOneRowAndSizesAreNotDoubled() throws {
        let t = try tree { $0.file("x", "12"); $0.file("x/inside.txt", "123") }
        #expect(t.roots.count == 1 && t.roots[0].isFolder && t.roots[0].size == 3 + 0, "the folder wins; the file of that name is dropped")
    }

    @Test func aCutListingKnowsHowMuchIsMissing() throws {
        let t = try tree({ zip in for i in 0..<50 { zip.file("f\(i).txt", "x") } }, limit: 20)
        #expect(t.shown == 20 && t.total == 50)
        #expect(ArchiveText.moreNote(shown: t.shown, total: t.total) == "and 30 more")
    }

    @Test func theCountIsTheRowsOfTheTreeHoweverTheArchiveWasPacked() throws {
        // the same content, once with its folders listed and once with the folders only implied by the files' paths
        let listed = try tree { $0.folder("docs/"); $0.file("docs/guide.md", "x"); $0.file("notes.txt", "x") }
        let implied = try tree { $0.file("docs/guide.md", "x"); $0.file("notes.txt", "x") }
        #expect(listed.total == 3 && implied.total == 2, "the archives' own entry counts differ")
        #expect(listed.itemCount == 3 && implied.itemCount == 3, "docs, guide.md, notes.txt — \(listed.itemCount) / \(implied.itemCount)")
        // a cut list: its rows, plus what was left out
        let cut = try tree({ zip in for i in 0..<50 { zip.file("logs/f\(i).txt", "x") } }, limit: 20)
        #expect(cut.itemCount == 51, "the folder, the 20 files listed and the 30 that are not — \(cut.itemCount)")
        let empty = try tree { _ in }
        #expect(empty.itemCount == 0)
    }

    @Test func hostileNamesAreOnlyTextInTheTree() throws {
        let t = try tree { $0.file("../../evil.txt", "x"); $0.file("/abs/path.txt", "x") }
        #expect(t.roots.map(\.name).sorted() == ["..", "abs"], "listing never touches the disk; extraction is what refuses them")
    }

    @Test func theTableOfLegacyCharactersIsComplete() {
        #expect(ZipNames.cp437.count == 128)
    }

    @Test func aReadThatIsCancelledStopsWithCancellationError() throws {
        var zip = ZipBuilder()
        for i in 0..<3000 { zip.file("f\(i).txt", "x") }
        let source = ZipMemorySource(zip.build())
        var asked = 0
        #expect(throws: CancellationError.self) {
            _ = try ZipReader.list(source, limit: 10) { asked += 1; return asked > 1 }
        }
    }

    @Test func detailsLinesReadLikeFinders() {
        let when = Date(timeIntervalSince1970: 1_700_000_000)
        let file = ArchiveText.details(size: 804_000, packed: 301_000, isFolder: false, itemCount: 0, modified: when, now: when)
        #expect(file.hasPrefix("804 KB · packed 301 KB"), "\(file)")
        #expect(ArchiveText.details(size: 5, packed: 5, isFolder: false, itemCount: 0, modified: nil) == "5 bytes")
        #expect(ArchiveText.details(size: 2048, packed: 0, isFolder: true, itemCount: 3, modified: nil).hasPrefix("3 items"))
    }
}
