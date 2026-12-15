import AppKit

/// Which menu line owns a shortcut while the viewer is the key window.
///
/// Preview's turns are ⌘L and ⌘R and QuickTime's trim is ⌘T, but the browser's Edit Path, Show Original / Show in Enclosing Folder and New
/// Tab sit on those chords, in menus that come first in the menu bar — and AppKit stops at the first line carrying a chord, dimmed or
/// not. So while the viewer is key (and only then) the chord moves: the viewer's line takes it and the browser's lines let go of it;
/// when the viewer stops being key they get it back. The menu bar shows the truth at every moment, and a keystroke needs no special
/// path.
@MainActor
enum ViewerMenuKeys {
    /// The viewer's lines that take a chord of the browser's, and the browser lines they take it from.
    static let claims: [(id: String, chord: String, from: [String])] = [
        ("imageviewer.rotate-left", "cmd+l", ["go.edit-path"]),
        ("imageviewer.rotate-right", "cmd+r", ["search.reveal", "file.show-original"]),
        ("imageviewer.trim", "cmd+t", ["tab.new"]),
    ]

    private struct Saved {
        weak var item: NSMenuItem?
        let key: String
        let mask: NSEvent.ModifierFlags
    }

    private static var saved: [Saved] = []
    private static var claimed = false

    static var isClaimed: Bool { claimed }

    /// The viewer is key: its lines take their chords.
    static func claim() {
        guard !claimed, let main = NSApp.mainMenu else { return }
        claimed = true
        let items = menuItems(in: main)
        for claim in claims {
            guard let chord = KeyChord(claim.chord) else { continue }
            for id in claim.from {
                for item in items where (item.representedObject as? String) == id && !item.keyEquivalent.isEmpty {
                    saved.append(Saved(item: item, key: item.keyEquivalent, mask: item.keyEquivalentModifierMask))
                    item.keyEquivalent = ""
                    item.keyEquivalentModifierMask = []
                }
            }
            for item in items where (item.representedObject as? String) == claim.id {
                saved.append(Saved(item: item, key: item.keyEquivalent, mask: item.keyEquivalentModifierMask))
                item.keyEquivalent = chord.key
                item.keyEquivalentModifierMask = chord.modifiers
            }
        }
    }

    /// The viewer is no longer key: everything is where it was.
    static func release() {
        guard claimed else { return }
        claimed = false
        for entry in saved.reversed() {
            entry.item?.keyEquivalent = entry.key
            entry.item?.keyEquivalentModifierMask = entry.mask
        }
        saved = []
    }

    private static func menuItems(in menu: NSMenu) -> [NSMenuItem] {
        menu.items.flatMap { item -> [NSMenuItem] in [item] + (item.submenu.map(menuItems(in:)) ?? []) }
    }
}
