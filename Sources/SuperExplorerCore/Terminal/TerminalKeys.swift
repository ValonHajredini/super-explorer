import Foundation

/// The keystrokes a terminal answers itself, before the menu bar (Terminal.app's habits): ⌘K clears, ⌘← / ⌘→ go to the start /
/// end of the line, ⌘⌫ deletes to the start, ⌥← / ⌥→ jump a word, ⌥⌦ deletes the next one. Everything else with ⌘ belongs to the
/// app (⌘C / ⌘V / ⌘A through the Edit menu); Option is not Meta, so ⌥L is still "@" on a German keyboard.
public enum TerminalKeys {
    public enum Key: Equatable, Sendable {
        case character(String)
        case left, right, delete, forwardDelete
        case other
    }

    public enum Action: Equatable, Sendable {
        case send(String)
        case clear
    }

    public static func action(_ key: Key, command: Bool, option: Bool, control: Bool, shift: Bool) -> Action? {
        guard !control, !shift else { return nil }
        if command, !option {
            switch key {
            case .character("k"): return .clear
            case .left: return .send("\u{01}")
            case .right: return .send("\u{05}")
            case .delete: return .send("\u{15}")
            default: return nil
            }
        }
        if option, !command {
            switch key {
            case .left: return .send("\u{1B}b")
            case .right: return .send("\u{1B}f")
            case .forwardDelete: return .send("\u{1B}d")
            default: return nil
            }
        }
        return nil
    }
}

/// What copies out of a terminal (TM10): ⌘C, and ⌃C while something is selected. Selecting never does.
///
/// A program that has the mouse (Claude Code's full screen, an editor) selects by itself: the terminal has no selection then,
/// and only the program can copy its own. It is told about ⌘C in the way it asked to be told about keys, or not at all.
public enum TerminalCopy {
    public enum Answer: Equatable, Sendable {
        /// Put the terminal's own selection on the clipboard.
        case selection
        /// Send the program `programKey`: what is selected is its own.
        case program
        case nothing
    }

    /// ⌘C as the kitty keyboard protocol writes it ("c" is 99, ⌘ alone is 1 + 8).
    public static let programKey = "\u{1B}[99;9u"

    /// ⌘C, Edit ▸ Copy and the right-click menu's Copy. `programReadsKeys`: the program asked for the kitty keyboard protocol —
    /// any other would take the sequence for typed text. With no mouse it has no selection to copy, so it is left alone.
    public static func command(hasSelection: Bool, programHasMouse: Bool, programReadsKeys: Bool) -> Answer {
        if hasSelection { return .selection }
        return programHasMouse && programReadsKeys ? .program : .nothing
    }

    /// ⌃C copies what the terminal has selected, and the selection goes, so the next ⌃C interrupts. With nothing selected it is
    /// the program's, always. (`hasSelection` is asked for ⌃C only: the answer may cost the text of 10,000 lines.)
    public static func controlC(
        _ key: TerminalKeys.Key, command: Bool, option: Bool, control: Bool, shift: Bool, hasSelection: @autoclosure () -> Bool
    ) -> Bool {
        key == .character("c") && control && !command && !option && !shift && hasSelection()
    }
}

/// The 16 ANSI colours, light and dark (Hap's `--term-*`): macOS has no semantic colour for them. Text and background are the
/// system's own.
public enum TerminalPalette {
    public static let light: [UInt32] = [
        0x1D1D1F, 0xC4262B, 0x1C7A45, 0x8A6200, 0x0A64D8, 0x9A3BB3, 0x0A7A8A, 0x8E8E93,
        0x6E6E73, 0xE5484D, 0x2E9E6A, 0xB07D00, 0x2F6FDB, 0xB04FD0, 0x1A98AA, 0xAEAEB2,
    ]
    public static let dark: [UInt32] = [
        0x48484A, 0xFF6A61, 0x32D74B, 0xFFD60A, 0x5EADFF, 0xDA8FFF, 0x64D2FF, 0xD1D1D6,
        0x8E8E93, 0xFF8A80, 0x66E07F, 0xFFE26A, 0x8CC4FF, 0xE8B0FF, 0x94E1FF, 0xFFFFFF,
    ]
}
