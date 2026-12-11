import Foundation
import Testing

@testable import SuperExplorerCore

/// S2 — the filter rules: Kind families, Date Modified ranges, Size, and AND.
@Suite("Search filters")
struct SearchFilterTests {
    static var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Berlin")!
        return c
    }
    /// Wed 11 Dec 2026, 15:30 in Berlin.
    static let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 11, hour: 15, minute: 30))!

    static func day(_ y: Int, _ m: Int, _ d: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: hour))!
    }

    static func file(_ name: String, size: Int64? = 100, modified: Date? = now, type: String? = nil) -> FileEntry {
        FileEntry(url: URL(fileURLWithPath: "/tmp/x/\(name)"), isDirectory: false, size: size, modified: modified, contentTypeIdentifier: type)
    }

    static func folder(_ name: String, modified: Date? = now) -> FileEntry {
        FileEntry(url: URL(fileURLWithPath: "/tmp/x/\(name)", isDirectory: true), isDirectory: true, modified: modified)
    }

    static func set(_ filters: [SearchFilter]) -> SearchFilterSet { SearchFilterSet(filters, now: now, calendar: calendar) }

    // MARK: kind

    @Test func everyKindHasItsFamilyOfExtensions() {
        let samples: [(String, SearchKind)] = [
            ("photo.JPG", .image), ("logo.svg", .image), ("shot.heic", .image), ("scan.pdf", .pdf), ("notes.txt", .document),
            ("readme.md", .document), ("budget.xlsx", .document), ("talk.key", .document), ("main.swift", .code), ("app.tsx", .code),
            ("Makefile.sh", .code), ("backup.zip", .archive), ("disk.dmg", .archive), ("song.mp3", .audio), ("voice.m4a", .audio),
            ("clip.mov", .video), ("film.mkv", .video),
        ]
        for (name, kind) in samples {
            #expect(SearchKind.family(of: Self.file(name)) == kind, "\(name)")
            #expect(kind.matches(Self.file(name)), "\(name)")
            for other in SearchKind.allCases where other != kind { #expect(!other.matches(Self.file(name)), "\(name) is not \(other)") }
        }
    }

    @Test func aFolderIsAFolderAndNothingElse() {
        let folder = Self.folder("Photos.d")
        #expect(SearchKind.folder.matches(folder))
        for kind in SearchKind.allCases where kind != .folder { #expect(!kind.matches(folder)) }
        // a file with a folder-like name is no folder
        #expect(!SearchKind.folder.matches(Self.file("readme")))
    }

    @Test func aPackageIsAFileJudgedByItsExtension() {
        let pages = FileEntry(url: URL(fileURLWithPath: "/tmp/x/Plan.pages"), isDirectory: false, isPackage: true)
        let app = FileEntry(url: URL(fileURLWithPath: "/tmp/x/Tools.app"), isDirectory: false, isPackage: true)
        #expect(SearchKind.document.matches(pages) && !SearchKind.folder.matches(pages))
        #expect(SearchKind.family(of: app) == nil)
    }

    @Test func anExtensionTheTableLacksIsAskedOfTheSystemType() {
        #expect(SearchKind.family(of: Self.file("shot.unknownimg", type: "public.png")) == .image)
        #expect(SearchKind.family(of: Self.file("track.unknownsnd", type: "public.mp3")) == .audio)
        #expect(SearchKind.family(of: Self.file("clip.unknownmov", type: "com.apple.quicktime-movie")) == .video)
        #expect(SearchKind.family(of: Self.file("a.unknowndoc", type: "public.plain-text")) == .document)
        #expect(SearchKind.family(of: Self.file("a.unknownsrc", type: "public.swift-source")) == .code)
        #expect(SearchKind.family(of: Self.file("data.unknown", type: "public.data")) == nil)
        #expect(SearchKind.family(of: Self.file("data.unknown")) == nil)
        // the table wins over the type: a .ts file is TypeScript even though the system may call it a transport stream
        #expect(SearchKind.family(of: Self.file("index.ts", type: "public.mpeg-2-transport-stream")) == .code)
    }

    @Test func theKindFilterRejectsByExtensionOnlyWhenItIsSure() {
        let image = Self.set([.kind(.image)])
        #expect(image.rejects(fileExtension: "pdf") && image.rejects(fileExtension: "swift"))
        #expect(!image.rejects(fileExtension: "png"))
        #expect(!image.rejects(fileExtension: "mystery"), "an extension the table does not know may still be an image by its type")
        #expect(Self.set([.kind(.folder)]).rejects(fileExtension: "png"), "a regular file is never a folder")
        #expect(!Self.set([]).rejects(fileExtension: "png"))
        // never sure → never wrong: whatever it rejects, the final test rejects too
        for name in ["a.png", "a.pdf", "a.swift", "a.zip", "a.mp3", "a.mov", "a.txt", "a.mystery"] {
            for kind in SearchKind.allCases {
                let filters = Self.set([.kind(kind)])
                let entry = Self.file(name)
                if filters.rejects(fileExtension: entry.ext) { #expect(!filters.accepts(entry), "\(name) / \(kind)") }
            }
        }
    }

    // MARK: date

    @Test func todayIsSinceMidnight() {
        let r = SearchDateRange.today
        #expect(r.contains(Self.day(2026, 12, 11, hour: 0), now: Self.now, calendar: Self.calendar))
        #expect(r.contains(Self.now, now: Self.now, calendar: Self.calendar))
        #expect(!r.contains(Self.day(2026, 12, 10, hour: 23), now: Self.now, calendar: Self.calendar))
    }

    @Test func lastSevenAndThirtyDaysAreRolling() {
        let seven = SearchDateRange.last7Days, thirty = SearchDateRange.last30Days
        let c = Self.calendar
        #expect(seven.contains(Self.now.addingTimeInterval(-6.9 * 86_400), now: Self.now, calendar: c))
        #expect(!seven.contains(Self.now.addingTimeInterval(-7.1 * 86_400), now: Self.now, calendar: c))
        #expect(thirty.contains(Self.now.addingTimeInterval(-29 * 86_400), now: Self.now, calendar: c))
        #expect(!thirty.contains(Self.now.addingTimeInterval(-31 * 86_400), now: Self.now, calendar: c))
    }

    @Test func thisYearIsSinceTheFirstOfJanuary() {
        let r = SearchDateRange.thisYear
        let c = Self.calendar
        #expect(r.contains(Self.day(2026, 1, 1, hour: 0), now: Self.now, calendar: c))
        #expect(!r.contains(Self.day(2025, 12, 31, hour: 23), now: Self.now, calendar: c))
    }

    @Test func aCustomRangeIsWholeDaysBothEndsIncluded() {
        let c = Self.calendar
        let r = SearchDateRange.custom(from: Self.day(2026, 3, 5, hour: 18), to: Self.day(2026, 3, 8, hour: 2))
        #expect(r.contains(Self.day(2026, 3, 5, hour: 0), now: Self.now, calendar: c), "the whole first day")
        #expect(r.contains(Self.day(2026, 3, 8, hour: 23), now: Self.now, calendar: c), "the whole last day")
        #expect(!r.contains(Self.day(2026, 3, 4, hour: 23), now: Self.now, calendar: c))
        #expect(!r.contains(Self.day(2026, 3, 9, hour: 0), now: Self.now, calendar: c))
        // the ends the wrong way round are read the right way round
        let swapped = SearchDateRange.custom(from: Self.day(2026, 3, 8), to: Self.day(2026, 3, 5))
        #expect(swapped.contains(Self.day(2026, 3, 6), now: Self.now, calendar: c))
    }

    @Test func aFileWithNoDateNeverPassesADateFilter() {
        #expect(!Self.set([.modified(.thisYear)]).accepts(Self.file("a.txt", modified: nil)))
    }

    // MARK: size

    @Test func sizeIsLargerOrSmallerThanInTheUnitsTheColumnShows() {
        let larger = Self.set([.size(.largerThan, amount: 10, unit: .megabytes)])
        #expect(larger.accepts(Self.file("a.bin", size: 10_000_001)))
        #expect(!larger.accepts(Self.file("a.bin", size: 10_000_000)), "larger than is strict")
        #expect(!larger.accepts(Self.file("a.bin", size: 9_999_999)))
        let smaller = Self.set([.size(.smallerThan, amount: 2.5, unit: .kilobytes)])
        #expect(smaller.accepts(Self.file("a.bin", size: 2_499)))
        #expect(!smaller.accepts(Self.file("a.bin", size: 2_500)))
        #expect(SearchFilter.size(.largerThan, amount: 1.5, unit: .gigabytes).sizeBytes == 1_500_000_000)
        #expect(SearchFilter.size(.largerThan, amount: -3, unit: .kilobytes).sizeBytes == 0)
    }

    @Test func aFolderHasNoSizeSoNoSizeFilterTakesIt() {
        #expect(!Self.set([.size(.smallerThan, amount: 1, unit: .gigabytes)]).accepts(Self.folder("Photos")))
        #expect(!Self.set([.size(.largerThan, amount: 0, unit: .kilobytes)]).accepts(Self.folder("Photos")))
        #expect(Self.set([.modified(.today)]).accepts(Self.folder("Photos")), "a folder has a date")
    }

    // MARK: AND

    @Test func filtersCombineWithAnd() {
        let filters = Self.set([.kind(.image), .modified(.last7Days), .size(.largerThan, amount: 1, unit: .megabytes)])
        let ok = Self.file("a.png", size: 2_000_000, modified: Self.now.addingTimeInterval(-86_400))
        #expect(filters.accepts(ok))
        #expect(!filters.accepts(Self.file("a.pdf", size: 2_000_000, modified: ok.modified)), "the wrong kind")
        #expect(!filters.accepts(Self.file("a.png", size: 2_000_000, modified: Self.now.addingTimeInterval(-9 * 86_400))), "too old")
        #expect(!filters.accepts(Self.file("a.png", size: 500, modified: ok.modified)), "too small")
        #expect(Self.set([]).accepts(Self.file("anything.xyz")), "no filters: everything")
    }

    @Test func theEarlyStatTestAgreesWithTheFinalOne() {
        let filters = Self.set([.modified(.last7Days), .size(.smallerThan, amount: 1, unit: .megabytes)])
        for (size, age) in [(500_000, 1.0), (500_000, 20.0), (5_000_000, 1.0), (5_000_000, 20.0)] as [(Int64, Double)] {
            let modified = Self.now.addingTimeInterval(-age * 86_400)
            #expect(filters.rejects(size: size, modified: modified) == !filters.accepts(Self.file("a.txt", size: size, modified: modified)))
        }
    }

    // MARK: rows

    @Test func oneRowPerAttributeAndAddingTakesTheNextFreeOne() {
        let doubled: [SearchFilter] = [.kind(.image), .kind(.pdf), .modified(.today), .kind(.audio)]
        #expect(SearchFilters.normalized(doubled) == [.kind(.image), .modified(.today)], "the first of an attribute wins")
        #expect(SearchFilters.nextAttribute(after: []) == .kind)
        #expect(SearchFilters.nextAttribute(after: [.kind(.pdf)]) == .modified)
        #expect(SearchFilters.nextAttribute(after: [.modified(.today), .kind(.pdf)]) == .size)
        #expect(SearchFilters.nextAttribute(after: [.kind(.pdf), .modified(.today), .size(.largerThan, amount: 1, unit: .megabytes)]) == nil)
    }

    @Test func changingARowsAttributeSwapsItForAStarterOfTheNewOne() {
        let rows: [SearchFilter] = [.kind(.pdf), .modified(.today)]
        #expect(SearchFilters.changing(rows, at: 0, to: .size) == [.starter(for: .size), .modified(.today)])
        #expect(SearchFilters.changing(rows, at: 0, to: .modified) == rows, "another row has it already")
        #expect(SearchFilters.changing(rows, at: 0, to: .kind) == rows)
        #expect(SearchFilters.changing(rows, at: 5, to: .size) == rows)
    }

    // MARK: words

    @Test func theCountLineNamesTheFilters() {
        let filters: [SearchFilter] = [.kind(.image), .modified(.last7Days)]
        #expect(SearchLabels.filterSummary(filters) == "Images · last 7 days")
        #expect(SearchLabels.header(total: 12, truncated: false, rootName: "Downloads", scope: .subfolders, filters: filters, locale: Locale(identifier: "en_US")) == "12 results in Downloads + subfolders · Images · last 7 days")
        #expect(SearchLabels.header(total: 12, truncated: false, rootName: "Downloads", scope: .subfolders, filters: [], locale: Locale(identifier: "en_US")) == "12 results in Downloads + subfolders")
        #expect(SearchLabels.filterPhrase(.size(.largerThan, amount: 10, unit: .megabytes), locale: Locale(identifier: "en_US")) == "larger than 10 MB")
        #expect(SearchLabels.filterPhrase(.size(.smallerThan, amount: 2.5, unit: .kilobytes), locale: Locale(identifier: "en_US")) == "smaller than 2.5 KB")
        let custom = SearchLabels.filterPhrase(.modified(.custom(from: Self.day(2026, 3, 5), to: Self.day(2026, 3, 8))), locale: Locale(identifier: "en_US"))
        #expect(custom.contains("5") && custom.contains("8") && custom.contains("Mar") && custom.contains("–"), "\(custom)")
    }

    @Test func nothingFoundSaysWhereItLookedAndOffersToDropAFilter() {
        #expect(SearchLabels.nothingFound(query: "auth", rootName: "X", scope: .subfolders, match: .name, filters: []) == SearchLabels.nothingFound(query: "auth", rootName: "X", scope: .subfolders))
        #expect(SearchLabels.nothingFound(query: "auth", rootName: "X", scope: .subfolders, match: .nameAndContents, filters: []) == "Nothing in X or its subfolders has “auth” in its name or contents.")
        #expect(SearchLabels.nothingFound(query: "auth", rootName: "X", scope: .folder, match: .name, filters: [.kind(.pdf)]) == "Nothing in X has “auth” in its name. Try removing a filter.")
    }

    @Test func amountsAreReadWithEitherDecimalSeparator() {
        #expect(SearchFilters.parseAmount("2.5") == 2.5 && SearchFilters.parseAmount("2,5") == 2.5)
        #expect(SearchFilters.parseAmount(" 10 ") == 10 && SearchFilters.parseAmount("0") == 0 && SearchFilters.parseAmount(".5") == 0.5)
        #expect(SearchFilters.parseAmount("1,000,000") == 1_000_000 && SearchFilters.parseAmount("1.000.000") == 1_000_000)
        #expect(SearchFilters.parseAmount("1,000.5") == 1000.5 && SearchFilters.parseAmount("1.000,5") == 1000.5)
        #expect(SearchFilters.parseAmount("1 000") == 1000, "a space groups thousands too")
        for bad in ["", "  ", "lots", "-3", "2x", "1,5,5.5.5", "∞", "1e3", "٣", "9999999"] { #expect(SearchFilters.parseAmount(bad) == nil, Comment(rawValue: bad)) }
    }
}
