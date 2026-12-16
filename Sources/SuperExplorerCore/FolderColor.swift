import Foundation

/// A folder's colour on macOS 27 IS its Finder colour tag (X16): Quick Look and Finder draw a folder in the colour of the LAST tag in
/// its `com.apple.metadata:_kMDItemUserTags` list that has one. Measured with Quick Look's icon on this Mac:
/// `[Red, Blue]` → blue, `[Blue, Red]` → red, `[Urgent\n6]` (a name of its own, red digit) → red, `[Work\n0]` → the default blue,
/// `[Work\n0, Green\n2]` → green. So "Folder Color ▸ Red" is a change of the tag list: drop the standard colour tags, then put the
/// chosen colour's standard tag LAST — it wins over a coloured tag with a name of its own, which stays on the folder.
public enum FolderColor {
    /// The colour a tag string stands for: the digit after the newline (`"Urgent\n6"` is red, `"Work\n0"` none); a string with no
    /// digit (a bare `"Red"` written by software that knows no colours) means the colour of its name when that is a standard one.
    public static func color(ofRaw raw: String, standard: StandardTags = .english) -> TagColor {
        if let digit = trailingDigit(of: raw) { return digit }
        return standard.color(named: raw)
    }

    /// The colour of the folder that holds these tag strings: the last one that has a colour wins; `.none` when no tag has one.
    public static func color(ofRaws raws: [String], standard: StandardTags = .english) -> TagColor {
        for raw in raws.reversed() {
            let color = color(ofRaw: raw, standard: standard)
            if color != .none { return color }
        }
        return .none
    }

    /// `raws` after choosing `color` for the folder: every STANDARD colour tag (the seven names in the user's language, or in English —
    /// whatever digit they carry) is taken off, every other tag stays where it is, then the standard tag of `color` is appended last so
    /// it wins. `nil` or `.none` only takes the standard colour tags off. Choosing the colour the folder already has changes nothing
    /// but the place of its tag, so a second choice gives the same list (idempotent).
    public static func setting(_ color: TagColor?, in raws: [String], standard: StandardTags = .english) -> [String] {
        var out = raws.filter { !isStandardColorTag($0, standard: standard) }
        if let color, color != .none {
            out.append(TagCodec.raw(FinderTag(name: standard.names[color.rawValue], color: color)))
        }
        return out
    }

    /// Is this string one of the seven standard colour tags (`Red\n6`, `Rot\n6`, a bare `Red`)?
    public static func isStandardColorTag(_ raw: String, standard: StandardTags = .english) -> Bool {
        standard.color(named: TagCodec.name(ofRaw: raw)) != .none
    }

    /// What the selected folders have in common, for the menu: `.all(color)` when every folder has that colour (`.none` included),
    /// `.mixed` when they differ, `.unknown` for an empty selection.
    public enum Coverage: Sendable, Equatable {
        case all(TagColor)
        case mixed
        case unknown
    }

    public static func coverage(of colors: [TagColor]) -> Coverage {
        guard let first = colors.first else { return .unknown }
        return colors.allSatisfy { $0 == first } ? .all(first) : .mixed
    }

    private static func trailingDigit(of raw: String) -> TagColor? {
        guard let newline = raw.lastIndex(of: "\n") else { return nil }
        let suffix = raw[raw.index(after: newline)...]
        guard suffix.count == 1, let digit = suffix.first?.wholeNumberValue else { return nil }
        return TagColor(rawValue: digit)
    }
}
