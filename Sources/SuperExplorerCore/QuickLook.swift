import CoreGraphics
import Foundation

/// The pure decisions behind Quick Look (Q1): the wording of the menu line, what the panel shows after the selection
/// changed, and where the zoom animation may start. The panel itself is the system's
/// (`QLPreviewPanel`); everything here is Foundation-only so it can be tested without a window.
public enum QuickLookRules {
    // MARK: wording

    /// File ▸ Quick Look, as Finder words it: `Quick Look “a.txt”`, `Quick Look 3 Items`, and `Close Quick Look …` while the
    /// panel is open. With nothing selected the line is just `Quick Look` (and dimmed by its command).
    public static func menuTitle(names: [String], isOpen: Bool) -> String {
        switch (names.count, isOpen) {
        case (0, false): return String(localized: "Quick Look")
        case (0, true): return String(localized: "Close Quick Look")
        case (1, false): return String(localized: "Quick Look “\(names[0])”")
        case (1, true): return String(localized: "Close Quick Look “\(names[0])”")
        case (let count, false): return String(localized: "Quick Look \(count) Items")
        case (let count, true): return String(localized: "Close Quick Look \(count) Items")
        }
    }

    // MARK: Space and type-to-select

    /// Is this key the Space that opens / closes Quick Look, rather than a character of a name being typed? A plain Space (no
    /// modifier) while no type-to-select is under way (`typed == nil`: nothing typed yet, or the pause was too long). With
    /// "my" typed, the space of "my file" belongs to the search — even when `typed` is the empty string the search is the view's.
    public static func spaceIsQuickLook(characters: String?, hasModifiers: Bool, typed: String?) -> Bool {
        characters == " " && !hasModifiers && typed == nil
    }

    // MARK: keys the panel hands on

    /// Should a key the panel offers us go to the file view behind it? Yes for what moves the selection there: the arrows,
    /// Home / End / Page Up / Page Down, and anything typed (type-to-select). **Never Space or Esc** — they close the panel, and
    /// the panel offers them to its delegate before acting on them, so taking them would leave it open — nor Return, Tab, Delete
    /// or a function key (the view would rename, move the focus or trash behind a panel that covers it).
    public static func panelHandsToView(characters: String?) -> Bool {
        guard let characters, characters.unicodeScalars.count == 1, let scalar = characters.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0xF700...0xF703: return true  // ↑ ↓ ← →
        case 0xF729, 0xF72B, 0xF72C, 0xF72D: return true  // Home, End, Page Up, Page Down
        case 0xF700...0xF8FF: return false  // every other function key (F1…, forward delete…)
        case 0x20: return false  // Space
        default: return !CharacterSet.controlCharacters.contains(scalar)  // Esc, Return, Enter, Tab, Delete are control characters
        }
    }

    // MARK: what the panel shows

    /// The index the panel should show after its list of items went from `old` to `new`, given that it was showing
    /// `oldIndex`. The item the user was looking at stays on screen when it is still in the list (the selection grew or
    /// shrank around it); otherwise the panel starts at the first item. `nil` when there is nothing to show.
    public static func indexAfterReload(old: [URL], oldIndex: Int, new: [URL]) -> Int? {
        guard !new.isEmpty else { return nil }
        guard old.indices.contains(oldIndex), let kept = new.firstIndex(of: old[oldIndex]) else { return 0 }
        return kept
    }

    // MARK: the zoom animation

    /// The part of an item's frame (screen coordinates) that is actually visible inside `visible` (the screen frame of the
    /// scroll view's clip view). The panel zooms out of / back into it; an item scrolled out of view has no source, and
    /// `.zero` makes the panel fade instead of zooming from somewhere the user cannot see.
    public static func visibleSourceFrame(_ frame: CGRect, within visible: CGRect?) -> CGRect {
        guard frame.width > 0, frame.height > 0 else { return .zero }
        guard let visible else { return frame }
        let part = frame.intersection(visible)
        // less than half of the icon in view looks wrong as a starting point: fade instead
        guard !part.isNull, part.width * part.height >= frame.width * frame.height / 2 else { return .zero }
        return frame
    }
}
