import Foundation

/// The text a drop or a paste of files types into a terminal.
public enum TerminalText {
    /// `text` as ONE shell word: 'single quotes' (nothing inside them is special to zsh or bash), a quote inside becomes '\''.
    /// A control character in a name (a newline) cannot be typed into a line editor — it would press Enter — so such a name is
    /// written in ANSI-C form, $'a\x0ab'; a quote and "!" are written as \x27 and \x21 there too (bash 3.2 looks for history
    /// expansion without knowing $'…').
    public static func quote(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isControl) else {
            return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        var body = ""
        for scalar in text.unicodeScalars {
            if scalar == "\\" {
                body += "\\\\"
            } else if isControl(scalar), scalar.value > 0x7F {
                body.unicodeScalars.append(scalar)  // C1 controls are two bytes: no single \x escape names them
            } else if isControl(scalar) || scalar == "'" || scalar == "!" {
                body += String(format: "\\x%02x", scalar.value)
            } else {
                body.unicodeScalars.append(scalar)
            }
        }
        return "$'" + body + "'"
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool { scalar.properties.generalCategory == .control }

    /// Each path quoted, space-separated, one space after the last so the next word is a new one (Terminal.app does the same).
    /// No Return.
    public static func paths(_ paths: [String]) -> String {
        paths.isEmpty ? "" : paths.map(quote).joined(separator: " ") + " "
    }

    /// ⌘V with files on the pasteboard types their paths — unless there is other text there too (Finder puts the files' names
    /// beside them): then it is a paste of text.
    public static func pasted(files: [String], string: String?) -> String? {
        guard !files.isEmpty else { return string }
        let lines = (string ?? "").components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let names = Set(files + files.map { ($0 as NSString).lastPathComponent })
        return lines.allSatisfy(names.contains) ? paths(files) : string
    }

    /// ⌘V with nothing to type on the pasteboard but a picture (a screenshot, an image copied in an app): a terminal cannot type
    /// a picture, so the program is told that a paste happened — an EMPTY bracketed paste, as iTerm2 sends — and reads the
    /// picture off the clipboard itself (Claude Code does: its ⌃V does the same without the paste). Only for a program that
    /// asked for bracketed pastes; anybody else is sent nothing.
    public static func picturePaste(bracketed: Bool) -> String? {
        bracketed ? paste("", bracketed: true) : nil
    }

    /// What is sent for pasted `text`: wrapped in bracketed-paste marks when the program asked for them (the closing mark is
    /// taken out of the text, so it cannot end the paste early), else with line ends as Return.
    public static func paste(_ text: String, bracketed: Bool) -> String {
        guard bracketed else { return text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r") }
        return "\u{1B}[200~" + text.replacingOccurrences(of: "\u{1B}[201~", with: "") + "\u{1B}[201~"
    }
}
