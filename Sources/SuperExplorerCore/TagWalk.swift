import Foundation

/// What Spotlight would answer about tags, computed by walking a folder and reading each file's tags itself. Used where Spotlight
/// cannot be relied on: under e2e (`SE_SPOTLIGHT_ROOT`: a temp fixture is not indexed quickly, and a test must not list the developer's
/// real tags) and by unit tests. Blocking — run it off the main thread.
public enum TagWalk {
    /// How many entries a walk looks at before it stops.
    public static let visitedLimit = 20_000

    /// Every tagged file under `root` with its tags; hidden entries and package contents are skipped, as Spotlight mostly does.
    public static func taggedFiles(under root: URL, visitedLimit: Int = TagWalk.visitedLimit) -> [URL: [FinderTag]] {
        var found: [URL: [FinderTag]] = [:]
        guard
            let walker = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles, .skipsPackageDescendants])
        else { return found }
        var visited = 0
        for case let url as URL in walker {
            visited += 1
            if visited > visitedLimit { break }
            let tags = TagStorage.read(url)
            if !tags.isEmpty { found[url.fileNormalized] = tags }
        }
        return found
    }

    /// The tag names in `files` with the number of files that carry each (spelled as the first file that has it spells it).
    public static func namesInUse(in files: [URL: [FinderTag]]) -> [(name: String, count: Int)] {
        var counts: [String: (name: String, count: Int)] = [:]
        for tags in files.values {
            var seen = Set<String>()
            for tag in tags {
                let key = TagNames.fold(tag.name)
                guard seen.insert(key).inserted else { continue }
                counts[key, default: (tag.name, 0)].count += 1
            }
        }
        return counts.values.sorted { $0.name < $1.name }
    }

    /// The files in `files` that carry a tag called `name`, in path order.
    public static func files(tagged name: String, in files: [URL: [FinderTag]]) -> [URL] {
        files.filter { $0.value.contains { TagNames.same($0.name, name) } }.keys.sorted { $0.path < $1.path }
    }
}
