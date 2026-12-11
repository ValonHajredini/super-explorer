import Foundation

/// What the list remembers about each folder — how it is sorted and which columns it shows — and the choice that folders
/// without a memory of their own start with: the last one the user made anywhere ("default to the last used").
/// A pure value (the app keeps one in `<userData>/settings/list-view.json`); every rule here is unit-tested.
public struct ListViewSettings: Codable, Equatable, Sendable {
    public struct Choice: Codable, Equatable, Sendable {
        public var sort: SortSpec?
        public var columns: ListColumnLayout?
        /// Order of use (a counter, not a clock), so the least recently used folders can be forgotten.
        public var stamp: Int = 0

        public init(sort: SortSpec? = nil, columns: ListColumnLayout? = nil, stamp: Int = 0) {
            self.sort = sort
            self.columns = columns
            self.stamp = stamp
        }
    }

    /// Folders remembered at most; past it the least recently touched go (a settings file must not grow for ever).
    public static let capacity = 5_000

    public var lastUsed = Choice()
    public var folders: [String: Choice] = [:]
    private var counter = 0

    public init() {}

    // MARK: reading

    /// The sort a pane arriving in `path` shows: the folder's own, else the last one chosen anywhere, else Finder's default.
    public func sort(for path: String) -> SortSpec {
        folders[path]?.sort ?? lastUsed.sort ?? .default
    }

    public func columns(for path: String) -> ListColumnLayout {
        folders[path]?.columns ?? lastUsed.columns ?? .default
    }

    // MARK: remembering (what the user chose)

    public mutating func remember(sort: SortSpec, for path: String) {
        var choice = folders[path] ?? Choice()
        choice.sort = sort
        touch(&choice)
        folders[path] = choice
        lastUsed.sort = sort
        evictIfNeeded()
    }

    public mutating func remember(columns: ListColumnLayout, for path: String) {
        var choice = folders[path] ?? Choice()
        choice.columns = columns
        touch(&choice)
        folders[path] = choice
        lastUsed.columns = columns
        evictIfNeeded()
    }

    private mutating func touch(_ choice: inout Choice) {
        counter += 1
        choice.stamp = counter
    }

    private mutating func evictIfNeeded() {
        guard folders.count > Self.capacity else { return }
        let drop = folders.sorted { $0.value.stamp < $1.value.stamp }.prefix(folders.count - Self.capacity * 9 / 10)
        for (path, _) in drop { folders[path] = nil }
    }

    // MARK: follow a rename / move

    /// A folder was renamed or moved: its choices — and those of the folders inside it — now belong to the new path
    /// (replacing whatever an earlier folder of that name had left there).
    public mutating func rebase(from old: String, to new: String) {
        guard old != new else { return }
        var moved: [String: Choice] = [:]
        for (path, choice) in folders where path == old || path.hasPrefix(old + "/") {
            moved[new + path.dropFirst(old.count)] = choice
            folders[path] = nil
        }
        for (path, choice) in moved { folders[path] = choice }
    }

    /// Forget a folder (trashed).
    public mutating func forget(_ path: String) { folders[path] = nil }

    // MARK: Codable (the counter is part of the file so the order of use survives a relaunch)

    private enum CodingKeys: String, CodingKey { case lastUsed, folders, counter }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        lastUsed = try c.decodeIfPresent(Choice.self, forKey: .lastUsed) ?? Choice()
        folders = try c.decodeIfPresent([String: Choice].self, forKey: .folders) ?? [:]
        counter = try c.decodeIfPresent(Int.self, forKey: .counter) ?? 0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(lastUsed, forKey: .lastUsed)
        try c.encode(folders, forKey: .folders)
        try c.encode(counter, forKey: .counter)
    }
}
