import Foundation

// What the command palette (⌘K, Hap's E17.1) lists and in which order — pure functions of the query, the commands that can run
// right now, the folders and the open tabs. The app's `Features/Palette` turns the live app into these values.

/// A command that can run right now.
public struct PaletteCommand: Equatable, Sendable {
    public var id: String
    public var title: String
    /// The menu it lives in ("File", "View ▸ Split"): shown beside it, and a word of the query may match it.
    public var menu: String
    /// Its shortcut as menus write it ("⇧⌘N"), "" for none.
    public var shortcut: String
    /// The menu line carries a checkmark right now.
    public var isChecked: Bool

    public init(id: String, title: String, menu: String, shortcut: String = "", isChecked: Bool = false) {
        self.id = id
        self.title = title
        self.menu = menu
        self.shortcut = shortcut
        self.isChecked = isChecked
    }
}

/// A folder to go to: a Favorite or a recently visited one.
public struct PaletteFolder: Equatable, Sendable {
    public var path: String
    public var name: String
    /// The path as shown ("~/Documents").
    public var display: String
    public var isFavorite: Bool

    public init(path: String, name: String, display: String, isFavorite: Bool) {
        self.path = path
        self.name = name
        self.display = display
        self.isFavorite = isFavorite
    }
}

/// An open window tab.
public struct PaletteTab: Equatable, Sendable {
    public var id: String
    public var title: String
    public var display: String
    public var isCurrent: Bool

    public init(id: String, title: String, display: String, isCurrent: Bool) {
        self.id = id
        self.title = title
        self.display = display
        self.isCurrent = isCurrent
    }
}

public enum PaletteRowKind: String, Sendable { case command, folder, tab }

/// The small word at the right of a row that has no shortcut.
public enum PaletteTag: String, Sendable { case none, favorite, recent, current, tab }

public struct PaletteRow: Equatable, Sendable {
    public var kind: PaletteRowKind
    /// The command's id, the folder's path or the tab's id.
    public var id: String
    public var title: String
    /// Matched letters of `title`, as `Character` offsets.
    public var titleMarks: [Int]
    public var hint: String
    public var hintMarks: [Int]
    public var shortcut: String
    public var tag: PaletteTag
    public var isChecked: Bool

    public init(
        kind: PaletteRowKind, id: String, title: String, titleMarks: [Int] = [], hint: String = "", hintMarks: [Int] = [],
        shortcut: String = "", tag: PaletteTag = .none, isChecked: Bool = false
    ) {
        self.kind = kind
        self.id = id
        self.title = title
        self.titleMarks = titleMarks
        self.hint = hint
        self.hintMarks = hintMarks
        self.shortcut = shortcut
        self.tag = tag
        self.isChecked = isChecked
    }
}

public enum PaletteSectionKind: String, Sendable { case recentCommands, recentFolders, commands, folders, tabs }

public struct PaletteSection: Equatable, Sendable {
    public var kind: PaletteSectionKind
    public var rows: [PaletteRow]

    public init(kind: PaletteSectionKind, rows: [PaletteRow]) {
        self.kind = kind
        self.rows = rows
    }
}

public enum PaletteModel {
    /// Rows shown per section.
    public enum Limit {
        public static let commands = 8
        public static let folders = 6
        public static let tabs = 5
        public static let recentCommands = 5
        public static let recentFolders = 8
    }

    /// A word that matches the second field (menu name, path) counts for half of one in the title.
    private static let secondaryWeight = 2
    /// The most recently used get up to this many points on top of how well they match.
    private static let recencyBonus = 6

    public struct Input: Sendable {
        public var query: String
        public var commands: [PaletteCommand]
        public var folders: [PaletteFolder]
        public var tabs: [PaletteTab]
        /// Commands last run from the palette, most recent first.
        public var recentCommands: [String]
        /// Folders last visited, most recent first.
        public var recentFolders: [String]
        /// The active pane's folder (left out of the empty query's "Recent folders": it is where you are).
        public var currentPath: String

        public init(
            query: String, commands: [PaletteCommand] = [], folders: [PaletteFolder] = [], tabs: [PaletteTab] = [],
            recentCommands: [String] = [], recentFolders: [String] = [], currentPath: String = ""
        ) {
            self.query = query
            self.commands = commands
            self.folders = folders
            self.tabs = tabs
            self.recentCommands = recentCommands
            self.recentFolders = recentFolders
            self.currentPath = currentPath
        }
    }

    /// The sections for `input`. Without a query: the commands last run from the palette, then the folders last visited. With one:
    /// every command, folder and tab that matches, best first (the recently used get a small lift), limited per section.
    public static func sections(_ input: Input) -> [PaletteSection] {
        FuzzyMatch.words(input.query).isEmpty ? recent(input) : found(input)
    }

    public static func rows(_ sections: [PaletteSection]) -> [PaletteRow] { sections.flatMap(\.rows) }

    private static func recent(_ input: Input) -> [PaletteSection] {
        var sections: [PaletteSection] = []
        let byID = Dictionary(input.commands.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let commands = input.recentCommands.compactMap { byID[$0] }.prefix(Limit.recentCommands)
        if !commands.isEmpty {
            sections.append(PaletteSection(kind: .recentCommands, rows: commands.map { row(command: $0) }))
        }
        let byPath = Dictionary(input.folders.map { (PinnedFolders.key($0.path), $0) }, uniquingKeysWith: { first, _ in first })
        let here = PinnedFolders.key(input.currentPath)
        let folders = input.recentFolders.map { PinnedFolders.key($0) }.filter { $0 != here }.compactMap { byPath[$0] }
            .prefix(Limit.recentFolders)
        if !folders.isEmpty {
            sections.append(PaletteSection(kind: .recentFolders, rows: folders.map { row(folder: $0) }))
        }
        return sections
    }

    private static func found(_ input: Input) -> [PaletteSection] {
        let words = FuzzyMatch.words(input.query).map { Array(NameFolding.fold($0)) }
        var sections: [PaletteSection] = []

        let commandRank = rank(input.recentCommands)
        let commands = best(
            input.commands, words: words, limit: Limit.commands, title: \.title, hint: \.menu,
            recency: { commandRank[$0.id] })
        if !commands.isEmpty {
            sections.append(PaletteSection(kind: .commands, rows: commands.map { row(command: $0.item, $0.titleMarks, $0.hintMarks) }))
        }

        let folderRank = rank(input.recentFolders.map { PinnedFolders.key($0) })
        let folders = best(
            input.folders, words: words, limit: Limit.folders, title: \.name, hint: \.display,
            recency: { folderRank[PinnedFolders.key($0.path)] })
        if !folders.isEmpty {
            sections.append(PaletteSection(kind: .folders, rows: folders.map { row(folder: $0.item, $0.titleMarks, $0.hintMarks) }))
        }

        let tabs = best(input.tabs, words: words, limit: Limit.tabs, title: \.title, hint: \.display, recency: { _ in nil })
        if !tabs.isEmpty {
            sections.append(PaletteSection(kind: .tabs, rows: tabs.map { row(tab: $0.item, $0.titleMarks, $0.hintMarks) }))
        }
        return sections
    }

    private static func rank(_ list: [String]) -> [String: Int] {
        Dictionary(list.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
    }

    private struct Scored<Item> {
        var item: Item
        var score: Int
        var titleMarks: [Int]
        var hintMarks: [Int]
        var order: Int
    }

    /// Every word of the query must be in the title or the hint. The hint only answers to the start of one of its words, read on
    /// without gaps ("go" → the Go menu, "proj" → …/Projects): letters scattered through a menu name or a long path would match
    /// nearly anything.
    private static func best<Item>(
        _ items: [Item], words: [[Character]], limit: Int, title: (Item) -> String, hint: (Item) -> String,
        recency: (Item) -> Int?
    ) -> [Scored<Item>] {
        var out: [Scored<Item>] = []
        items: for (order, item) in items.enumerated() {
            let titleText = FuzzyMatch.Candidate(title(item))
            let hintString = hint(item)
            let hintText = FuzzyMatch.Candidate(hintString)
            let hintCharacters = Array(hintString)
            var score = 0
            var titleMarks = Set<Int>()
            var hintMarks = Set<Int>()
            for word in words {
                let inTitle = titleText.match(word)
                let inHint = hintText.match(word).flatMap { startsAWord($0.indices, in: hintCharacters) ? $0 : nil }
                switch (inTitle, inHint) {
                case (nil, nil): continue items
                case (let a?, let b) where a.score >= (b.map { $0.score / secondaryWeight } ?? Int.min):
                    score += a.score
                    titleMarks.formUnion(a.indices)
                case (_, let b?):
                    score += b.score / secondaryWeight
                    hintMarks.formUnion(b.indices)
                case (let a?, nil):
                    score += a.score
                    titleMarks.formUnion(a.indices)
                }
            }
            score += recency(item).map { max(0, recencyBonus - $0) } ?? 0
            out.append(Scored(item: item, score: score, titleMarks: titleMarks.sorted(), hintMarks: hintMarks.sorted(), order: order))
        }
        out.sort { $0.score != $1.score ? $0.score > $1.score : $0.order < $1.order }
        return Array(out.prefix(limit))
    }

    private static func startsAWord(_ indices: [Int], in text: [Character]) -> Bool {
        guard let first = indices.first, FuzzyMatch.isWordStart(text, at: first) else { return false }
        return indices.enumerated().allSatisfy { $0.element == first + $0.offset }
    }

    private static func row(command: PaletteCommand, _ titleMarks: [Int] = [], _ hintMarks: [Int] = []) -> PaletteRow {
        PaletteRow(
            kind: .command, id: command.id, title: command.title, titleMarks: titleMarks, hint: command.menu, hintMarks: hintMarks,
            shortcut: command.shortcut, isChecked: command.isChecked)
    }

    private static func row(folder: PaletteFolder, _ titleMarks: [Int] = [], _ hintMarks: [Int] = []) -> PaletteRow {
        PaletteRow(
            kind: .folder, id: folder.path, title: folder.name, titleMarks: titleMarks, hint: folder.display, hintMarks: hintMarks,
            tag: folder.isFavorite ? .favorite : .recent)
    }

    private static func row(tab: PaletteTab, _ titleMarks: [Int] = [], _ hintMarks: [Int] = []) -> PaletteRow {
        PaletteRow(
            kind: .tab, id: tab.id, title: tab.title, titleMarks: titleMarks, hint: tab.display, hintMarks: hintMarks,
            tag: tab.isCurrent ? .current : .tab)
    }

    // MARK: sources

    /// "/Users/me/Documents" as "~/Documents".
    public static func displayPath(_ path: String, home: String) -> String {
        if !home.isEmpty, path == home { return "~" }
        if !home.isEmpty, home != "/", path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// Favorites first (under their own names), then the recently visited folders; a folder that is both is listed once, as a
    /// Favorite.
    public static func folders(favorites: [(path: String, name: String)], recent: [String], home: String) -> [PaletteFolder] {
        var seen = Set<String>()
        var out: [PaletteFolder] = []
        for favorite in favorites where seen.insert(PinnedFolders.key(favorite.path)).inserted {
            out.append(
                PaletteFolder(path: favorite.path, name: favorite.name, display: displayPath(favorite.path, home: home), isFavorite: true))
        }
        for path in recent where seen.insert(PinnedFolders.key(path)).inserted {
            out.append(
                PaletteFolder(
                    path: path, name: PathUtil.folderTitle(PathUtil.url(path)), display: displayPath(path, home: home), isFavorite: false))
        }
        return out
    }
}
