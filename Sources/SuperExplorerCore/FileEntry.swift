import Foundation

/// One directory entry as a listing reports it. A plain value: views, sorting and status text work on these,
/// never on `URL`s + a second `stat`.
public struct FileEntry: Sendable, Hashable, Identifiable {
    public var id: URL { url }

    public let url: URL
    public let name: String
    /// A real folder you can enter. Packages (`Foo.app`) are NOT folders — they open like files (Q2.1).
    public let isDirectory: Bool
    /// A directory with a package extension (see `Packages`): listed, opened and sorted as a file.
    public let isPackage: Bool
    public let isSymlink: Bool
    public let isHidden: Bool
    /// Bytes for a file; `nil` for a folder / package (the list shows the folder placeholder).
    public let size: Int64?
    public let modified: Date?
    public let created: Date?
    /// What the Kind column says ("Folder", "PDF document"…).
    public let kind: String
    /// UTI of the entry (`public.folder`, `com.adobe.pdf`…), when the system knows it.
    public let contentTypeIdentifier: String?

    public init(
        url: URL, name: String? = nil, isDirectory: Bool, isPackage: Bool = false, isSymlink: Bool = false,
        isHidden: Bool = false, size: Int64? = nil, modified: Date? = nil, created: Date? = nil,
        kind: String? = nil, contentTypeIdentifier: String? = nil
    ) {
        self.url = url
        let resolvedName = name ?? url.lastPathComponent
        self.name = resolvedName
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isSymlink = isSymlink
        self.isHidden = isHidden
        self.size = size
        self.modified = modified
        self.created = created
        self.kind = kind ?? Kinds.kind(forName: resolvedName, isDirectory: isDirectory, isPackage: isPackage)
        self.contentTypeIdentifier = contentTypeIdentifier
    }

    /// Lowercase extension without the dot (`""` for dotfiles and names without one).
    public var ext: String { Kinds.ext(of: name) }

    /// `isDirectory || isPackage`: "is this a directory on disk?" (a size that needs a walk…).
    public var isDirectoryOnDisk: Bool { isDirectory || isPackage }
}
