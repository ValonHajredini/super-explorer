import Foundation

/// A shortcut as macOS menus write it: "⇧⌘N", "⌘↑", "⌃⇥", "⌘⌫". For places that list commands outside a menu (the palette).
public enum ShortcutGlyphs {
    /// Keys AppKit names by a control or function-key character.
    private static let special: [Character: String] = [
        "\r": "↩", "\u{3}": "⌤", "\u{1B}": "⎋", "\t": "⇥", "\u{19}": "⇥", " ": "Space", "\u{8}": "⌫", "\u{7F}": "⌫", "\u{F728}": "⌦",
        "\u{F700}": "↑", "\u{F701}": "↓", "\u{F702}": "←", "\u{F703}": "→",
        "\u{F729}": "↖", "\u{F72B}": "↘", "\u{F72C}": "⇞", "\u{F72D}": "⇟",
    ]

    /// `key` is an `NSMenuItem.keyEquivalent`: one character, "" = no shortcut. Modifiers come in the order menus draw them
    /// (⌃⌥⇧⌘). An upper-case letter means Shift, as in a menu.
    public static func text(key: String, control: Bool, option: Bool, shift: Bool, command: Bool) -> String {
        guard key.count == 1, let character = key.first else { return "" }
        var shift = shift
        let name: String
        if let glyph = special[character] {
            name = glyph
        } else if let scalar = character.unicodeScalars.first, (0xF704...0xF726).contains(scalar.value) {
            name = "F\(scalar.value - 0xF703)"
        } else {
            if character.isLetter, character.isUppercase { shift = true }
            name = key.uppercased()
        }
        return (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "") + name
    }
}
