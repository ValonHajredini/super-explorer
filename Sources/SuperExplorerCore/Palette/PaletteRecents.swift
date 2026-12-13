import Foundation

/// The command palette's two "recently used" lists, kept in settings namespace `palette`.
public struct PaletteRecents: Codable, Equatable, Sendable {
    /// How many commands are remembered.
    public static let commandLimit = 12
    /// How many folders are remembered (the last ones visited in any pane).
    public static let folderLimit = 20

    /// Commands last run from the palette, most recent first.
    public private(set) var commands: [String]
    /// Folders last visited, most recent first.
    public private(set) var folders: [String]

    public init(commands: [String] = [], folders: [String] = []) {
        self.commands = Self.unique(commands.filter { !$0.isEmpty }, limit: Self.commandLimit) { $0 }
        self.folders = Self.unique(folders.filter { $0.hasPrefix("/") }, limit: Self.folderLimit, key: PinnedFolders.key)
    }

    private enum CodingKeys: String, CodingKey { case commands, folders }

    /// Read whatever the file holds: a list that is missing or damaged is empty, never a reason to drop the other one.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            commands: (try? c.decodeIfPresent([String].self, forKey: .commands)) ?? [],
            folders: (try? c.decodeIfPresent([String].self, forKey: .folders)) ?? [])
    }

    /// The command goes to the front.
    public mutating func note(command: String) {
        self = PaletteRecents(commands: [command] + commands, folders: folders)
    }

    /// The folder goes to the front (`/a/` and `/a` are one folder). A folder in a Trash is not remembered.
    public mutating func note(folder: String) {
        guard !PinnedFolders.isInTrash(folder) else { return }
        self = PaletteRecents(commands: commands, folders: [folder] + folders)
    }

    /// Folders that were renamed or moved in the app follow; two that become the same one merge.
    public mutating func follow(_ moves: [PathMove]) {
        self = PaletteRecents(
            commands: commands,
            folders: folders.map { PathRebase.rebase(PathUtil.url($0), moves).path }.filter { !PinnedFolders.isInTrash($0) })
    }

    /// Forget these (deleted, trashed, on a disk that is gone).
    public mutating func forget(_ gone: Set<String>) {
        guard !gone.isEmpty else { return }
        let keys = Set(gone.map(PinnedFolders.key))
        folders = folders.filter { !keys.contains(PinnedFolders.key($0)) }
    }

    private static func unique(_ list: [String], limit: Int, key: (String) -> String) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in list where seen.insert(key(item)).inserted {
            out.append(item)
            if out.count == limit { break }
        }
        return out
    }
}
