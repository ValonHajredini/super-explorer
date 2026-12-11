import Foundation

/// The naming rules of every operation that puts an item next to others: paste ("name 2"), duplicate ("name copy",
/// "name copy 2"), new folder / file ("untitled folder 2"), and the rules for what a user may type when renaming.
/// Ported from Hap's `fsNaming.ts` + `file-ops/logic.ts` (logic and decisions, not code); unit-tested in `FileNamingTests`.
public enum FileNaming {
    public static let newFolderName = "untitled folder"

    /// The kinds of empty file ⌥⌘N / the background menu create.
    public enum NewFileKind: String, Sendable, CaseIterable {
        case text, markdown
        /// What the first one is called; a taken name is numbered (`untitled 2.txt`).
        public var firstName: String { self == .text ? "untitled.txt" : "untitled.md" }
    }

    // MARK: splitting

    /// Node's `path.extname`: the part from the last dot on (`".txt"`), `""` for a dotfile (`.gitignore`) or no dot.
    public static func extname(_ name: String) -> String {
        guard name != ".", name != "..", let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return String(name[dot...])
    }

    /// Base + extension of a name. `isDirectory` is "a directory on disk": a plain folder has no extension (`Photos 2026.07`),
    /// a package keeps its own (`Foo.app` → `Foo` + `.app`, so a copy is `Foo copy.app`, never the plain folder `Foo.app copy`).
    /// `.tar.gz`-style names split before the `.tar`.
    public static func split(_ name: String, isDirectory: Bool) -> (base: String, ext: String) {
        if isDirectory && !Packages.isPackageName(name) { return (name, "") }
        var ext = extname(name)
        var base = String(name.dropLast(ext.count))
        if !ext.isEmpty, base.lowercased().hasSuffix(".tar") {
            ext = String(base.suffix(4)) + ext
            base = String(base.dropLast(4))
        }
        return (base, ext)
    }

    // MARK: numbering

    /// `one.txt` → `one 2.txt` (n = 2), `one 3.txt` (n = 3); folders `name 2`. A paste into the folder an item is in uses this.
    public static func numbered(_ name: String, isDirectory: Bool, n: Int) -> String {
        let (base, ext) = split(name, isDirectory: isDirectory)
        return "\(base) \(n)\(ext)"
    }

    /// The n-th name of a duplicate: `one copy.txt` (n = 1), `one copy 2.txt` (n = 2), …; folders `name copy`. Duplicating a
    /// copy keeps counting (`one copy 2.txt` → `one copy 3.txt`) instead of piling up `one copy copy.txt`.
    public static func copyName(_ name: String, isDirectory: Bool, n: Int) -> String {
        let (base, ext) = split(name, isDirectory: isDirectory)
        var stem = base
        if let tail = base.range(of: " copy( [0-9]+)?$", options: .regularExpression) { stem.removeSubrange(tail) }
        if stem.isEmpty { stem = base }
        return n <= 1 ? "\(stem) copy\(ext)" : "\(stem) copy \(n)\(ext)"
    }

    /// The name of the first item of a paste (n = 1 is the name itself).
    public static func pasteName(_ name: String, isDirectory: Bool, n: Int) -> String {
        n <= 1 ? name : numbered(name, isDirectory: isDirectory, n: n)
    }

    /// `untitled folder`, `untitled folder 2`, …
    public static func newFolderName(n: Int) -> String {
        n <= 1 ? newFolderName : numbered(newFolderName, isDirectory: true, n: n)
    }

    /// `untitled.txt`, `untitled 2.txt`, … / `untitled.md`, `untitled 2.md`, …
    public static func newFileName(_ kind: NewFileKind, n: Int) -> String {
        n <= 1 ? kind.firstName : numbered(kind.firstName, isDirectory: false, n: n)
    }

    // MARK: what a rename selects

    /// How many leading UTF-16 units of `name` a rename pre-selects (what `NSTextView.selectedRange` counts): all of a folder's
    /// name, the name without its extension for a file (`notes.md` → 5, `site.tar.gz` → 4); a dotfile or a name without a dot is
    /// selected whole. `isFolder` is a real folder — a package (`Foo.app`) is a file here, its `.app` is left out.
    public static func baseNameLength(_ name: String, isFolder: Bool) -> Int {
        if isFolder { return name.utf16.count }
        let (base, ext) = split(name, isDirectory: false)
        return ext.isEmpty ? name.utf16.count : base.utf16.count
    }

    // MARK: what a user may type

    /// Why a typed name cannot be used. Finder keeps `/` and `:` apart on disk and on screen (a `:` on disk is shown as `/`), so a
    /// name with either is refused instead of being stored as something it is not shown as.
    public enum NameProblem: Sendable, Equatable {
        case empty
        case dot(String)
        case containsSlash
        case containsColon
        case containsNull
        case tooLong

        /// Plain words for an alert (`name` is what the user typed).
        public func message(for name: String) -> String {
            switch self {
            case .empty: return "The name can’t be empty."
            case .dot(let dots): return "“\(dots)” can’t be used as a name."
            case .containsSlash, .containsColon:
                return "The name “\(name)” can’t be used. Names can’t contain a slash (/) or a colon (:)."
            case .containsNull: return "The name can’t contain a null character."
            case .tooLong: return "The name “\(name)” is too long. Use a name with fewer characters."
            }
        }
    }

    /// The longest name macOS accepts (APFS / HFS+: 255 UTF-8 bytes).
    public static let maxNameBytes = 255

    public static func problem(with name: String) -> NameProblem? {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .empty }
        if name == "." || name == ".." { return .dot(name) }
        if name.contains("/") { return .containsSlash }
        if name.contains(":") { return .containsColon }
        if name.contains("\0") { return .containsNull }
        if name.utf8.count > maxNameBytes { return .tooLong }
        return nil
    }

    // MARK: the "this name hides the item" question

    /// A rename that puts a dot in front of a name hides the item (a dot-file). Finder refuses such a name outright; a file
    /// explorer for people who do want a `.env` asks instead — but only where the item would vanish from the list.
    public struct HidingName: Sendable, Equatable {
        public let name: String
        public var question: String { "Are you sure you want to use a name that begins with a dot “.”?" }
        public var detail: String {
            "“\(name)” will be hidden. To see hidden items, choose View > Show Hidden Files."
        }
        public var useTitle: String { "Use Dot" }
        public var cancelTitle: String { "Cancel" }
    }

    /// `nil` unless the rename turns a visible name into a dot-file while hidden items are not shown (then the item would
    /// seem to disappear).
    public static func hidingName(from old: String, to new: String, showsHidden: Bool) -> HidingName? {
        guard !showsHidden, new.hasPrefix("."), !old.hasPrefix(".") else { return nil }
        return HidingName(name: new)
    }

    // MARK: the "change the extension?" question

    /// Finder asks before a rename changes or drops a file's extension (the file may open in another app).
    public struct ExtensionChange: Sendable, Equatable {
        public enum Kind: Sendable, Equatable { case changed, removed }
        public let kind: Kind
        /// With the dot (`.txt`).
        public let old: String
        /// With the dot (`.md`); empty when removed.
        public let new: String

        public var question: String {
            switch kind {
            case .changed: return "Are you sure you want to change the extension from “\(old)” to “\(new)”?"
            case .removed: return "Are you sure you want to remove the extension “\(old)”?"
            }
        }
        public var detail: String { "If you make this change, your document may open in a different application." }
        public var useTitle: String { kind == .changed ? "Use \(new)" : "Remove \(old)" }
        public var keepTitle: String { "Keep \(old)" }
    }

    /// `nil` when the rename keeps the extension (case aside), when `from` is a real folder, or when a name gains one (a
    /// "Report" renamed "Report 2.1" is not worth a question).
    public static func extensionChange(from old: String, to new: String, isFolder: Bool) -> ExtensionChange? {
        if isFolder { return nil }
        let oldExt = extname(old)
        let newExt = extname(new)
        if oldExt.isEmpty || oldExt.lowercased() == newExt.lowercased() { return nil }
        return ExtensionChange(kind: newExt.isEmpty ? .removed : .changed, old: oldExt, new: newExt)
    }

    /// The name the "Keep .txt" answer makes: what was typed, with the old extension in place of whatever it ended with.
    public static func keepingExtension(of old: String, in typed: String) -> String {
        let oldExt = extname(old)
        let base = String(typed.dropLast(extname(typed).count))
        return base + oldExt
    }
}
