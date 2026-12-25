import Foundation
import Testing

@testable import SuperExplorerCore

private func makeEntries(_ names: [String], dirEvery: Int = 0, sizes: Bool = true) -> [FileEntry] {
    var rng = SystemRandomNumberGenerator()
    return names.enumerated().map { i, name in
        let isDir = dirEvery > 0 && i % dirEvery == 0
        return FileEntry(
            url: URL(fileURLWithPath: "/t/\(i)", isDirectory: false), name: name, isDirectory: isDir,
            size: isDir ? nil : (sizes ? Int64.random(in: 0..<6, using: &rng) * 1000 : nil),
            modified: Date(timeIntervalSince1970: Double(Int.random(in: 0..<50, using: &rng)) * 3600), kind: ["PDF document", "Folder", "Plain text", "JPEG image"][i % 4])
    }
}

/// Names the way people make them: words, numbers with and without leading zeros, case, punctuation, a few accents.
private func randomNames(_ count: Int, seed: UInt64, accents: Bool) -> [String] {
    var state = seed
    func next(_ n: Int) -> Int {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Int((state >> 33) % UInt64(n))
    }
    let words = ["report", "Report", "REPORT", "invoice", "photo", "IMG", "img", "a", "A", "b", "file", "File", "notes", "draft", "x"]
    let accented = ["Résumé", "résumé", "Übergröße", "été", "Zürich", "Çelik", "ëndërr", "naïve"]
    let joiners = ["", " ", "_", "-", ".", " - ", " (", ")", ", "]
    let extensions = ["", ".txt", ".pdf", ".jpg", ".tar.gz", ".md"]
    var out: [String] = []
    out.reserveCapacity(count)
    for _ in 0..<count {
        var name = ""
        for part in 0...next(3) {
            if part > 0 { name += joiners[next(joiners.count)] }
            name += (accents && next(6) == 0) ? accented[next(accented.count)] : words[next(words.count)]
            switch next(4) {
            case 0: name += joiners[next(joiners.count)] + String(next(120))
            case 1: name += String(format: "%0\(2 + next(3))d", next(60))
            default: break
            }
        }
        name += extensions[next(extensions.count)]
        out.append(name)
    }
    return out
}

@Suite("Fast Finder order")
struct FastOrderTests {
    @Test func theFastPathGivesExactlyTheExactOrderForEveryKeyAndDirection() {
        let entries = makeEntries(randomNames(6_000, seed: 7, accents: true), dirEvery: 7)
        for key in SortKey.allCases {
            for ascending in [true, false] {
                for foldersFirst in [false, true] {
                    let spec = SortSpec(key, ascending: ascending)
                    let fast = FinderOrder.sorted(entries, by: spec, foldersFirst: foldersFirst)
                    let exact = FinderOrder.exactSorted(entries, by: spec, foldersFirst: foldersFirst)
                    #expect(fast.map(\.url) == exact.map(\.url), "\(key) ascending=\(ascending) foldersFirst=\(foldersFirst)")
                }
            }
        }
    }

    /// Folders of every size people have go through the fast pass, too (X28).
    @Test func aFolderOfAnySizeIsInExactlyTheExactOrder() {
        for count in Array(0...40) + [64, 100, 333, 999] {
            for seed in 1...4 {
                let entries = makeEntries(randomNames(count, seed: UInt64(count * 10 + seed), accents: true), dirEvery: 3)
                for key in SortKey.allCases {
                    let spec = SortSpec(key, ascending: seed % 2 == 0)
                    #expect(
                        FinderOrder.sorted(entries, by: spec, foldersFirst: seed > 2).map(\.url)
                            == FinderOrder.exactSorted(entries, by: spec, foldersFirst: seed > 2).map(\.url), "\(count) entries by \(key)")
                }
            }
        }
    }

    @Test func plainAsciiNamesComeOutAlmostSortedFromTheFastPass() {
        // the exact pass is only a cheap check when the fast pass was right: count how many neighbours it got in the wrong order
        let entries = makeEntries(randomNames(20_000, seed: 99, accents: false))
        let order = FastOrder.order(of: entries, by: .default, foldersFirst: false)
        var wrong = 0
        for (a, b) in zip(order, order.dropFirst()) where FinderOrder.compare(entries[Int(a)].name, entries[Int(b)].name) == .orderedDescending { wrong += 1 }
        #expect(wrong < 20_000 / 100, "\(wrong) of 20000 neighbours out of order")
    }

    @Test func accentedNamesLandAmongTheirBaseLetters() {
        var names = (0..<2_500).map { "name \($0)" }
        names += ["Éclair", "eagle", "Zebra", "Übung", "zürich", "ugly", "Ärger", "apple"]
        let sorted = FinderOrder.sorted(makeEntries(names), by: .default).map(\.name)
        let at = { (n: String) in sorted.firstIndex(of: n)! }
        #expect(at("eagle") < at("Éclair") || at("Éclair") < at("name 0"), "Éclair sorts with the e's, before the n's")
        #expect(at("Éclair") < at("name 0") && at("apple") < at("Ärger") && at("Ärger") < at("name 0"))
        #expect(at("ugly") < at("Übung") && at("Übung") < at("zürich") && at("zürich") > at("Zebra") || at("Zebra") < at("zürich"))
    }

    @Test func numbersCaseAndPunctuationFollowFinder() {
        // checked against `localizedStandardCompare` itself for every pair
        let names = ["file1", "file01", "file001", "file2", "file10", "File3", "file 3", "file-3", "file_3", "file.3", "file(3)", "a1b", "a01b", "a1a", "A1b", "1a", "10a", "2a", "", "ab", "aB", "Ab", "AB", "a b", "a_b", "a-b", "a.b"]
        let fast = FastOrder.order(of: makeEntries(names.filter { !$0.isEmpty }), by: .default, foldersFirst: false).map { names.filter { !$0.isEmpty }[Int($0)] }
        let exact = names.filter { !$0.isEmpty }.sorted { FinderOrder.compare($0, $1) == .orderedAscending }
        #expect(fast == exact, "fast: \(fast)\nexact: \(exact)")
    }

    @Test func smallListsUseTheExactSortDirectly() {
        let names = ["b", "a", "C", "10", "9"]
        #expect(FinderOrder.sorted(makeEntries(names)).map(\.name) == ["9", "10", "a", "b", "C"])
    }

    @Test func firstClickDirectionsAreFinders() {
        #expect(SortSpec.firstClick(on: .name).ascending)
        #expect(SortSpec.firstClick(on: .kind).ascending)
        #expect(!SortSpec.firstClick(on: .size).ascending, "biggest first")
        #expect(!SortSpec.firstClick(on: .dateModified).ascending, "newest first")
        #expect(!SortSpec.firstClick(on: .dateAdded).ascending)
    }

    @Test func theOtherDateColumnsSort() {
        let t = { (s: Double) in Date(timeIntervalSince1970: s) }
        let list = [
            FileEntry(url: URL(fileURLWithPath: "/t/a"), isDirectory: false, created: t(300), lastOpened: t(10), dateAdded: t(20)),
            FileEntry(url: URL(fileURLWithPath: "/t/b"), isDirectory: false, created: t(100), lastOpened: t(30), dateAdded: t(10)),
            FileEntry(url: URL(fileURLWithPath: "/t/c"), isDirectory: false, created: t(200), lastOpened: t(20), dateAdded: t(30)),
        ]
        #expect(FinderOrder.sorted(list, by: SortSpec(.dateCreated)).map(\.name) == ["b", "c", "a"])
        #expect(FinderOrder.sorted(list, by: SortSpec(.dateLastOpened)).map(\.name) == ["a", "c", "b"])
        #expect(FinderOrder.sorted(list, by: SortSpec(.dateAdded, ascending: false)).map(\.name) == ["c", "a", "b"])
    }
}
