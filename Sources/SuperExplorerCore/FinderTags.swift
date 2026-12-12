import Foundation

// Finder tags (T1) — the value types and the pure rules. macOS keeps a file's tags in the extended attribute
// `com.apple.metadata:_kMDItemUserTags`: a binary plist, an array of strings `"<name>\n<colour index>"`. `URLResourceValues.tagNames`
// reads / writes the names; the colour index is only in the attribute. Measured on macOS 27.2: the `tagNames` setter writes the
// seven standard names with their index (`Red\n6`) and EVERY other name with `\n0`, which also wipes the index a custom tag had
// (`Urgent\n6` → `Urgent\n0`) — so `TagStorage` writes through the setter and then puts the original strings back.

/// Finder's seven tag colours and "no colour". The raw value is the index Finder stores after the name.
public enum TagColor: Int, Sendable, CaseIterable, Hashable, Codable {
    case none = 0, gray, green, purple, blue, yellow, red, orange

    /// The colours in the order Finder lists them in its Tags menu and sidebar.
    public static let finderOrder: [TagColor] = [.red, .orange, .yellow, .green, .blue, .purple, .gray]

    /// The English name of the standard tag of this colour (`"Red"`); the app asks `NSWorkspace.fileLabels` for the user's language.
    public var englishName: String {
        switch self {
        case .none: return ""
        case .gray: return "Gray"
        case .green: return "Green"
        case .purple: return "Purple"
        case .blue: return "Blue"
        case .yellow: return "Yellow"
        case .red: return "Red"
        case .orange: return "Orange"
        }
    }
}

/// One tag on a file: its name (what identifies it) and the colour Finder draws for it.
public struct FinderTag: Sendable, Hashable, Codable {
    public var name: String
    public var color: TagColor

    public init(name: String, color: TagColor = .none) {
        self.name = name
        self.color = color
    }
}

/// The names of the seven standard tags in the user's language (`NSWorkspace.shared.fileLabels`: index 1…7 = gray … orange).
public struct StandardTags: Sendable, Equatable {
    /// Index 0…7: the name of the standard tag with that colour index (index 0 is unused).
    public let names: [String]

    public static let english = StandardTags(names: TagColor.allCases.map(\.englishName))

    /// `labels` is what `NSWorkspace.shared.fileLabels` returns (eight entries); anything else falls back to English.
    public init(names: [String]) {
        self.names = names.count == 8 ? names : TagColor.allCases.map(\.englishName)
    }

    /// The seven standard tags, in Finder's menu order.
    public var tags: [FinderTag] {
        TagColor.finderOrder.map { FinderTag(name: names[$0.rawValue], color: $0) }
    }

    /// The colour of the standard tag called `name` (case and Unicode form ignored); `.none` for any other name.
    public func color(named name: String) -> TagColor {
        let folded = TagNames.fold(name)
        for color in TagColor.finderOrder where TagNames.fold(names[color.rawValue]) == folded { return color }
        // an English name still means its colour on a Mac in another language (a file tagged elsewhere)
        for color in TagColor.finderOrder where TagNames.fold(color.englishName) == folded { return color }
        return .none
    }
}

public enum TagNames {
    /// A tag name is at most this long (longer input is cut).
    public static let maxLength = 100

    /// What names are compared by: Unicode form and case ignored (Finder treats "red" and "Red" as one tag).
    public static func fold(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    public static func same(_ a: String, _ b: String) -> Bool { a == b || fold(a) == fold(b) }

    /// What the user typed as a tag name, made usable: control characters (a newline would corrupt the `name\ncolour` form) become
    /// spaces, the ends are trimmed, at most `maxLength` characters. `nil` = nothing usable.
    public static func clean(_ input: String) -> String? {
        var text = ""
        text.reserveCapacity(input.count)
        for scalar in input.unicodeScalars {
            text.unicodeScalars.append(CharacterSet.controlCharacters.contains(scalar) || scalar == "\u{2028}" || scalar == "\u{2029}" ? " " : scalar)
        }
        var trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.count > maxLength { trimmed = String(trimmed.prefix(maxLength)).trimmingCharacters(in: .whitespaces) }
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// The attribute's strings: `"Red\n6"`, `"Urgent\n0"`, or a bare `"Clients"` (written by software that knows no colours).
public enum TagCodec {
    public static func parse(_ raw: String) -> FinderTag {
        if let newline = raw.lastIndex(of: "\n") {
            let suffix = raw[raw.index(after: newline)...]
            if suffix.count == 1, let digit = suffix.first?.wholeNumberValue, let color = TagColor(rawValue: digit) {
                return FinderTag(name: String(raw[..<newline]), color: color)
            }
        }
        return FinderTag(name: raw, color: .none)
    }

    /// The string for a new entry: the colour index always follows the name, as the system writes it.
    public static func raw(_ tag: FinderTag) -> String { "\(tag.name)\n\(tag.color.rawValue)" }

    public static func name(ofRaw raw: String) -> String { parse(raw).name }
}

/// What is known about the colours of tags that have a name of their own (`Urgent`, `Clients`): Finder keeps the colour of a
/// custom tag in a registry that is not readable without Finder (measured: no `SyncedPreferences` file, `FavoriteTagNames` has
/// names only), and a file written by the system's `tagNames` setter carries `\n0`. So the colour is remembered the first time a
/// file shows it (the attribute Finder wrote says `Urgent\n6`) and used for the same name when the attribute says nothing.
public struct TagColorBook: Sendable, Codable, Equatable {
    /// Folded name → colour index (1…7).
    public private(set) var learned: [String: Int]
    public static let capacity = 400

    public init(learned: [String: Int] = [:]) { self.learned = learned }

    /// Remember the colour of every coloured tag in `tags`. `true` if the book changed.
    @discardableResult
    public mutating func learn(_ tags: [FinderTag]) -> Bool {
        var changed = false
        for tag in tags where tag.color != .none {
            let key = TagNames.fold(tag.name)
            if learned[key] != tag.color.rawValue {
                if learned[key] == nil, learned.count >= Self.capacity { continue }
                learned[key] = tag.color.rawValue
                changed = true
            }
        }
        return changed
    }

    /// The colour to draw for `tag`: its own, else the standard colour of its name, else what was learned, else none.
    public func resolved(_ tag: FinderTag, standard: StandardTags) -> FinderTag {
        if tag.color != .none { return tag }
        let known = color(named: tag.name, standard: standard)
        return known == .none ? tag : FinderTag(name: tag.name, color: known)
    }

    public func color(named name: String, standard: StandardTags) -> TagColor {
        let std = standard.color(named: name)
        if std != .none { return std }
        return learned[TagNames.fold(name)].flatMap(TagColor.init(rawValue:)) ?? .none
    }
}

/// Which dots a file wears next to its name.
public enum TagDots {
    /// Finder draws at most this many overlapping dots.
    public static let maxDots = 3

    /// One dot per distinct colour, in the order the tags are on the file, at most `maxDots`; a tag without a colour draws none.
    public static func colors(of tags: [FinderTag]) -> [TagColor] {
        var out: [TagColor] = []
        for tag in tags where tag.color != .none && !out.contains(tag.color) {
            out.append(tag.color)
            if out.count == maxDots { break }
        }
        return out
    }
}
