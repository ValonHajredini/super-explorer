import Foundation

/// The line above the icon grid: "4 folders · 5 files" (GridView artboard; Hap's `summaryText`). Counted over the entries the
/// grid shows, so hidden files and folders that sit in a group are not counted.
public enum GridSummary {
    /// What the folder holds: one pass over its entries, made when they change and not each time a file is selected (X28).
    public struct Counts: Equatable, Sendable {
        public private(set) var folders = 0
        public private(set) var files = 0
        public private(set) var apps = 0

        public init(_ entries: [FileEntry]) {
            for entry in entries {
                if entry.isDirectory { folders += 1 } else if Packages.isApplication(name: entry.name, isPackage: entry.isPackage) { apps += 1 }
            }
            files = entries.count - folders
        }
    }

    public static func text(entries: [FileEntry], groups: Int = 0) -> String { text(Counts(entries), groups: groups) }

    /// - Parameter groups: how many groups the folder shows (G1): "3 groups · 4 folders · 5 files". 0 = no prefix.
    public static func text(_ counts: Counts, groups: Int = 0) -> String {
        let (folders, files, apps) = (counts.folders, counts.files, counts.apps)
        // files that are all apps (/Applications) are called that — "53 apps", "2 folders · 53 apps"; any other package is a file
        let onlyApps = apps > 0 && apps == files
        let fileText = onlyApps ? appCount(apps) : fileCount(files)
        let counts = onlyApps && folders == 0 ? fileText : "\(folderCount(folders)) · \(fileText)"
        return groups > 0 ? "\(groupCount(groups)) · \(counts)" : counts
    }

    static func folderCount(_ n: Int) -> String { n == 1 ? String(localized: "1 folder") : String(localized: "\(n) folders") }
    static func fileCount(_ n: Int) -> String { n == 1 ? String(localized: "1 file") : String(localized: "\(n) files") }
    static func appCount(_ n: Int) -> String { n == 1 ? String(localized: "1 app") : String(localized: "\(n) apps") }
    static func groupCount(_ n: Int) -> String { n == 1 ? String(localized: "1 group") : String(localized: "\(n) groups") }
}

/// The sort pull-down in the grid's header: its title ("Sort: Kind, then name") and what it offers.
public enum GridSort {
    /// The keys in the order the menu lists them (Finder's Sort By order, the dates together).
    public static let keys: [SortKey] = [.name, .kind, .dateModified, .dateCreated, .dateLastOpened, .dateAdded, .size]

    /// A key as a menu item.
    public static func label(_ key: SortKey) -> String {
        switch key {
        case .name: String(localized: "Name")
        case .kind: String(localized: "Kind")
        case .dateModified: String(localized: "Date Modified")
        case .dateCreated: String(localized: "Date Created")
        case .dateLastOpened: String(localized: "Date Last Opened")
        case .dateAdded: String(localized: "Date Added")
        case .size: String(localized: "Size")
        }
    }

    /// The pull-down's title: what the grid is sorted by right now. Kind says its tie-break, as on the artboard.
    public static func title(for sort: SortSpec) -> String {
        let what = sort.key == .kind ? String(localized: "Kind, then name") : label(sort.key)
        return sort.ascending ? String(localized: "Sort: \(what)") : String(localized: "Sort: \(what) (descending)")
    }
}

/// The small kind badge on a file tile ("PDF", "MD", "XLSX", "SH" on the GridView artboard).
public enum KindBadge {
    /// The colour family of a badge; the app maps it to a system colour.
    public enum Tone: String, Sendable, CaseIterable { case red, green, gray, blue, purple, teal }

    static let pictures: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "ico", "svg", "avif", "psd", "raw", "dng",
        "mp4", "m4v", "mov", "mkv", "avi", "webm",
    ]
    static let sheets: Set<String> = ["xls", "xlsx", "csv", "tsv", "numbers"]
    static let archives: Set<String> = ["zip", "tar", "gz", "tgz", "rar", "7z", "dmg", "iso", "pkg"]
    static let audio: Set<String> = ["mp3", "m4a", "wav", "aac", "flac", "ogg", "opus", "aif", "aiff", "aifc", "caf"]
    static let text: Set<String> = ["md", "markdown", "txt", "rtf", "log"]
    static let code: Set<String> = [
        "ts", "tsx", "js", "jsx", "mjs", "cjs", "json", "html", "htm", "css", "scss", "xml", "yml", "yaml", "toml", "sql", "py", "rb",
        "go", "rs", "swift", "java", "kt", "c", "h", "m", "cpp", "sh", "zsh", "bash", "doc", "docx", "pages", "ppt", "pptx", "key",
    ]

    /// What the badge says: the extension in capitals, at most four letters. `nil` = no badge: a folder, a package (its icon is
    /// its picture), a name without an extension, and photos / videos — their tile IS the picture (the artboard's `desk-setup.jpg`).
    public static func label(for entry: FileEntry) -> String? {
        if entry.isDirectory || entry.isPackage { return nil }
        let ext = entry.ext
        if ext.isEmpty || pictures.contains(ext) { return nil }
        return String(ext.uppercased().prefix(4))
    }

    /// The badge's colour family (Hap's kind colours: PDF red, sheets green, code and office documents blue, archives purple…).
    public static func tone(forExtension ext: String) -> Tone {
        let e = ext.lowercased()
        if e == "pdf" { return .red }
        if sheets.contains(e) { return .green }
        if code.contains(e) { return .blue }
        if archives.contains(e) { return .purple }
        if audio.contains(e) { return .teal }
        return .gray
    }
}
