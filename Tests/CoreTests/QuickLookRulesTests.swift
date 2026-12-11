import CoreGraphics
import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Quick Look rules")
struct QuickLookRulesTests {
    // MARK: File ▸ Quick Look wording (Finder's)

    @Test func menuTitleNamesTheItemOrCountsThem() {
        #expect(QuickLookRules.menuTitle(names: ["a.txt"], isOpen: false) == "Quick Look “a.txt”")
        #expect(QuickLookRules.menuTitle(names: ["a.txt", "b.txt", "c.txt"], isOpen: false) == "Quick Look 3 Items")
        #expect(QuickLookRules.menuTitle(names: [], isOpen: false) == "Quick Look")
    }

    @Test func menuTitleSaysCloseWhileThePanelIsOpen() {
        #expect(QuickLookRules.menuTitle(names: ["a.txt"], isOpen: true) == "Close Quick Look “a.txt”")
        #expect(QuickLookRules.menuTitle(names: ["a.txt", "b.txt"], isOpen: true) == "Close Quick Look 2 Items")
        #expect(QuickLookRules.menuTitle(names: [], isOpen: true) == "Close Quick Look")
    }

    @Test func menuTitleKeepsTheNameVerbatim() {
        // quotes, spaces and a leading dot are part of the name, never trimmed or escaped
        #expect(QuickLookRules.menuTitle(names: ["  “odd”  name.txt"], isOpen: false) == "Quick Look “  “odd”  name.txt”")
        #expect(QuickLookRules.menuTitle(names: [".env"], isOpen: false) == "Quick Look “.env”")
    }

    // MARK: Space and type-to-select

    @Test func spaceIsQuickLookOnlyWhenNoNameIsBeingTyped() {
        // nothing typed (or the pause was too long): Space is Quick Look's
        #expect(QuickLookRules.spaceIsQuickLook(characters: " ", hasModifiers: false, typed: nil))
        // "my" + Space: the space of "my file.txt" — it belongs to the search
        #expect(!QuickLookRules.spaceIsQuickLook(characters: " ", hasModifiers: false, typed: "my"))
        #expect(!QuickLookRules.spaceIsQuickLook(characters: " ", hasModifiers: false, typed: ""))
        // any other key is never Quick Look's, and neither is Space with a modifier
        #expect(!QuickLookRules.spaceIsQuickLook(characters: "m", hasModifiers: false, typed: nil))
        #expect(!QuickLookRules.spaceIsQuickLook(characters: " ", hasModifiers: true, typed: nil))
        #expect(!QuickLookRules.spaceIsQuickLook(characters: nil, hasModifiers: false, typed: nil))
    }

    // MARK: keys the panel hands to the file view

    @Test func thePanelHandsOnWhatMovesTheSelectionAndKeepsWhatClosesIt() {
        func key(_ value: UInt32) -> String { String(Character(UnicodeScalar(value)!)) }
        // arrows, Home / End / Page Up / Page Down, and typed characters (type-to-select)
        for arrow: UInt32 in [0xF700, 0xF701, 0xF702, 0xF703, 0xF729, 0xF72B, 0xF72C, 0xF72D] {
            #expect(QuickLookRules.panelHandsToView(characters: key(arrow)))
        }
        for typed in ["a", "Z", "7", ".", "é", "-"] { #expect(QuickLookRules.panelHandsToView(characters: typed)) }
        // Space and Esc close the panel: they stay the panel's. Return, Enter, Tab, Delete and function keys do nothing behind it
        for kept in [" ", "\u{1B}", "\r", "\u{3}", "\t", "\u{19}", "\u{7F}", "\u{8}", key(0xF704), key(0xF728)] {
            #expect(!QuickLookRules.panelHandsToView(characters: kept), "\(kept.unicodeScalars.map(\.value))")
        }
        #expect(!QuickLookRules.panelHandsToView(characters: nil))
        #expect(!QuickLookRules.panelHandsToView(characters: ""))
    }

    // MARK: what the panel shows after the selection changed

    private func urls(_ names: String...) -> [URL] { names.map { URL(fileURLWithPath: "/tmp/\($0)") } }

    @Test func theItemOnScreenStaysWhenItIsStillSelected() {
        // the user was looking at b; the selection grew around it: b stays, whatever its new index
        #expect(QuickLookRules.indexAfterReload(old: urls("a", "b"), oldIndex: 1, new: urls("x", "a", "b")) == 2)
        // the selection shrank around it
        #expect(QuickLookRules.indexAfterReload(old: urls("a", "b", "c"), oldIndex: 2, new: urls("b", "c")) == 1)
    }

    @Test func aNewSelectionStartsAtItsFirstItem() {
        // one file selected, the arrow moved the selection to the next one: the panel shows it (index 0)
        #expect(QuickLookRules.indexAfterReload(old: urls("a"), oldIndex: 0, new: urls("b")) == 0)
        // the item it showed is gone from the selection
        #expect(QuickLookRules.indexAfterReload(old: urls("a", "b"), oldIndex: 1, new: urls("a", "c")) == 0)
        // a panel that showed nothing yet
        #expect(QuickLookRules.indexAfterReload(old: [], oldIndex: NSNotFound, new: urls("a", "b")) == 0)
    }

    @Test func anIndexThePanelNeverHadIsNotTrusted() {
        #expect(QuickLookRules.indexAfterReload(old: urls("a"), oldIndex: 5, new: urls("a", "b")) == 0)
        #expect(QuickLookRules.indexAfterReload(old: urls("a"), oldIndex: -1, new: urls("a", "b")) == 0)
    }

    @Test func nothingSelectedShowsNothing() {
        #expect(QuickLookRules.indexAfterReload(old: urls("a"), oldIndex: 0, new: []) == nil)
        #expect(QuickLookRules.indexAfterReload(old: [], oldIndex: 0, new: []) == nil)
    }

    // MARK: where the zoom animation starts

    private let icon = CGRect(x: 100, y: 500, width: 16, height: 16)

    @Test func anIconInViewIsTheSource() {
        let visible = CGRect(x: 0, y: 0, width: 800, height: 600)
        #expect(QuickLookRules.visibleSourceFrame(icon, within: visible) == icon)
        // no clip rect known: trust the frame
        #expect(QuickLookRules.visibleSourceFrame(icon, within: nil) == icon)
    }

    @Test func anIconScrolledOutOfViewFadesInsteadOfZooming() {
        let visible = CGRect(x: 0, y: 0, width: 800, height: 400)  // the icon is above the visible part
        #expect(QuickLookRules.visibleSourceFrame(icon, within: visible) == .zero)
        // to the side
        #expect(QuickLookRules.visibleSourceFrame(icon, within: CGRect(x: 300, y: 0, width: 400, height: 600)) == .zero)
    }

    @Test func anIconMostlyCutOffFadesButOneMostlyShownZooms() {
        // the clip view's edge cuts the icon: a quarter in view = fade, three quarters in view = zoom
        let quarter = CGRect(x: 0, y: 0, width: 800, height: 504)  // shows y 500…504 of 500…516
        #expect(QuickLookRules.visibleSourceFrame(icon, within: quarter) == .zero)
        let most = CGRect(x: 0, y: 0, width: 800, height: 512)  // shows y 500…512
        #expect(QuickLookRules.visibleSourceFrame(icon, within: most) == icon)
    }

    @Test func anEmptyFrameHasNoSource() {
        #expect(QuickLookRules.visibleSourceFrame(.zero, within: nil) == .zero)
        #expect(QuickLookRules.visibleSourceFrame(CGRect(x: 5, y: 5, width: 0, height: 16), within: nil) == .zero)
    }
}
