import Foundation

/// The rules of "Rename N Items" (I2; Hap's E2.7), as pure functions: what each item would be called, and which of the new names
/// cannot be used. The modes are Finder's: Replace Text, Add Text, Format. No file system, no UI — the sheet only shows this, and
/// `FileOperations.renameMany` does the renaming.
///
/// Every mode works on the **base name**: the extension (`.jpg`, `.tar.gz`) always stays, and a folder's whole name is its base
/// (`FileNaming.split`, the rule a rename in place pre-selects by).
public enum BatchRename {
    public enum Mode: String, CaseIterable, Sendable { case replace, add, format }
    /// `index`: Photo 1, Photo 2 · `counter`: Photo 01, Photo 02 · `date`: Photo 2026-12-11 08.49.00
    public enum NameFormat: String, CaseIterable, Sendable { case index, counter, date }
    public enum Position: String, CaseIterable, Sendable { case after, before }

    public struct Settings: Sendable, Equatable {
        public var mode: Mode = .replace
        /// Replace Text: every occurrence of this (case-sensitive) …
        public var find = ""
        /// … becomes this.
        public var replaceWith = ""
        /// Add Text: this goes before or after the base name.
        public var addText = ""
        public var addPosition: Position = .after
        /// Format: the numbering style, the name it numbers, the first number (as typed) and its place.
        public var format: NameFormat = .index
        public var customName = ""
        public var start = "1"
        public var formatPosition: Position = .after

        public init() {}
    }

    /// What the rules need to know about each selected item.
    public struct Source: Sendable, Equatable {
        public var url: URL
        public var name: String
        /// A directory on disk that is not a package: its whole name is its base.
        public var isFolder: Bool
        /// The "Name and Date" format uses it.
        public var modified: Date

        public init(url: URL, isFolder: Bool, modified: Date) {
            self.url = url.fileNormalized
            self.name = url.lastPathComponent
            self.isFolder = isFolder
            self.modified = modified
        }

        public var folder: URL { url.parentFolder }
    }

    public enum Problem: Sendable, Equatable {
        /// The name cannot be used at all (empty, "/" or ":", too long).
        case invalid(FileNaming.NameProblem)
        /// A dot in front would hide the item, and hidden items are not shown.
        case hidden
        /// Another item of the batch ends up with the same name (one that keeps its own name counts: it holds it).
        case duplicate
        /// Something in the folder that is not part of the batch has the name.
        case taken

        /// The words beside the row.
        public var message: String {
            switch self {
            case .invalid(.empty): String(localized: "The name can’t be empty.")
            case .invalid(.containsSlash), .invalid(.containsColon): String(localized: "A name can’t contain “/” or “:”.")
            case .invalid(.tooLong): String(localized: "The name is too long.")
            case .invalid: String(localized: "This name can’t be used.")
            case .hidden: String(localized: "A name that begins with a dot would hide the item.")
            case .duplicate: String(localized: "Another item would get the same name.")
            case .taken: String(localized: "An item with that name already exists.")
            }
        }

        public var kind: String {
            switch self {
            case .invalid: "invalid"
            case .hidden: "hidden"
            case .duplicate: "duplicate"
            case .taken: "taken"
            }
        }
    }

    public struct Preview: Sendable, Equatable, Identifiable {
        public var url: URL
        public var oldName: String
        public var newName: String
        public var problem: Problem?
        public var id: URL { url }
        /// An item whose name stays is left out of the rename.
        public var changed: Bool { newName != oldName }
    }

    public struct Summary: Sendable, Equatable {
        public var changes: Int
        public var conflicts: Int
        /// Rename may be pressed: something changes and nothing is wrong.
        public var canRename: Bool { changes > 0 && conflicts == 0 }
    }

    /// The first number of a Format rename: a whole number from 0 up; blank or nonsense is 1.
    public static func startNumber(_ text: String) -> Int {
        guard let n = Int(text.trimmingCharacters(in: .whitespaces)) else { return 1 }
        return min(max(0, n), 1_000_000_000)
    }

    /// "2026-12-11 08.49.00": local time, no characters a file name can't have.
    public static func dateLabel(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return formatter.string(from: date)
    }

    /// The new base and extension of each source, in order. The numbers of a Format rename follow the order of `sources` (the
    /// pane's order for the selection).
    private static func parts(_ sources: [Source], _ settings: Settings, timeZone: TimeZone) -> [(base: String, ext: String)] {
        let first = startNumber(settings.start)
        let width = max(2, String(first + max(0, sources.count - 1)).count)
        return sources.enumerated().map { i, source in
            let (base, ext) = FileNaming.split(source.name, isDirectory: source.isFolder)
            switch settings.mode {
            case .replace:
                // names come from the disk decomposed ("u" + "¨"), typed text composed ("ü"): compose both, then compare the
                // characters as they are (`literal`: no folding, case-sensitive). A name nothing matched in stays "unchanged".
                let find = settings.find.precomposedStringWithCanonicalMapping
                let next = find.isEmpty
                    ? base : base.precomposedStringWithCanonicalMapping.replacingOccurrences(of: find, with: settings.replaceWith, options: .literal)
                return (next, ext)
            case .add:
                return (settings.addPosition == .before ? settings.addText + base : base + settings.addText, ext)
            case .format:
                let number = first + i
                let label =
                    switch settings.format {
                    case .index: String(number)
                    case .counter: String(repeating: "0", count: max(0, width - String(number).count)) + String(number)
                    case .date: dateLabel(source.modified, timeZone: timeZone)
                    }
                let words = settings.formatPosition == .before ? [label, settings.customName] : [settings.customName, label]
                return (words.filter { !$0.isEmpty }.joined(separator: " "), ext)
            }
        }
    }

    public static func newNames(_ sources: [Source], _ settings: Settings, timeZone: TimeZone = .current) -> [String] {
        parts(sources, settings, timeZone: timeZone).map { $0.base + $0.ext }
    }

    /// What every item would be called, and what is wrong with it. `existing` lists, per folder, every name found in it (hidden
    /// items too). The names the batch's own items have now do not count: they are about to be free (or renamed again).
    public static func preview(
        _ sources: [Source], _ settings: Settings, existing: [URL: [String]], showsHidden: Bool = false, timeZone: TimeZone = .current
    ) -> [Preview] {
        struct Key: Hashable {
            var folder: URL
            var name: String
        }
        func key(_ folder: URL, _ name: String) -> Key { Key(folder: folder, name: FileOperations.comparable(name)) }

        let parts = parts(sources, settings, timeZone: timeZone)
        let own = Set(sources.map { key($0.folder, $0.name) })
        // what is NOT part of the batch, built once: a preview of a thousand items in a folder of thousands is one pass
        var others = Set<Key>()
        for (folder, names) in existing {
            for name in names {
                let k = key(folder.fileNormalized, name)
                if !own.contains(k) { others.insert(k) }
            }
        }
        var uses: [Key: Int] = [:]
        for (i, source) in sources.enumerated() { uses[key(source.folder, parts[i].base + parts[i].ext), default: 0] += 1 }

        return sources.enumerated().map { i, source in
            let name = parts[i].base + parts[i].ext
            var preview = Preview(url: source.url, oldName: source.name, newName: name, problem: nil)
            let changed = preview.changed
            if changed, parts[i].base.trimmingCharacters(in: .whitespaces).isEmpty {
                preview.problem = .invalid(.empty)
            } else if changed, let problem = FileNaming.problem(with: name) {
                preview.problem = .invalid(problem)
            } else if changed, !showsHidden, name.hasPrefix("."), !source.name.hasPrefix(".") {
                preview.problem = .hidden
            } else if (uses[key(source.folder, name)] ?? 0) > 1 {
                preview.problem = .duplicate
            } else if changed, others.contains(key(source.folder, name)) {
                preview.problem = .taken
            }
            return preview
        }
    }

    public static func summary(_ previews: [Preview]) -> Summary {
        Summary(changes: previews.filter(\.changed).count, conflicts: previews.filter { $0.problem != nil }.count)
    }

    /// Only the items whose name changes.
    public static func pairs(_ previews: [Preview]) -> [RenamePair] {
        previews.filter(\.changed).map { RenamePair(from: $0.url, to: $0.url.parentFolder.appendingPathComponent($0.newName).fileNormalized) }
    }

    /// May these items be renamed together? Not when one of them holds another: renaming the folder would change the path of the
    /// item inside it half-way through (a search's results can hold both).
    public static func canRenameTogether(_ urls: [URL]) -> Bool {
        let paths = urls.map { PathUtil.normalize($0.path) }
        let all = Set(paths)
        for path in paths {
            var parent = (path as NSString).deletingLastPathComponent
            while parent.count > 1 {
                if all.contains(parent) { return false }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        return true
    }
}
