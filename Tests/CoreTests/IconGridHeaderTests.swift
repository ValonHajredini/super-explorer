import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("V1 · the grid's header line, sort title and kind badges")
struct IconGridHeaderTests {
    private func folder(_ name: String) -> FileEntry { FileEntry(url: URL(fileURLWithPath: "/f/\(name)"), isDirectory: true) }
    private func file(_ name: String) -> FileEntry { FileEntry(url: URL(fileURLWithPath: "/f/\(name)"), isDirectory: false, size: 10) }
    private func app(_ name: String) -> FileEntry { FileEntry(url: URL(fileURLWithPath: "/f/\(name)"), isDirectory: false, isPackage: true) }

    @Test func countsFoldersAndFilesAsOnTheArtboard() {
        let entries = ["Desktop", "Documents", "Downloads", "Public"].map(folder) + ["a.pdf", "b.md", "c.xlsx", "d.jpg", "e.sh"].map(file)
        #expect(GridSummary.text(entries: entries) == "4 folders · 5 files")
        #expect(GridSummary.text(entries: entries, groups: 3) == "3 groups · 4 folders · 5 files")
        #expect(GridSummary.text(entries: [folder("A"), file("a.txt")], groups: 1) == "1 group · 1 folder · 1 file")
        #expect(GridSummary.text(entries: []) == "0 folders · 0 files")
    }

    @Test func aFolderOfAppsSaysApps() {
        #expect(GridSummary.text(entries: [app("Mail.app"), app("Maps.app")]) == "2 apps")
        #expect(GridSummary.text(entries: [folder("Utilities"), app("Mail.app")]) == "1 folder · 1 app")
        // another package is a file; apps mixed with files are files
        #expect(GridSummary.text(entries: [app("Mail.app"), file("a.txt"), app("P.xcodeproj")]) == "0 folders · 3 files")
    }

    @Test func theSortTitleNamesTheKeyAndItsDirection() {
        #expect(GridSort.title(for: SortSpec(.kind)) == "Sort: Kind, then name")
        #expect(GridSort.title(for: SortSpec(.name)) == "Sort: Name")
        #expect(GridSort.title(for: SortSpec(.dateModified, ascending: false)) == "Sort: Date Modified (descending)")
        #expect(GridSort.title(for: SortSpec(.size)) == "Sort: Size")
        #expect(Set(GridSort.keys) == Set(SortKey.allCases))
    }

    @Test func badgesAreTheExtensionInCapitals() {
        #expect(KindBadge.label(for: file("invoice-2026-11.pdf")) == "PDF")
        #expect(KindBadge.label(for: file("notes.md")) == "MD")
        #expect(KindBadge.label(for: file("budget.XLSX")) == "XLSX")
        #expect(KindBadge.label(for: file("backup.sh")) == "SH")
        #expect(KindBadge.label(for: file("page.markdown")) == "MARK")
    }

    @Test func picturesFoldersPackagesAndBareNamesHaveNoBadge() {
        #expect(KindBadge.label(for: file("desk-setup.jpg")) == nil)
        #expect(KindBadge.label(for: file("clip.mov")) == nil)
        #expect(KindBadge.label(for: folder("Archive.old")) == nil)
        #expect(KindBadge.label(for: app("Mail.app")) == nil)
        #expect(KindBadge.label(for: file("Makefile")) == nil)
        #expect(KindBadge.label(for: file(".gitignore")) == nil)
    }

    @Test func badgeTonesFollowTheKind() {
        #expect(KindBadge.tone(forExtension: "pdf") == .red)
        #expect(KindBadge.tone(forExtension: "XLSX") == .green)
        #expect(KindBadge.tone(forExtension: "sh") == .blue)
        #expect(KindBadge.tone(forExtension: "zip") == .purple)
        #expect(KindBadge.tone(forExtension: "mp3") == .teal)
        #expect(KindBadge.tone(forExtension: "md") == .gray)
        #expect(KindBadge.tone(forExtension: "xyz123") == .gray)
    }
}
