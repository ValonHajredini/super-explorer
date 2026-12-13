import Foundation
import Testing

@testable import SuperExplorerCore

private func nearest(_ typed: String, in names: [String]) -> String? {
    NameFolding.nearestMatch(count: names.count, typed: typed) { names[$0] }.map { names[$0] }
}

@Suite("Type to select: the nearest name (X14)")
struct NearestMatchTests {
    let folders = ["Hello", "Home", "Hotel", "Images", "my notes.txt", "Zeta"]

    // a. a name that starts with the typed text wins — today's rule, unchanged
    @Test func aNameThatStartsWithTheTextWins() {
        #expect(nearest("h", in: folders) == "Hello", "the first name that starts with h")
        #expect(nearest("ho", in: folders) == "Home", "top of the list first")
        #expect(nearest("home", in: folders) == "Home")
        #expect(nearest("HOTE", in: folders) == "Hotel")
        #expect(nearest("my n", in: folders) == "my notes.txt")
    }

    @Test func theExactAccentSpellingStillWins() {
        let names = ["resume.pdf", "résumé.pdf", "Résumé 2.pdf"]
        #expect(nearest("resume", in: names) == "resume.pdf")
        #expect(nearest("résumé", in: names) == "résumé.pdf")
    }

    // b. no name starts with it: the longest shared start
    @Test func theLongestSharedStartComesFirst() {
        // "hoem" shares "ho" with Home and Hotel, "h" with Hello, nothing with Images
        #expect(nearest("hoem", in: ["Hello", "Images", "Hotel", "Zeta"]) == "Hotel")
        #expect(nearest("hxxxxx", in: folders) == "Hotel", "only h is shared and all three tie on spelling: they all sort before it, so the last one")
        #expect(nearest("hzz", in: folders) == "Hotel", "likewise")
        #expect(nearest("ixx", in: folders) == "Images", "the first letter keeps its promise even where another name is closer in spelling")
    }

    // c. closest in spelling (Damerau / OSA against the best-matching START of the name)
    @Test func theClosestSpellingBreaksATie() {
        #expect(nearest("hoem", in: folders) == "Home", "one swap beats Hotel")
        #expect(nearest("homx", in: folders) == "Home", "one substitution")
        #expect(nearest("hotle", in: folders) == "Hotel", "one swap")
        #expect(nearest("hoel", in: ["Hotel", "Home", "Hollow"]) == "Hollow", "one deletion from 'hol'; Hotel is two away")
    }

    @Test func theDistanceIsToTheBestStartOfTheName() {
        // "reprt" is one letter short of the START "report" of a very long name; the long tail does not count against it
        let names = ["Remember", "report-final-version-2026-11-03-for-the-board.pdf"]
        #expect(nearest("reprt", in: names) == "report-final-version-2026-11-03-for-the-board.pdf")
    }

    // e. no name shares even the first letter: spelling over all names
    @Test func withNoSharedLetterTheSpellingDecidesOverAllNames() {
        #expect(nearest("xome", in: folders) == "Home")
        #expect(nearest("qeta", in: folders) == "Zeta")
    }

    // d. still tied: the alphabetical neighbour
    @Test func aLoneLetterWithNoNamesFindsItsAlphabeticalNeighbour() {
        #expect(nearest("x", in: folders) == "Zeta", "the name right after x")
        #expect(nearest("x", in: ["Alpha", "Beta", "Gamma"]) == "Gamma", "nothing after it: the last one")
        #expect(nearest("x", in: ["Zeta", "Alpha", "Mu", "Beta"]) == "Zeta", "the neighbour does not depend on the list's order")
        #expect(nearest("x", in: ["Mu", "Zeta", "Yodel", "Alpha"]) == "Yodel", "the first of those that sort after it")
        #expect(nearest("c", in: ["Alpha", "Beta", "Gamma", "Delta"]) == "Delta", "after c: Delta (d) is the first one, not Gamma")
    }

    @Test func equalNamesLeaveTheOneHigherInTheList() {
        let names = ["Beta", "beta", "BETA"]
        #expect(NameFolding.nearestMatch(count: 3, typed: "x") { names[$0] } == 0)
        #expect(NameFolding.nearestMatch(count: 3, typed: "betx") { names[$0] } == 0)
        #expect(NameFolding.nearestMatch(count: 3, typed: "x") { names[2 - $0] } == 0, "whatever the names are")
    }

    @Test func accentsAndCaseAreIgnoredInTheFallbackToo() {
        let names = ["Alpha", "Résumé.pdf", "Zulu"]
        #expect(nearest("resmue", in: names) == "Résumé.pdf", "a swap, accents ignored")
        #expect(nearest("RESUMX", in: names) == "Résumé.pdf")
        let decomposed = ["Zebra", "Re\u{0301}sume\u{0301}.pdf"]
        #expect(nearest("resmue", in: decomposed) == "Re\u{0301}sume\u{0301}.pdf", "stored decomposed")
        #expect(nearest("ubergrx", in: ["Übergröße.txt", "Zulu"]) == "Übergröße.txt")
    }

    @Test func nothingForAnEmptyListOrAnEmptyWord() {
        #expect(NameFolding.nearestMatch(count: 0, typed: "home") { _ in "x" } == nil)
        #expect(NameFolding.nearestMatch(count: 3, typed: "") { _ in "x" } == nil)
        #expect(NameFolding.nearestMatch(count: 1, typed: "zzz") { _ in "Home" } == 0, "a lone name is always the answer")
    }

    @Test func anyWordOnAnyListFindsSomething() {
        let names = ["日本語", "Ωmega", "👍 thumbs", "", "a", "Ünï"]
        for word in ["x", "日", "ωm", "👍", "ü", "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz"] {
            #expect(NameFolding.nearestMatch(count: names.count, typed: word) { names[$0] } != nil, "\(word)")
        }
    }

    @Test func aLongWordCountsItsFirstLettersOnly() {
        let names = ["Home", "Zeta"]
        let long = "hoem" + String(repeating: "x", count: 100)
        #expect(nearest(long, in: names) == "Home")
    }

    @Test func aGrowingWordNeedsNoScanAboveWhereTheShorterOneFirstMatched() {
        let names = ["Alpha", "résumé.pdf", "Resume 2.pdf", "Zulu", "resume.pdf", "Zürich"]
        func hit(_ typed: String, from start: Int = 0) -> (index: Int?, firstStart: Int?) {
            NameFolding.nearestMatch(count: names.count, typed: typed, from: start) { names[$0] }
        }
        let r = hit("r")
        #expect(r.index == 1 && r.firstStart == 1)
        // "resume" wants "Resume 2.pdf" as typed (row 2) even though row 1 matches without its accents; "résumé" is row 1
        let longer = hit("resume", from: r.firstStart!)
        #expect(longer.index == 2 && longer.firstStart == 1, "an exact spelling further down still wins, and the next start stays at the first loose match")
        #expect(longer.index == hit("resume").index)
        #expect(hit("résumé", from: 1).index == 1)
        #expect(hit("zx").firstStart == nil, "no name starts with it: the nearest, nothing to narrow by")
    }

    /// The incremental search (each letter starts where the shorter word first matched) must give, at every key, exactly what
    /// a scan of the whole list for the whole word gives — on lists full of accents, NFD spellings, ß, case and spaces.
    @Test func typingLetterByLetterGivesWhatAFullScanGives() {
        var generator = SystemRandomNumberGenerator()
        let pieces = ["a", "A", "e", "E", "é", "É", "e\u{301}", "ß", "s", "S", "ss", "x", " ", "r", "R", "ü", "u", "o", "ø", "1"]
        func randomName(using rng: inout SystemRandomNumberGenerator) -> String {
            (0..<Int.random(in: 1...6, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }.joined()
        }
        for _ in 0..<300 {
            let names = (0..<Int.random(in: 1...40, using: &generator)).map { _ in randomName(using: &generator) }
            // words: a start of one of the names (so there are hits) or random letters (so there are none)
            for _ in 0..<6 {
                let word: [String] = Bool.random()
                    ? names.randomElement(using: &generator)!.map { String($0) }
                    : (0..<Int.random(in: 1...5, using: &generator)).map { _ in pieces.randomElement(using: &generator)! }
                var typed = ""
                var narrowing: (word: String, start: Int)?
                for letter in word {
                    typed += letter
                    var start = 0
                    if let narrowing, typed.count > narrowing.word.count, typed.hasPrefix(narrowing.word) { start = narrowing.start }
                    let incremental = NameFolding.nearestMatch(count: names.count, typed: typed, from: start) { names[$0] }
                    let full = NameFolding.nearestMatch(count: names.count, typed: typed) { names[$0] }
                    #expect(incremental.index == full, "\(typed) in \(names): from \(start) gave \(String(describing: incremental.index)), a full scan \(String(describing: full))")
                    narrowing = incremental.firstStart.map { (typed, $0) }
                }
            }
        }
    }

    @Test func entriesAreSearchedByName() {
        let entries = ["Hello", "Home", "Hotel"].map {
            FileEntry(url: URL(fileURLWithPath: "/tmp/\($0)"), isDirectory: true)
        }
        #expect(NameFolding.nearestMatch(in: entries, typed: "hoem") == 1)
        #expect(NameFolding.nearestMatch(in: [], typed: "hoem") == nil)
    }
}

@Suite("Type to select: the typed word (X14)")
struct TypeSelectBufferTests {
    @Test func keysInARowMakeOneWord() {
        var buffer = TypeSelectBuffer()
        #expect(buffer.type("h", at: 10) == "h")
        #expect(buffer.type("o", at: 10.2) == "ho")
        #expect(buffer.type("m", at: 11.1) == "hom", "0.9 s after the one before")
        #expect(buffer.isTyping(at: 11.5))
    }

    @Test func aPauseStartsANewWord() {
        var buffer = TypeSelectBuffer()
        buffer.type("h", at: 10)
        buffer.type("o", at: 10.5)
        #expect(buffer.isTyping(at: 11.4))
        #expect(!buffer.isTyping(at: 11.6), "more than \(TypeSelect.pause) s after the last key: no word is under way")
        #expect(buffer.type("x", at: 12) == "x", "the next key starts again from its own letter")
    }

    @Test func nothingTypedIsNoWord() {
        var buffer = TypeSelectBuffer()
        #expect(!buffer.isTyping(at: 0))
        buffer.type("a", at: 1)
        buffer.reset()
        #expect(!buffer.isTyping(at: 1.1))
        #expect(buffer.text.isEmpty)
    }

    @Test func spaceIsPartOfANameOnlyOnceOneIsUnderWay() {
        #expect(!TypeSelect.accepts(" ", typing: false), "Quick Look's Space")
        #expect(TypeSelect.accepts(" ", typing: true))
        #expect(TypeSelect.accepts("a", typing: false))
        #expect(TypeSelect.accepts("é", typing: false))
        #expect(TypeSelect.accepts("7", typing: false))
        #expect(TypeSelect.accepts("-", typing: true))
        #expect(!TypeSelect.accepts("\r", typing: true), "Return")
        #expect(!TypeSelect.accepts("\t", typing: true), "Tab")
        #expect(!TypeSelect.accepts("\u{1B}", typing: true), "Esc")
        #expect(!TypeSelect.accepts("\u{7F}", typing: true), "Delete")
        #expect(!TypeSelect.accepts("\u{F700}", typing: true), "up arrow")
        #expect(!TypeSelect.accepts("\u{F728}", typing: true), "forward delete")
        #expect(!TypeSelect.accepts(nil, typing: true))
        #expect(!TypeSelect.accepts("", typing: true))
    }
}

@Suite("Type to select: the nearest name in a big folder (X14)")
struct NearestMatchSpeedTests {
    /// 100,000 names, none of which starts with what is typed: every name is folded and measured. Core is optimised in the test build.
    @Test func theFallbackOverAHundredThousandNamesIsFast() {
        let names = (0..<100_000).map { i in i % 3 == 0 ? "Résumé \(i).pdf" : "report \(i).txt" } + ["Zürich 1.png", "Home"]
        let started = ContinuousClock.now
        let hit = NameFolding.nearestMatch(count: names.count, typed: "hoem") { names[$0] }
        let took = started.duration(to: .now)
        print("X14 nearestMatch(\"hoem\") over \(names.count) names: \(took)")
        #expect(hit == names.count - 1, "the one name that shares the first letters")
        #expect(took < .milliseconds(100), "took \(took)")
    }

    @Test func aWordNoNameSharesALetterWithIsFastToo() {
        let names = (0..<100_000).map { i in i % 3 == 0 ? "Résumé \(i).pdf" : "report \(i).txt" }
        let started = ContinuousClock.now
        let hit = NameFolding.nearestMatch(count: names.count, typed: "xylophone") { names[$0] }
        let took = started.duration(to: .now)
        print("X14 nearestMatch(\"xylophone\") over \(names.count) names: \(took)")
        #expect(hit != nil)
        #expect(took < .milliseconds(100), "took \(took)")
    }

    @Test func aLoneLetterTiesEveryNameAndIsFast() {
        let names = (0..<100_000).map { "report \($0).txt" }
        let started = ContinuousClock.now
        let hit = NameFolding.nearestMatch(count: names.count, typed: "x") { names[$0] }
        let took = started.duration(to: .now)
        print("X14 nearestMatch(\"x\") over \(names.count) names: \(took)")
        #expect(hit != nil)
        #expect(took < .milliseconds(100), "took \(took)")
    }
}
