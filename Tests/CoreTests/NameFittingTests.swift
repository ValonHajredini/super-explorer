import Foundation
import Testing

@testable import SuperExplorerCore

/// A fake measure: ten characters to a line, so the tests need no fonts.
private func tenToALine(_ text: String) -> Int { max(1, Int((Double(text.count) / 10).rounded(.up))) }

@Suite("The name under an icon")
struct NameFittingTests {
    @Test func aNameThatFitsIsNotTouched() {
        #expect(NameFitting.fit("notes.md", maxLines: 2, lines: tenToALine) == "notes.md")
        let exactlyTwoLines = String(repeating: "a", count: 20)
        #expect(NameFitting.fit(exactlyTwoLines, maxLines: 2, lines: tenToALine) == exactlyTwoLines)
    }

    @Test func aLongNameKeepsItsStartAndItsEndAndLosesTheMiddle() {
        let name = "Screenshot 2026-12-11 at 10.14.07.png"  // 37 characters
        let shown = NameFitting.fit(name, maxLines: 2, lines: tenToALine)
        #expect(shown.count == 20, "as many characters as fit in two lines: \(shown)")
        #expect(shown.hasPrefix("Screenshot"))
        #expect(shown.hasSuffix(".png"))
        #expect(shown.contains("…") && shown.filter { $0 == "…" }.count == 1)
        #expect(tenToALine(shown) <= 2)
        // the longer head is the start: 10 characters of head, 9 of tail, one ellipsis
        #expect(shown == "Screenshot…14.07.png")
    }

    @Test func oneCharacterOverIsStillCutInTheMiddle() {
        let name = String(repeating: "a", count: 10) + String(repeating: "b", count: 11)
        let shown = NameFitting.fit(name, maxLines: 2, lines: tenToALine)
        #expect(shown.count == 20 && shown.contains("…"))
        #expect(shown.hasPrefix("aaaaaaaaaa") && shown.hasSuffix("bbbbbbbbb"))
    }

    @Test func oneLineAllowsLessAndAnythingFitsEventually() {
        let shown = NameFitting.fit("abcdefghijklmnopqrstuvwxyz", maxLines: 1, lines: tenToALine)
        #expect(shown.count == 10 && shown.hasPrefix("abcde") && shown.hasSuffix("wxyz"))
        // nothing fits in zero lines: the result is just the ellipsis, never a crash
        #expect(NameFitting.fit("abcdef", maxLines: 0, lines: { _ in 1 }) == "…")
    }

    @Test func charactersAreNotSplitInTheMiddleOfAGrapheme() {
        let name = String(repeating: "👨‍👩‍👧‍👦", count: 30)  // each family emoji is ONE character of several scalars
        let shown = NameFitting.fit(name, maxLines: 2, lines: tenToALine)
        #expect(shown.count == 20)
        #expect(shown.filter { $0 == "…" }.count == 1)
        #expect(shown.replacingOccurrences(of: "…", with: "").allSatisfy { $0 == "👨‍👩‍👧‍👦" }, "every kept character is a whole emoji")
    }
}

@Suite("Moving through the grid")
struct GridSelectionTests {
    // 10 tiles, 4 per row:   0 1 2 3 / 4 5 6 7 / 8 9
    @Test func arrowsMoveByTileAndByRow() {
        func go(_ i: Int, _ d: GridSelection.Direction) -> Int { GridSelection.move(i, d, count: 10, columns: 4) }
        #expect(go(5, .right) == 6 && go(5, .left) == 4)
        #expect(go(5, .down) == 9 && go(5, .up) == 1)
        #expect(go(3, .right) == 4, "→ at the end of a row continues on the next (reading order)")
        #expect(go(4, .left) == 3)
    }

    @Test func edgesStayPutAndAShortLastRowIsReachedByDown() {
        func go(_ i: Int, _ d: GridSelection.Direction) -> Int { GridSelection.move(i, d, count: 10, columns: 4) }
        #expect(go(0, .left) == 0 && go(0, .up) == 0 && go(9, .right) == 9 && go(9, .down) == 9)
        #expect(go(7, .down) == 9, "from the right-most tile of the row above the short row: the last tile")
        #expect(go(2, .up) == 2)
        #expect(GridSelection.move(0, .down, count: 0, columns: 4) == 0)
        #expect(GridSelection.move(3, .down, count: 4, columns: 0) == 3, "zero columns is read as one")
        #expect(GridSelection.move(99, .left, count: 10, columns: 4) == 8, "an index out of range is clamped first")
    }

    @Test func anArrowKeyWithNothingSelectedStartsAtAnEndOfTheGrid() {
        #expect(GridSelection.start(.down, count: 10) == 0)
        #expect(GridSelection.start(.right, count: 10) == 0)
        #expect(GridSelection.start(.up, count: 10) == 9)
        #expect(GridSelection.start(.left, count: 10) == 9)
        #expect(GridSelection.start(.down, count: 0) == nil)
    }

    @Test func aRangeRunsFromTheAnchorToTheFocusEitherWay() {
        #expect(GridSelection.range(from: 2, to: 5) == 2...5)
        #expect(GridSelection.range(from: 5, to: 2) == 2...5)
        #expect(GridSelection.range(from: 3, to: 3) == 3...3)
    }
}
