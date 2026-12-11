import Darwin
import Foundation

/// What Go to Folder (⇧⌘G / ⌘L) does with the text the user typed or pasted: clean it, say where it leads, suggest folders
/// while it is typed. Ported from Hap's `address-bar/resolve.ts` (E1.2); synchronous file-system calls, so callers run it
/// off the main thread (`@concurrent`) — nothing here knows about a window.
public enum PathInput {
    /// At most this many folders are suggested.
    public static let maxSuggestions = 12

    /// Where typed text leads.
    public enum Resolution: Equatable, Sendable {
        /// Open this folder.
        case folder(URL)
        /// A file (or a package — packages are files): open its folder and select it.
        case file(dir: URL, select: URL)
        /// Nothing to open; the message is plain words for the sheet.
        case failure(String)
    }

    // MARK: cleaning

    private static let quotePairs: [(Character, Character)] = [
        ("\"", "\""), ("'", "'"), ("\u{201C}", "\u{201D}"), ("\u{2018}", "\u{2019}"), ("`", "`"),
    ]

    /// Trim, drop one pair of surrounding quotes (pasted from a terminal or a chat), trim again.
    public static func stripQuotes(_ input: String) -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        for (open, close) in quotePairs where s.count >= 2 && s.first == open && s.last == close {
            s = String(s.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
            break
        }
        return s
    }

    public enum Cleaned: Equatable, Sendable {
        case path(String)
        case failure(String)
    }

    /// `file:///Users/me/My%20Docs` → `/Users/me/My Docs`; `nil` when the URL is not usable.
    private static func pathFromFileURL(_ s: String) -> String? {
        guard let url = URL(string: s), url.scheme?.lowercased() == "file" else { return nil }
        if let host = url.host, !host.isEmpty, host != "localhost" { return nil }
        let decoded = url.path
        return decoded.isEmpty ? nil : decoded
    }

    /// `~` and `~/x` → under `home` (a trailing slash survives: suggestions need it). `~name` and `~name/x` → that user's home
    /// folder, as a shell and Finder's Go to Folder read it; a `~name` no user has is left alone (it may be a folder's name).
    private static func expandHome(_ s: String, home: URL) -> String {
        let base = home.path.hasSuffix("/") && home.path.count > 1 ? String(home.path.dropLast()) : home.path
        if s == "~" { return base.isEmpty ? "/" : base }
        if s.hasPrefix("~/") { return base + s.dropFirst() }
        if s.hasPrefix("~") {
            let rest = s.dropFirst()
            let name = String(rest.prefix { $0 != "/" })
            if let theirs = homeDirectory(ofUser: name) { return theirs + rest.dropFirst(name.count) }
        }
        return s
    }

    /// The home folder of the user with this short name (`getpwnam`), nil when there is none.
    private static func homeDirectory(ofUser name: String) -> String? {
        guard !name.isEmpty, let entry = getpwnam(name), let dir = entry.pointee.pw_dir else { return nil }
        let path = String(cString: dir)
        return path.isEmpty ? nil : PathUtil.normalize(path)
    }

    /// Typed text → a path string (absolute or relative, maybe with a trailing slash), or a message.
    public static func clean(_ raw: String, home: URL) -> Cleaned {
        var s = stripQuotes(raw)
        if s.lowercased().hasPrefix("file:") {
            guard let fromURL = pathFromFileURL(s) else { return .failure(String(localized: "That isn’t a valid file URL.")) }
            s = fromURL
        }
        return .path(expandHome(s, home: home))
    }

    /// The absolute path `cleaned` names, relative to `cwd`, with `.`, `..` and repeated slashes resolved.
    private static func absolute(_ cleaned: String, cwd: URL) -> URL {
        if cleaned.hasPrefix("/") { return PathUtil.url(cleaned) }
        return PathUtil.url(cwd.path + "/" + cleaned)
    }

    // MARK: resolving (Enter)

    /// Where `raw` leads. Follows symlinks (a link to a folder is a folder); a file or package opens its folder with the
    /// file named as the folder listing spells it (APFS answers to more than one spelling of a name).
    public static func resolve(_ raw: String, cwd: URL, home: URL) -> Resolution {
        let cleaned: String
        switch clean(raw, home: home) {
        case .failure(let message): return .failure(message)
        case .path(let p): cleaned = p
        }
        if cleaned.isEmpty { return .failure(String(localized: "Type a path to go to.")) }
        let target = absolute(cleaned, cwd: cwd)
        var info = stat()
        guard stat(target.path, &info) == 0 else {
            let code = errno
            if code == EACCES || code == EPERM { return .failure(String(localized: "You don’t have permission to open “\(target.path)”.")) }
            return .failure(String(localized: "“\(target.path)” doesn’t exist."))
        }
        let isDirectory = (info.st_mode & S_IFMT) == S_IFDIR
        if isDirectory && !Packages.isPackageName(target.lastPathComponent) { return .folder(asSpelledOnDisk(target)) }
        let dir = asSpelledOnDisk(target.parentFolder)
        return .file(dir: dir, select: onDiskURL(in: dir, name: target.lastPathComponent, typed: dir.appendingPathComponent(target.lastPathComponent).fileNormalized))
    }

    /// The folder with every name spelled as the disk has it. The file system answers to more than one spelling (case on APFS,
    /// composed or decomposed accents), so `/users/me/documents` opens — but a pane that kept the typed spelling would be titled
    /// "documents", would not light up its sidebar row and, going Up, would select a name the parent's listing does not have.
    /// One `getattrlist` per name, no listing; symlinks are NOT resolved (`/tmp/x` stays `/tmp/x`: the pane names a folder the way
    /// the user reached it). A name the disk reports differently for another reason (a mount point is named after its volume)
    /// is kept as typed.
    static func asSpelledOnDisk(_ folder: URL) -> URL {
        var out = "/"
        for typed in folder.pathComponents where typed != "/" {
            let here = URL(fileURLWithPath: out + typed, isDirectory: false)
            var name = typed
            if let stored = (try? here.resourceValues(forKeys: [.nameKey]))?.name, stored != typed, sameName(stored, typed) { name = stored }
            out += name + "/"
        }
        return PathUtil.url(out)
    }

    /// Two spellings one name answers to: the same but for case and Unicode form.
    private static func sameName(_ a: String, _ b: String) -> Bool {
        a.precomposedStringWithCanonicalMapping.lowercased() == b.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// The URL the folder listing carries for the item the user typed. The file system answers to more than one spelling
    /// (case on APFS, composed or decomposed accents), but the listing has the name as stored: a path in the other spelling
    /// would open the folder and select nothing. Exact name first, then the other Unicode form, then the other case.
    static func onDiskURL(in dir: URL, name: String, typed: URL) -> URL {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return typed }
        if names.contains(name) { return typed }
        let nfc = name.precomposedStringWithCanonicalMapping
        if let sameForm = names.first(where: { $0.precomposedStringWithCanonicalMapping == nfc }) {
            return dir.appendingPathComponent(sameForm).fileNormalized
        }
        let lower = nfc.lowercased()
        if let sameCase = names.first(where: { $0.precomposedStringWithCanonicalMapping.lowercased() == lower }) {
            return dir.appendingPathComponent(sameCase).fileNormalized
        }
        return typed
    }

    // MARK: suggesting (while typing)

    /// What "the same name" means when a name is TYPED: case, accents and Unicode form do not matter ("ube" finds
    /// "Übergröße", decomposed or not), and letters Finder treats as plain ones fold (ß → ss, æ → ae, ø → o…).
    /// For FINDING things only; a would-it-clash question keeps its stricter rule.
    public static func fold(_ name: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in name.decomposedStringWithCanonicalMapping.lowercased().unicodeScalars {
            switch scalar.properties.generalCategory {
            case .nonspacingMark, .spacingMark, .enclosingMark: continue
            default: break
            }
            switch scalar {
            case "ß": out.append(contentsOf: "ss".unicodeScalars)
            case "æ": out.append(contentsOf: "ae".unicodeScalars)
            case "œ": out.append(contentsOf: "oe".unicodeScalars)
            case "ø": out.append("o")
            case "ł": out.append("l")
            case "đ", "ð": out.append("d")
            case "ς": out.append("σ")
            default: out.append(scalar)
            }
        }
        return String(out).precomposedStringWithCanonicalMapping
    }

    /// Subfolders (full paths, at most `limit`) whose name starts with the last segment of `raw`, ignoring case, accents and
    /// Unicode form. Dot-folders are offered only when that segment starts with a dot; files, packages and dead links
    /// never are. Sorted the way Finder sorts names ("item2" before "item10").
    public static func suggestions(for raw: String, cwd: URL, home: URL, limit: Int = maxSuggestions) -> [URL] {
        if stripQuotes(raw) == "~" { return [home] }  // completes to `<home>/`
        guard case .path(let input) = clean(raw, home: home), !input.isEmpty else { return [] }

        let slash = input.lastIndex(of: "/")
        let parentPart = slash.map { String(input[...$0]) } ?? ""
        let segment = slash.map { String(input[input.index(after: $0)...]) } ?? input
        let parent = absolute(parentPart.isEmpty ? "." : parentPart, cwd: cwd)
        let wantHidden = segment.hasPrefix(".")
        let prefix = fold(segment)

        guard let names = try? FileManager.default.contentsOfDirectory(atPath: parent.path) else { return [] }
        let candidates =
            names
            .filter { (wantHidden || !$0.hasPrefix(".")) && fold($0).hasPrefix(prefix) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        var out: [URL] = []
        for name in candidates {
            if out.count >= limit { break }
            let full = parent.appendingPathComponent(name).fileNormalized
            if isFolder(full.path) && !Packages.isPackageName(name) { out.append(full) }
        }
        return out
    }

    /// A folder, following symlinks (a link to a folder counts, a broken link or a file does not).
    private static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// What Tab / → write into the field for a suggested folder: the full path and a trailing slash.
    public static func completion(for folder: URL) -> String {
        folder.path.hasSuffix("/") ? folder.path : folder.path + "/"
    }
}
