import AppKit
import SuperExplorerCore

/// The shortcuts Welcome and the checklist show are **read from the registered commands** (`KeyChord`), never typed a second time, so they
/// cannot go stale when a story changes a key.
enum WelcomeShortcuts {
    /// "⇧⌘P" for the command with this id; `nil` when there is no such command or it has no shortcut.
    static func text(_ commandID: String) -> String? {
        guard let chord = AppRegistry.shared.command(commandID)?.keys else { return nil }
        let text = glyphs(chord)
        return text.isEmpty ? nil : text
    }

    /// "⌘1 – ⌘4": the first command's shortcut, an en dash and the last one's.
    static func range(_ first: String, _ last: String) -> String? {
        guard let a = text(first), let b = text(last) else { return nil }
        return "\(a) – \(b)"
    }

    static func glyphs(_ chord: KeyChord) -> String {
        let m = chord.modifiers
        return ShortcutGlyphs.text(
            key: chord.key, control: m.contains(.control), option: m.contains(.option), shift: m.contains(.shift), command: m.contains(.command))
    }

    // The ids of the commands the six checklist lines and the three steps name.
    static var addressBar: String? { text("go.edit-path") }
    static var search: String? { text("search.focus") }
    static var palette: String? { text(PaletteCatalog.openCommandID) }
    static var preview: String? { text("preview.toggle") }
    static var quickLook: String? { text("quicklook.space") }
    static var views: String? { range("view.as-icons", "view.as-gallery") }
    static var panes: String? { range("split.single", "split.quad") }
    static var twoPanes: String? { text("split.right") }
    static var openHere: String? { range("launcher.open1", "launcher.open\(LauncherRules.shortcutCount)") }
}
