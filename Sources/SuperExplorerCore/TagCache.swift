import Foundation

/// The Finder tags of the files the views have asked about (T1's `TagStore`): by path, and by the folder the files lie in.
///
/// It holds a bounded number of files, and **keeping one more costs the same however many it holds** (X28): when it was full, the whole cache
/// was gone through for every further file, so in a folder of 100,000 files every step froze the app for seconds from the 20,000th file on.
/// Making room therefore always makes room for thousands, and what goes is what was read longest ago.
public struct TagCache: Sendable {
    /// How many files of one folder are kept: more than anybody has on screen, few enough to read them all again when something in the folder changes.
    public let filesPerFolder: Int
    /// How many files are kept altogether.
    public let files: Int

    private var tags: [String: [FinderTag]] = [:]
    /// Folder → its files, in the order they were first read.
    private var filesByFolder: [String: [String]] = [:]

    public init(filesPerFolder: Int = 4_000, files: Int = 20_000) {
        self.filesPerFolder = max(filesPerFolder, 1)
        self.files = max(files, 1)
    }

    public var count: Int { tags.count }
    public var folders: [String] { Array(filesByFolder.keys) }

    /// The tags of the file at this (normalised) path; `nil` = not known, `[]` = it has none.
    public subscript(path: String) -> [FinderTag]? { tags[path] }

    /// The files known in `folder`.
    public func files(in folder: String) -> [String] { filesByFolder[folder] ?? [] }

    /// Keeps what was read. When there is no room, the folders go first that are neither `followed` nor among those of `read`.
    /// - Returns: the folders the files lie in, each once: two thousand files that arrive together lie in one, and nobody need ask two
    ///   thousand times about it.
    @discardableResult
    public mutating func store(_ read: [(path: String, tags: [FinderTag])], followed: some Collection<String> = EmptyCollection()) -> [String] {
        let byFolder = Dictionary(grouping: read) { PathUtil.folder(of: $0.path) }
        for (folder, read) in byFolder {
            let new = read.filter { tags.updateValue($0.tags, forKey: $0.path) == nil }
            if !new.isEmpty { filesByFolder[folder, default: []] += new.map(\.path) }
            while files(in: folder).count > filesPerFolder { forgetOlderHalf(of: folder) }
        }
        if tags.count > files {
            for folder in folders where byFolder[folder] == nil && !followed.contains(folder) { forget(folder: folder) }
        }
        while tags.count > files, let biggest = filesByFolder.max(by: { $0.value.count < $1.value.count }) { forgetOlderHalf(of: biggest.key) }
        return Array(byFolder.keys)
    }

    public mutating func forget(folder: String) {
        for path in filesByFolder.removeValue(forKey: folder) ?? [] { tags[path] = nil }
    }

    private mutating func forgetOlderHalf(of folder: String) {
        let known = files(in: folder)
        let kept = known.suffix(known.count / 2)
        for path in known.dropLast(kept.count) { tags[path] = nil }
        filesByFolder[folder] = kept.isEmpty ? nil : Array(kept)
    }
}
