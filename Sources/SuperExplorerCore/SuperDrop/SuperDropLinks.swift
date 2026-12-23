import Foundation

/// The one rule that decides whether a symbolic link may travel and be made (NB5b, rule book §12.3). Pure: nothing on disk is looked at, nothing
/// is followed. The sender asks it before it lists a link and the receiver asks it again for every link entry, before a byte is written.
///
/// A link is safe when its target — resolved LEXICALLY against the link's own folder — stays inside the top-level item the link belongs to.
/// The resolution follows only the links of the transfer itself (a framework's `Versions/Current` is one), never more than 16 of them on
/// one way, and a loop is refused. Names are compared by the collision key (case, Unicode form), as the receiving file system would.
public enum SuperDropLinkRules {
    public static let maxTargetBytes = 1024
    public static let maxHops = 16
    private static let maxSteps = 20_000

    /// The target text alone: not empty, at most 1,024 bytes, not absolute, no control character, no empty component (`a//b`, a trailing `/`).
    public static func isWellFormed(target: String) -> Bool {
        guard !target.isEmpty, target.utf8.count <= maxTargetBytes, !target.hasPrefix("/") else { return false }
        for scalar in target.unicodeScalars where scalar.properties.generalCategory == .control { return false }
        for piece in target.split(separator: "/", omittingEmptySubsequences: false) where piece.isEmpty { return false }
        return true
    }

    /// The key a link table is looked up by: the collision keys of the path's components joined by `/`.
    public static func key(of components: [String]) -> String { SuperDropPaths.collisionKey(ofComponents: components) }

    /// Is the link at `path` (the components of its path, the first one the top-level item) with `target` safe, given every link of the transfer
    /// (`links`: key of a link's path → its target)?
    public static func isSafe(path: [String], target: String, links: [String: String]) -> Bool {
        guard path.count >= 2 else { return false }  // a link is never a top-level item
        var hops = 0
        var steps = 0
        // `stack` holds the real path being walked (no link in it), as collision keys
        var stack = path.dropLast().map { SuperDropPaths.collisionKey($0) }

        func walk(_ target: String) -> Bool {
            guard isWellFormed(target: target) else { return false }
            for piece in target.split(separator: "/", omittingEmptySubsequences: false) {
                steps += 1
                if steps > maxSteps { return false }
                if piece == "." { continue }
                if piece == ".." {
                    if stack.count <= 1 { return false }  // that leaves the item
                    stack.removeLast()
                    continue
                }
                stack.append(SuperDropPaths.collisionKey(String(piece)))
                if let inner = links[stack.joined(separator: "/")] {
                    hops += 1
                    if hops > maxHops { return false }
                    stack.removeLast()  // the link is replaced by what it points at, from its own folder
                    if !walk(inner) { return false }
                }
            }
            return true
        }
        return walk(target)
    }
}
