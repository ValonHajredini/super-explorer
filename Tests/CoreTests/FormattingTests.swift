import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Formatting")
struct FormattingTests {
    private let en = Locale(identifier: "en_US")

    @Test func sizesUseTheSystemByteCountStyle() {
        #expect(Formatting.formatSize(0) == "Zero bytes")
        #expect(Formatting.formatSize(1) == "1 byte")
        #expect(Formatting.formatSize(532) == "532 bytes")
        #expect(Formatting.formatSize(184_000) == "184 KB")
        #expect(Formatting.formatSize(42_000) == "42 KB")
        #expect(Formatting.formatSize(1_000_000) == "1 MB")
        #expect(Formatting.formatSize(999_600) == "1 MB")  // never "1000 KB"
        #expect(Formatting.formatSize(-1) == "--")
        // GB keeps one decimal; the separator is the user's region's ("3.2" or "3,2")
        let gb = Formatting.formatSize(3_200_000_000)
        #expect(gb.hasSuffix("GB") && (gb.hasPrefix("3.2") || gb.hasPrefix("3,2")), "\(gb)")
    }

    private var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    private func date(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
        utc.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    @Test func datesReadLikeFindersDateModified() {
        let now = date(2026, 12, 11, 15, 0)
        // the clock and the date format come from the system's formatters (ICU), so assert the shape, not the padding
        let gb = Locale(identifier: "en_GB")
        let today = Formatting.formatDate(date(2026, 12, 11, 2, 41), now: now, calendar: utc, locale: gb)
        #expect(today.hasPrefix("Today at ") && today.hasSuffix("2:41"), "\(today)")
        let yesterday = Formatting.formatDate(date(2026, 12, 10, 23, 10), now: now, calendar: utc, locale: gb)
        #expect(yesterday.hasPrefix("Yesterday at ") && yesterday.hasSuffix("23:10"), "\(yesterday)")
        let older = Formatting.formatDate(date(2026, 12, 2, 8, 0), now: now, calendar: utc, locale: gb)
        #expect(older.hasPrefix("2 Dec 2026 at ") && older.hasSuffix("8:00"), "\(older)")
        let old = Formatting.formatDate(date(2024, 3, 14, 8, 0), now: now, calendar: utc, locale: gb)
        #expect(old.hasPrefix("14 Mar 2024 at "), "\(old)")
    }

    @Test func theClockFollowsTheRegion() {
        let now = date(2026, 12, 11, 15, 0)
        // a 12-hour region reads "2:41 pm", whatever the app's own preference — the user's setting wins
        let us = Formatting.formatDate(date(2026, 12, 11, 14, 41), now: now, calendar: utc, locale: Locale(identifier: "en_US"))
        #expect(us.hasPrefix("Today at 2:41") && us.lowercased().contains("pm"), "\(us)")
        let de = Formatting.formatDate(date(2026, 12, 11, 14, 41), now: now, calendar: utc, locale: Locale(identifier: "de_DE"))
        #expect(de.hasSuffix("14:41") && !de.lowercased().contains("pm"), "\(de)")
    }

    @Test func yesterdayAcrossAMonthBoundary() {
        let now = date(2026, 12, 1, 9, 0)
        #expect(Formatting.formatDate(date(2026, 11, 30, 18, 5), now: now, calendar: utc, locale: en).hasPrefix("Yesterday at "))
    }

    @Test func itemAndSelectionCounts() {
        #expect(Formatting.itemCount(0) == "0 items")
        #expect(Formatting.itemCount(1) == "1 item")
        #expect(Formatting.itemCount(12) == "12 items")
        #expect(Formatting.selectedCount(3) == "3 selected")
    }

    @Test func sizeCellIsThePlaceholderForFoldersAndPackages() {
        let folder = FileEntry(url: URL(fileURLWithPath: "/t/Alpha"), isDirectory: true)
        let package = FileEntry(url: URL(fileURLWithPath: "/t/Foo.app"), isDirectory: false, isPackage: true)
        let file = FileEntry(url: URL(fileURLWithPath: "/t/a.pdf"), isDirectory: false, size: 184_000)
        #expect(Formatting.sizeText(for: folder) == "--")
        #expect(Formatting.sizeText(for: package) == "--")
        #expect(Formatting.sizeText(for: file).hasPrefix("184 "))
    }
}
