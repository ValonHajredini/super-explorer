import Foundation

/// The rules that keep an extraction inside its folder ("zip-slip"), decided on names alone so they are unit-tested without a file:
/// an entry may only be a plain path below the destination, and a symbolic link may only point at something below it that is not
/// itself reached through another link. The extractor applies them to the **whole archive before the first byte is written**, and
/// then again at write time with `O_NOFOLLOW` on every folder it passes (the second line of defence).
public enum ZipPaths {
    /// The folders and name of an entry below the destination (`"a/b/c.txt"` → `["a", "b", "c.txt"]`; empty and `.` parts dropped),
    /// or why the name is refused: an absolute path, a `..` anywhere, a NUL.
    public static func components(of name: String) -> Result<[String], ZipUnsafeReason> {
        if name.contains("\0") { return .failure(.nulByte) }
        if name.hasPrefix("/") { return .failure(.absolutePath) }
        var parts: [String] = []
        for part in name.split(separator: "/", omittingEmptySubsequences: true) {
            if part == "." { continue }
            if part == ".." { return .failure(.parentTraversal) }
            parts.append(String(part))
        }
        return .success(parts)
    }

    /// How the file system compares names (APFS: canonically equivalent Unicode is one name, and so are two names with the same **full
    /// case folding** — `ﬁ` is `fi`, `ß` is `ss`, `ſ` is `s`, which `lowercased()` would keep apart): the key a set of paths is kept
    /// under, so `Link` and `link/x` meet.
    static func key(_ components: some Sequence<String>) -> String {
        components.joined(separator: "/").folding(options: .caseInsensitive, locale: nil).precomposedStringWithCanonicalMapping
    }

    /// How deep and how long a path inside an archive may be to be extracted: deeper than any real project, and short enough that what
    /// lands can still be opened by its path (`PATH_MAX` is 1,024 bytes).
    public static let depthLimit = 128
    public static let lengthLimit = 1024

    /// Why a symbolic link at `link` (its components below the destination) may not point at `target`, or `nil` when it may. A link
    /// is accepted when its target is relative, never climbs above the extracted folder, and goes through no other link of the archive
    /// (so what it names is what the plain path says, wherever the other links lead). `links` = the keys of every link in the archive.
    /// `floor` = how many leading components of `link` ARE the extracted folder: 1 when the archive's lone top folder is the result —
    /// a link must not leave it even to come back, because it may land as "name 2" next to the user's own "name".
    public static func linkProblem(target: String, link: [String], links: Set<String>, floor: Int = 0) -> ZipUnsafeReason? {
        if target.contains("\0") { return .nulByte }
        if target.isEmpty || target.hasPrefix("/") { return .linkPointsOut(target: target) }
        var stack = Array(link.dropLast())
        let parts = target.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
        for (index, part) in parts.enumerated() {
            if part == ".." {
                if stack.count <= floor { return .linkPointsOut(target: target) }
                stack.removeLast()
            } else {
                stack.append(String(part))
                // going on from a link: the rest of the path means what that link says, which this check cannot see
                if index < parts.count - 1, links.contains(key(stack)) { return .linkPointsOut(target: target) }
            }
        }
        return nil
    }

    /// Does the path of an entry run through one of the archive's own links (`link -> dir`, then `link/file`)?
    public static func runsThroughLink(_ components: [String], links: Set<String>) -> Bool {
        guard components.count > 1 else { return false }
        for end in 1..<components.count where links.contains(key(components[..<end])) { return true }
        return false
    }
}
