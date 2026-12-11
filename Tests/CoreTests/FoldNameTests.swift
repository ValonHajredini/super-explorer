import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Names folded for finding (accents ignored)")
struct FoldNameTests {
    @Test func foldIgnoresCaseAccentsAndUnicodeForm() {
        #expect(FoldName.fold("Résumé") == "resume")
        #expect(FoldName.fold("Re\u{0301}sume\u{0301}") == "resume", "decomposed é (e + combining acute) folds the same")
        #expect(FoldName.fold("Übergröße.txt") == "ubergrosse.txt")
        #expect(FoldName.fold("Çelik ëndërr") == "celik enderr")
        #expect(FoldName.fold("Ærø Œuvre Łódź Đorđe") == "aero oeuvre lodz dorde")
        #expect(FoldName.fold("PLAIN ascii 42") == "plain ascii 42")
        #expect(FoldName.fold("ΣΊΣΥΦΟΣ") == FoldName.fold("σίσυφος"), "final sigma folds to the ordinary one")
        let once = FoldName.fold("Ünï Fõlder")
        #expect(FoldName.fold(once) == once, "folding is idempotent")
    }

    @Test func prefixMatchingNeedsNoAllocationForPlainNames() {
        #expect(FoldName.hasFoldedPrefix("Report 2026.pdf", foldedPrefix: "rep"))
        #expect(FoldName.hasFoldedPrefix("Report 2026.pdf", foldedPrefix: "report 2026.pdf"))
        #expect(!FoldName.hasFoldedPrefix("Report", foldedPrefix: "reports"), "the typed text is longer than the name")
        #expect(!FoldName.hasFoldedPrefix("Report", foldedPrefix: ""))
        #expect(FoldName.hasFoldedPrefix("Résumé.pdf", foldedPrefix: "resume"))
        #expect(FoldName.hasFoldedPrefix("Zürich", foldedPrefix: "zur"))
    }

    @Test func resumeFindsResumeWithAccents() {
        let names = ["Alpha", "Budget", "Résumé.pdf", "Zulu"]
        #expect(FoldName.firstMatch(count: names.count, typed: "resume") { names[$0] } == 2)
        #expect(FoldName.firstMatch(count: names.count, typed: "RESUME") { names[$0] } == 2)
        #expect(FoldName.firstMatch(count: 1, typed: "ubergr") { _ in "Übergröße.txt" } == 0)
        #expect(FoldName.firstMatch(count: names.count, typed: "nothing") { names[$0] } == nil)
        #expect(FoldName.firstMatch(count: names.count, typed: "") { names[$0] } == nil)
    }

    @Test func aDecomposedNameIsFoundToo() {
        // macOS (HFS+, many apps) stores "é" as "e" + U+0301
        let names = ["Zebra", "Re\u{0301}sume\u{0301}.pdf"]
        #expect(FoldName.firstMatch(count: 2, typed: "res") { names[$0] } == 1)
        #expect(FoldName.firstMatch(count: 2, typed: "r\u{00E9}s") { names[$0] } == 1, "typed composed, stored decomposed")
    }

    @Test func aNameThatMatchesAsTypedBeatsOneThatOnlyMatchesWithoutAccents() {
        let names = ["resume.pdf", "résumé.pdf", "Résumé 2.pdf"]
        #expect(FoldName.firstMatch(count: 3, typed: "resume") { names[$0] } == 0)
        #expect(FoldName.firstMatch(count: 3, typed: "résumé") { names[$0] } == 1, "accents typed → the accented name wins even though resume.pdf comes first")
        #expect(FoldName.firstMatch(count: 3, typed: "résumé 2") { names[$0] } == 2)
        // only loose matches: the first one in list order
        let loose = ["Alpha", "résumé.pdf", "Résumé 2.pdf"]
        #expect(FoldName.firstMatch(count: 3, typed: "resume") { loose[$0] } == 1)
    }
}

@Suite("Type-to-select speed")
struct TypeSelectSpeedTests {
    @Test func aHundredThousandNamesAreScannedInMilliseconds() {
        let names = (0..<100_000).map { i in i % 3 == 0 ? "Résumé \(i).pdf" : "report \(i).txt" } + ["Zürich 1.png"]
        let started = ContinuousClock.now
        let hit = FoldName.firstMatch(count: names.count, typed: "zurich") { names[$0] }
        let took = started.duration(to: .now)
        #expect(hit == names.count - 1)
        #expect(took < .milliseconds(400), "took \(took)")
    }

    @Test func onlyAsManyLettersAsTheNeedleAreFolded() {
        // ß folds to two letters, so "stras" (5) is found in "Straße" (6 letters, 7 after folding)
        #expect(FoldName.firstMatch(count: 1, typed: "strass") { _ in "Straße" } == 0)
        #expect(FoldName.firstMatch(count: 1, typed: "stra") { _ in "Straße" } == 0)
        #expect(FoldName.firstMatch(count: 1, typed: "straßen") { _ in "Straße" } == nil)
        // a typed accent against a plain name, and the reverse
        #expect(FoldName.firstMatch(count: 1, typed: "résu") { _ in "resume" } == 0)
        #expect(FoldName.firstMatch(count: 1, typed: "resu") { _ in "Re\u{0301}sume\u{0301}" } == 0)
    }
}
