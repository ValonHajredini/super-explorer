import Foundation

/// File ▸ Make Alias (⌃⌘A): a Finder alias file next to each item, named the way Finder names it — `report.pdf alias`, then
/// `report.pdf alias 2`, … Blocking (call it off the main thread); like every file operation it never overwrites: the name is
/// taken with one atomic call first, and the bookmark is written into the file that call made.
public enum AliasMaker {
    /// Finder's name for the `n`th alias of `name` (the whole name, extension included, then " alias").
    public static func aliasName(_ name: String, n: Int) -> String {
        n <= 1 ? "\(name) alias" : "\(name) alias \(n)"
    }

    /// One alias per item, in its own folder. `items` are `(from: nil, to: the alias)`: a created file, so undo takes it away.
    public static func makeAliases(of sources: [URL]) -> OperationResult {
        var result = OperationResult()
        var seen = Set<URL>()
        for source in sources where seen.insert(source.fileNormalized).inserted {
            guard FileSystem.linkInfo(source) != nil else {
                result.failures.append(FileOpFailure(url: source, reason: .notFound))
                continue
            }
            do {
                let bookmark = try source.bookmarkData(options: .suitableForBookmarkFile, includingResourceValuesForKeys: nil, relativeTo: nil)
                let name = source.lastPathComponent
                let alias = try FileSystem.claimName(
                    in: source.deletingLastPathComponent(), nameAt: { aliasName(name, n: $0) }, create: FileSystem.makeFileExclusively)
                do {
                    try URL.writeBookmarkData(bookmark, to: alias)
                } catch {
                    try? FileManager.default.removeItem(at: alias)  // the empty file this call made, nothing else
                    throw error
                }
                result.items.append(JournalItem(from: nil, to: alias))
            } catch {
                result.failures.append(FileOpFailure(url: source, error: error))
            }
        }
        return result
    }
}
