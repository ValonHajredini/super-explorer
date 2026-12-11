import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Get Info · the words")
struct GetInfoFormatTests {
    /// Digit grouping follows the Mac's region ("183,812" / "183.812" / "183 812"): compare the digits.
    private func digits(_ text: String) -> String { text.filter(\.isNumber) }

    @Test func aFileSaysItsBytesAndWhatItTakesOnTheDisk() {
        let small = GetInfoFormat.fileSize(logical: 28, allocated: 4096)
        #expect(small.primary == "28 bytes")
        #expect(small.secondary?.hasSuffix("on disk") == true)
        #expect(GetInfoFormat.fileSize(logical: 0, allocated: 0) == .init(primary: "Zero bytes", secondary: nil))
        #expect(GetInfoFormat.fileSize(logical: 1, allocated: 0).primary == "1 byte")

        let big = GetInfoFormat.fileSize(logical: 183_812, allocated: 184_320)
        #expect(big.primary.hasPrefix("184 KB (") && big.primary.hasSuffix(" bytes)"), "\(big.primary)")
        #expect(digits(big.primary) == "184" + "183812")
        #expect(big.secondary == "184 KB on disk")
    }

    @Test func aFolderSaysWhatItTakesAndHowManyItemsItHolds() {
        let totals = GetInfoFolderTotals(items: 3412, logicalBytes: 1_234_567_890, allocatedBytes: 1_240_000_000)
        let text = GetInfoFormat.folderSize(totals)
        #expect(text.primary.contains("on disk (") && text.primary.hasSuffix("items)"), "\(text.primary)")
        #expect(digits(text.primary).hasSuffix("3412"))
        #expect(digits(text.secondary ?? "") == "1234567890")
        #expect(GetInfoFormat.folderSize(.init(items: 1, logicalBytes: 0, allocatedBytes: 0)).primary == "Zero bytes on disk (1 item)")
        // a folder the walk could not read says so, and the numbers stay a floor
        let partial = GetInfoFormat.folderSize(.init(items: 2, logicalBytes: 10, allocatedBytes: 4096, unreadableFolders: 1))
        #expect(partial.primary.hasSuffix("some folders couldn’t be read"), "\(partial.primary)")
    }

    @Test func calculatingShowsProgress() {
        #expect(GetInfoFormat.calculating(itemsSoFar: 0) == .init(primary: "Calculating…", secondary: nil))
        let running = GetInfoFormat.calculating(itemsSoFar: 1204)
        #expect(running.primary == "Calculating…")
        #expect(running.secondary?.hasSuffix("items so far") == true)
    }

    @Test func theHeaderReadsKindSizeModified() {
        #expect(GetInfoFormat.headerKindAndSize(kind: "PDF document", size: "184 KB") == "PDF document — 184 KB")
        #expect(GetInfoFormat.headerKindAndSize(kind: "Folder", size: nil) == "Folder")
        let now = Date()
        #expect(GetInfoFormat.headerModified(now, now: now)?.hasPrefix("Modified: Today at ") == true)
        #expect(GetInfoFormat.headerModified(nil) == nil)
        #expect(GetInfoFormat.dateRow(nil) == "--")
        #expect(GetInfoFormat.windowTitle(name: "Report.pdf") == "Report.pdf Info")
    }

    @Test func kindsOfASelectionAreSummarisedMostFrequentFirst() {
        let kinds = ["Folder", "PNG image", "PNG image", "PDF document", "Folder", "PNG image"]
        #expect(GetInfoFormat.summarizeKinds(kinds) == "PNG image × 3, Folder × 2, PDF document")
        #expect(GetInfoFormat.summarizeKinds(["A", "B", "C", "D", "E", "F"], limit: 3) == "A, B, C, + 3 more")
        #expect(GetInfoFormat.summarizeKinds([]) == "")
    }

    @Test func severalItemsHaveACommonParentOrNone() {
        let a = URL(fileURLWithPath: "/tmp/x/a.txt")
        let b = URL(fileURLWithPath: "/tmp/x/b.txt")
        let c = URL(fileURLWithPath: "/tmp/y/c.txt")
        #expect(GetInfoFormat.commonParent(of: [a, b])?.path == "/tmp/x")
        #expect(GetInfoFormat.commonParent(of: [a, c]) == nil)
        #expect(GetInfoFormat.commonParent(of: []) == nil)
    }

    @Test func theHomeFolderIsATilde() {
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(GetInfoFormat.displayPath(URL(fileURLWithPath: "/Users/someone/Documents/a"), home: home) == "~/Documents/a")
        #expect(GetInfoFormat.displayPath(home, home: home) == "~")
        #expect(GetInfoFormat.displayPath(URL(fileURLWithPath: "/Users/someone2/x"), home: home) == "/Users/someone2/x")
    }

    @Test func moreInfoListsOnlyWhatTheFileHas() {
        var image = GetInfoMetadata()
        image.pixelWidth = 3024
        image.pixelHeight = 4032
        image.dpiX = 72
        image.dpiY = 72
        image.colorSpace = "RGB"
        image.hasAlpha = false
        let lines = GetInfoMoreInfo.lines(for: image)
        #expect(lines.map(\.id) == ["dimensions", "resolution", "color-space", "alpha"])
        #expect(lines.first?.value == "3024 × 4032")
        #expect(lines.first { $0.id == "resolution" }?.value == "72 dpi")
        #expect(lines.first { $0.id == "alpha" }?.value == "No")
        #expect(GetInfoMetadata().isEmpty)

        var movie = GetInfoMetadata()
        movie.durationSeconds = 205.4
        movie.pixelWidth = 1920
        movie.pixelHeight = 1080
        movie.codecs = ["H.264", "AAC"]
        #expect(GetInfoMoreInfo.lines(for: movie).map(\.id) == ["dimensions", "duration", "codecs"])
        #expect(GetInfoMoreInfo.lines(for: movie).first { $0.id == "duration" }?.value == "3:25")

        var pdf = GetInfoMetadata()
        pdf.pageCount = 12
        pdf.title = "Quarterly report"
        #expect(GetInfoMoreInfo.lines(for: pdf).map(\.value) == [digitsOf(12), "Quarterly report"])
    }

    private func digitsOf(_ n: Int) -> String { n.formatted(.number) }

    @Test func durationsAreWholeSeconds() {
        #expect(GetInfoMoreInfo.duration(7) == "0:07")
        #expect(GetInfoMoreInfo.duration(7.6) == "0:08")
        #expect(GetInfoMoreInfo.duration(3725) == "1:02:05")
        #expect(GetInfoMoreInfo.duration(0) == "0:00")
        #expect(GetInfoMoreInfo.resolution(72, 144) == "72 × 144 dpi")
    }

    @Test func theMetadataReaderIsChosenByTypeNotByGuessingForEveryFile() {
        #expect(GetInfoMoreInfo.source(contentType: "public.png", ext: "png", isFolder: false) == .image)
        #expect(GetInfoMoreInfo.source(contentType: "com.adobe.pdf", ext: "pdf", isFolder: false) == .pdf)
        #expect(GetInfoMoreInfo.source(contentType: "public.mp3", ext: "mp3", isFolder: false) == .audiovisual)
        #expect(GetInfoMoreInfo.source(contentType: "public.mpeg-4", ext: "mp4", isFolder: false) == .audiovisual)
        #expect(GetInfoMoreInfo.source(contentType: nil, ext: "mov", isFolder: false) == .audiovisual)
        #expect(GetInfoMoreInfo.source(contentType: "public.plain-text", ext: "txt", isFolder: false) == .none)
        #expect(GetInfoMoreInfo.source(contentType: "public.png", ext: "png", isFolder: true) == .none)
    }
}
