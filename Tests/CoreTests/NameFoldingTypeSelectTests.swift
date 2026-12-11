import Foundation
import Testing

@testable import SuperExplorerCore

/// L1's type-to-select cases, moved from its own `FoldName` (gone: one folding, S1's `NameFolding`, for search and typing alike).
@Suite("Name folding: type-to-select")
struct NameFoldingTypeSelectTests {
    @Test func foldIgnoresCaseAccentsAndUnicodeForm() {
        #expect(NameFolding.fold("Résumé") == "resume")
        #expect(NameFolding.fold("Re\u{0301}sume\u{0301}") == "resume", "decomposed é (e + combining acute) folds the same")
        #expect(NameFolding.fold("Übergröße.txt") == "ubergrosse.txt")
        #expect(NameFolding.fold("Çelik ëndërr") == "celik enderr")
        #expect(NameFolding.fold("Ærø Œuvre Łódź Đorđe") == "aero oeuvre lodz dorde")
        #expect(NameFolding.fold("PLAIN ascii 42") == "plain ascii 42")
        #expect(NameFolding.fold("ΣΊΣΥΦΟΣ") == NameFolding.fold("σίσυφος"), "final sigma folds to the ordinary one")
        let once = NameFolding.fold("Ünï Fõlder")
        #expect(NameFolding.fold(once) == once, "folding is idempotent")
    }

    @Test func prefixMatchingNeedsNoAllocationForPlainNames() {
        #expect(NameFolding.hasFoldedPrefix("Report 2026.pdf", foldedPrefix: "rep"))
        #expect(NameFolding.hasFoldedPrefix("Report 2026.pdf", foldedPrefix: "report 2026.pdf"))
        #expect(!NameFolding.hasFoldedPrefix("Report", foldedPrefix: "reports"), "the typed text is longer than the name")
        #expect(!NameFolding.hasFoldedPrefix("Report", foldedPrefix: ""))
        #expect(NameFolding.hasFoldedPrefix("Résumé.pdf", foldedPrefix: "resume"))
        #expect(NameFolding.hasFoldedPrefix("Zürich", foldedPrefix: "zur"))
    }

    @Test func resumeFindsResumeWithAccents() {
        let names = ["Alpha", "Budget", "Résumé.pdf", "Zulu"]
        #expect(NameFolding.firstMatch(count: names.count, typed: "resume") { names[$0] } == 2)
        #expect(NameFolding.firstMatch(count: names.count, typed: "RESUME") { names[$0] } == 2)
        #expect(NameFolding.firstMatch(count: 1, typed: "ubergr") { _ in "Übergröße.txt" } == 0)
        #expect(NameFolding.firstMatch(count: names.count, typed: "nothing") { names[$0] } == nil)
        #expect(NameFolding.firstMatch(count: names.count, typed: "") { names[$0] } == nil)
    }

    @Test func aDecomposedNameIsFoundToo() {
        // macOS (HFS+, many apps) stores "é" as "e" + U+0301
        let names = ["Zebra", "Re\u{0301}sume\u{0301}.pdf"]
        #expect(NameFolding.firstMatch(count: 2, typed: "res") { names[$0] } == 1)
        #expect(NameFolding.firstMatch(count: 2, typed: "r\u{00E9}s") { names[$0] } == 1, "typed composed, stored decomposed")
    }

    @Test func aNameThatMatchesAsTypedBeatsOneThatOnlyMatchesWithoutAccents() {
        let names = ["resume.pdf", "résumé.pdf", "Résumé 2.pdf"]
        #expect(NameFolding.firstMatch(count: 3, typed: "resume") { names[$0] } == 0)
        #expect(NameFolding.firstMatch(count: 3, typed: "résumé") { names[$0] } == 1, "accents typed → the accented name wins even though resume.pdf comes first")
        #expect(NameFolding.firstMatch(count: 3, typed: "résumé 2") { names[$0] } == 2)
        // only loose matches: the first one in list order
        let loose = ["Alpha", "résumé.pdf", "Résumé 2.pdf"]
        #expect(NameFolding.firstMatch(count: 3, typed: "resume") { loose[$0] } == 1)
    }
}

@Suite("Type-to-select speed")
struct NameFoldingTypeSelectSpeedTests {
    @Test func aHundredThousandNamesAreScannedInMilliseconds() {
        let names = (0..<100_000).map { i in i % 3 == 0 ? "Résumé \(i).pdf" : "report \(i).txt" } + ["Zürich 1.png"]
        let started = ContinuousClock.now
        let hit = NameFolding.firstMatch(count: names.count, typed: "zurich") { names[$0] }
        let took = started.duration(to: .now)
        #expect(hit == names.count - 1)
        #expect(took < .milliseconds(400), "took \(took)")
    }

    /// The letter-by-letter fast path must say exactly what folding the whole name says — for every Latin letter with an accent,
    /// composed and decomposed, upper and lower case, at the start of a name and after it, against needles that match and that do not.
    @Test func theFastPathAgreesWithTheFullFold() {
        var names: [String] = []
        for value in 0xC0...0x24F {
            guard let scalar = Unicode.Scalar(UInt32(value)) else { continue }
            let letter = String(Character(scalar))
            for name in [letter + "x.txt", "a" + letter + "b", letter, letter.decomposedStringWithCanonicalMapping + "q"] {
                names.append(name)
                names.append(name.uppercased())
            }
        }
        names += ["Re\u{0301}sume\u{0301}.pdf", "Straße", "ÆRØ", "ǅungla", "İstanbul", "ﬁle", "日本語", "e\u{0301}\u{0323}x", "Ω ohm"]
        var checked = 0
        for name in names {
            let folded = NameFolding.fold(name)
            // needles: every prefix of the folded name, the same with the last letter changed, and something else
            var needles = (1...min(folded.count, 4)).map { String(folded.prefix($0)) }
            needles += needles.map { $0.dropLast() + "z" }
            needles.append("zz")
            for typed in needles where !typed.isEmpty {
                let needle = NameFolding.Needle(typed)
                let full = folded.hasPrefix(needle.folded)
                #expect(NameFolding.hasFoldedPrefix(name, needle: needle) == full, "\(name.debugDescription) vs \(typed.debugDescription)")
                if needle.isASCII, let fast = NameFolding.latinPrefixMatch(name, needle.bytes) {
                    #expect(fast == full, "fast path: \(name.debugDescription) vs \(typed.debugDescription)")
                    checked += 1
                }
            }
        }
        #expect(checked > 3000, "the fast path answered for the Latin letters: \(checked)")
    }

    /// Type-to-select and search (S1's `NameMatcher`) use one folding: a name that starts with what was typed is a name search finds.
    @Test func typeSelectAndSearchAgreeOnAccents() {
        let names = ["Résumé.pdf", "Re\u{0301}sume\u{0301} 2.pdf", "Übergröße.txt", "Straße", "ÆRØ notes", "Zürich", "naïve", "plain.txt"]
        for name in names {
            for typed in ["resume", "RÉSU", "ubergr", "strass", "aero", "zur", "naive", "plain", "nothing"] {
                let typeSelect = NameFolding.hasFoldedPrefix(name, needle: NameFolding.Needle(typed))
                #expect(typeSelect == NameFolding.fold(name).hasPrefix(NameFolding.fold(typed)), "\(name) / \(typed)")
                if typeSelect { #expect(NameMatcher(query: typed).matches(name), "search finds what type-to-select finds: \(name) / \(typed)") }
            }
        }
    }

    @Test func onlyAsManyLettersAsTheNeedleAreFolded() {
        // ß folds to two letters, so "stras" (5) is found in "Straße" (6 letters, 7 after folding)
        #expect(NameFolding.firstMatch(count: 1, typed: "strass") { _ in "Straße" } == 0)
        #expect(NameFolding.firstMatch(count: 1, typed: "stra") { _ in "Straße" } == 0)
        #expect(NameFolding.firstMatch(count: 1, typed: "straßen") { _ in "Straße" } == nil)
        // a typed accent against a plain name, and the reverse
        #expect(NameFolding.firstMatch(count: 1, typed: "résu") { _ in "resume" } == 0)
        #expect(NameFolding.firstMatch(count: 1, typed: "resu") { _ in "Re\u{0301}sume\u{0301}" } == 0)
    }
}
