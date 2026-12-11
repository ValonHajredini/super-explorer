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
    /// A Finder alias (a file carrying a bookmark). A symbolic link is `isSymlink`; to the user both are an "Alias" (`isLink`).
    public let isAlias: Bool
    public let isHidden: Bool
    /// Bytes for a file; `nil` for a folder / package (the list shows the folder placeholder).
    public let size: Int64?
    public let modified: Date?
    public let created: Date?
    /// Date Last Opened (the file's access time — what a URL can say; Finder asks Spotlight, which a listing cannot).
    public let lastOpened: Date?
    /// Date Added (when the item arrived in this folder).
    public let dateAdded: Date?
    /// What the Kind column says ("Folder", "PDF document"…).
    public let kind: String
    /// UTI of the entry (`public.folder`, `com.adobe.pdf`…), when the system knows it.
    public let contentTypeIdentifier: String?

    public init(
        url: URL, name: String? = nil, isDirectory: Bool, isPackage: Bool = false, isSymlink: Bool = false,
        isHidden: Bool = false, size: Int64? = nil, modified: Date? = nil, created: Date? = nil,
        lastOpened: Date? = nil, dateAdded: Date? = nil, kind: String? = nil, contentTypeIdentifier: String? = nil,
        isAlias: Bool = false
    ) {
        self.url = url
        let resolvedName = name ?? url.lastPathComponent
        self.name = resolvedName
        self.isDirectory = isDirectory
        self.isPackage = isPackage
        self.isSymlink = isSymlink
        self.isAlias = isAlias
        self.isHidden = isHidden
        self.size = size
        self.modified = modified
        self.created = created
        self.lastOpened = lastOpened
        self.dateAdded = dateAdded
        self.kind = kind ?? Kinds.kind(forName: resolvedName, isDirectory: isDirectory, isPackage: isPackage)
        self.contentTypeIdentifier = contentTypeIdentifier
    }

    /// Lowercase extension without the dot (`""` for dotfiles and names without one).
    public var ext: String { Kinds.ext(of: name) }

    /// `isDirectory || isPackage`: "is this a directory on disk?" (a size that needs a walk…).
    public var isDirectoryOnDisk: Bool { isDirectory || isPackage }

    /// An alias or a symbolic link: it shows the arrow badge, its Kind is "Alias" and opening it opens what it points at (C1).
    public var isLink: Bool { isSymlink || isAlias }

    /// Is this entry's icon asked of the system **by its path** (a folder or package may carry a custom icon; a link's icon carries the
    /// alias arrow, which only exists per path) rather than shared per content type? A view that caches icons keys on this: every view
    /// that draws entries shows links with their badge by asking `AppServices.shared.icons.icon(for:)` — and a view with its own
    /// icon cache (the icon view's `BakedIcons`) must use this to pick path or type, or its alias files lose the arrow.
    public var hasPathIcon: Bool { isDirectory || isPackage || isLink }
}
