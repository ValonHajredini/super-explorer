import Foundation

// A custom command of the launcher bar (LB1; Hap's E6.3, "+ Add command…": `npm run dev`) runs in the folder, in Terminal.
//
// Hap typed `cd '<folder>' && <command>` into a new Terminal window, so the folder's name went through two layers of quoting. Here the
// folder is NEVER part of any shell text: the command goes into a small script file of ours, the folder path sits beside it as plain
// bytes the script reads as data (`read -d ''`, up to a NUL — a file name can hold anything but NUL and `/`), and the script `cd`s to
// what it read. The command line itself is the user's own text, run as they wrote it by their login shell's environment (the script
// is `zsh -il`: `.zprofile` and `.zshrc` run, so `PATH`, nvm and friends are there). The app starts Terminal with the script file as an
// argument (`NSWorkspace`), never through a shell.

public enum LauncherCommand {
    /// Longest command accepted.
    public static let maxLength = 2000

    public enum Problem: Error, Equatable, Sendable {
        case empty
        case tooLong
        case notOneLine

        public var message: String {
            switch self {
            case .empty: String(localized: "There is no command to run.")
            case .tooLong: String(localized: "That command is too long.")
            case .notOneLine: String(localized: "A command must be a single line.")
            }
        }
    }

    /// Why a command cannot be saved or run, or nil when it is fine.
    public static func problem(with command: String) -> Problem? {
        if command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .empty }
        if command.count > maxLength { return .tooLong }
        // a newline would be a second command, a control character a keystroke
        if command.unicodeScalars.contains(where: { ($0.value < 0x20 && $0.value != 0x09) || $0.value == 0x7F }) { return .notOneLine }
        return nil
    }

    /// The interpreter line. `-i` and `-l`: the user's own `.zshrc` / `.zprofile` run, as in a Terminal window they opened.
    public static let interpreter = "#!/bin/zsh -il"

    /// The script file's text for `command`. Reads the folder from `<this file>.folder`, deletes both files, goes there, runs the
    /// command, and leaves the user in an interactive shell in that folder (what typing the command into a window did).
    public static func script(for command: String) -> String {
        let line = command.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\t", with: " ")
        return """
            \(interpreter)
            # Super Explorer — a command of the "Open here" bar. Starts in the folder it was made for, then leaves you in a shell there.
            __se_dir=
            IFS= read -r -d '' __se_dir < "$0.folder"
            command rm -f -- "$0" "$0.folder"
            if [[ -z $__se_dir ]] || ! builtin cd -- "$__se_dir"; then
              print -u2 -- "Super Explorer: that folder is not there any more."
              exec "${SHELL:-/bin/zsh}" -il
            fi
            unset __se_dir
            \(line)
            exec "${SHELL:-/bin/zsh}" -il

            """
    }

    /// The sidecar file: the folder's path as UTF-8 bytes, ended by a NUL.
    public static func folderData(for folder: String) -> Data {
        var data = Data(folder.utf8)
        data.append(0)
        return data
    }

    /// A readable, safe file name for the script (it shows in Terminal's title): the label's letters, digits and a few separators.
    public static func scriptName(label: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_."))
        var cleaned = String(label.unicodeScalars.filter { allowed.contains($0) }.map(Character.init))
            .trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        if cleaned.count > 40 { cleaned = String(cleaned.prefix(40)).trimmingCharacters(in: .whitespaces) }
        return (cleaned.isEmpty ? "Launcher command" : cleaned) + ".command"
    }
}
