import Foundation
import Testing

@testable import SuperExplorerCore

/// K1 · the command palette's pure rules (Hap's E17.1 unit tests, as behaviour).
@Suite("K1 · Palette fuzzy matching")
struct PaletteFuzzyTests {
    /// The letters of `text` a match highlights, as one string.
    private func marked(_ query: String, _ text: String) -> String? {
        let characters = Array(text)
        return FuzzyMatch.match(query, in: text).map { String($0.indices.map { characters[$0] }) }
    }

    private func score(_ query: String, _ text: String) -> Int { FuzzyMatch.word(query, in: text)?.score ?? Int.min }

    @Test func matchesASubsequenceIgnoringCaseAndAccents() {
        #expect(FuzzyMatch.word("nf", in: "New Folder") != nil)
        #expect(FuzzyMatch.word("NEWF", in: "new folder") != nil)
        #expect(FuzzyMatch.word("ubers", in: "Übersicht") != nil)
        #expect(FuzzyMatch.word("cafe", in: "Café") != nil)
        #expect(FuzzyMatch.word("fn", in: "New Folder") == nil)  // letters come in order
        #expect(FuzzyMatch.word("xyz", in: "New Folder") == nil)
        #expect(FuzzyMatch.word("toolong", in: "tool") == nil)
    }

    @Test func lettersWithoutAnAccentOfTheirOwnAndDecomposedNames() {
        #expect(FuzzyMatch.word("orsted", in: "Ørsted") != nil)
        #expect(FuzzyMatch.word("lodz", in: "Łódź") != nil)
        #expect(FuzzyMatch.word("strasse", in: "Straße") != nil)
        let composed = "Résumé.pdf", decomposed = composed.decomposedStringWithCanonicalMapping
        #expect(marked("resume", composed) == "Résumé")
        #expect(marked("resume", decomposed) == "Résumé")
        #expect(score("resume", composed) == score("resume", decomposed))
        #expect(FuzzyMatch.word("resume", in: composed)?.indices == [0, 1, 2, 3, 4, 5])
    }

    @Test func ranksAPrefixThenWordStartsThenScatteredLetters() {
        #expect(score("doc", "Documents") > score("doc", "Old Docs"))
        #expect(score("doc", "Old Docs") > score("doc", "Abdominal cost"))
        #expect(score("nf", "New Folder") > score("nf", "Info Panel"))
        #expect(score("fol", "Folder") > score("fol", "Fxoxlxder"))
    }

    @Test func highlightsTheLettersThatEarnedTheScore() {
        #expect(marked("nf", "New Folder") == "NF")
        #expect(marked("sp", "Split Right") == "Sp")
        #expect(marked("hid", "Show Hidden Files") == "Hid")
    }

    @Test func everyWordOfAQueryMustMatchInAnyOrder() {
        #expect(FuzzyMatch.match("new fol", in: "New Folder") != nil)
        #expect(FuzzyMatch.match("fol new", in: "New Folder") != nil)
        #expect(FuzzyMatch.match("new xyz", in: "New Folder") == nil)
        #expect(marked("new fol", "New Folder") == "NewFol")
        #expect(FuzzyMatch.match("  ", in: "anything") == FuzzyMatch.Result(score: 0, indices: []))
    }
}

@Suite("K1 · Palette sections")
struct PaletteSectionTests {
    private static let commands = [
        PaletteCommand(id: "tab.new", title: "New Tab", menu: "File", shortcut: "⌘T"),
        PaletteCommand(id: "file.new-folder", title: "New Folder", menu: "File", shortcut: "⇧⌘N"),
        PaletteCommand(id: "go.documents", title: "Documents", menu: "Go", shortcut: "⇧⌘O"),
        PaletteCommand(id: "view.as-icons", title: "View as Icons", menu: "View"),
        PaletteCommand(id: "preview.toggle", title: "Show Preview", menu: "View", shortcut: "⇧⌘P"),
    ]
    private static let folders = [
        PaletteFolder(path: "/u/Documents", name: "Documents", display: "/u/Documents", isFavorite: true),
        PaletteFolder(path: "/u/Downloads", name: "Downloads", display: "/u/Downloads", isFavorite: true),
        PaletteFolder(path: "/u/Projects/hap", name: "hap", display: "/u/Projects/hap", isFavorite: false),
    ]
    private static let tabs = [
        PaletteTab(id: "t1", title: "Documents", display: "/p/Documents", isCurrent: true),
        PaletteTab(id: "t2", title: "hap", display: "/p/hap", isCurrent: false),
    ]

    private func sections(
        _ query: String, commands: [PaletteCommand] = Self.commands, folders: [PaletteFolder] = Self.folders,
        tabs: [PaletteTab] = Self.tabs, recentCommands: [String] = [], recentFolders: [String] = []
    ) -> [PaletteSection] {
        PaletteModel.sections(
            .init(
                query: query, commands: commands, folders: folders, tabs: tabs, recentCommands: recentCommands,
                recentFolders: recentFolders, currentPath: "/u/Documents"))
    }

    private func ids(_ sections: [PaletteSection], _ kind: PaletteSectionKind) -> [String] {
        sections.first { $0.kind == kind }?.rows.map(\.id) ?? []
    }

    @Test func commandsThenFoldersThenTabs() {
        let found = sections("doc")
        #expect(found.map(\.kind) == [.commands, .folders, .tabs])
        #expect(ids(found, .commands) == ["go.documents"])
        #expect(ids(found, .folders) == ["/u/Documents"])
        #expect(ids(found, .tabs) == ["t1"])
        #expect(PaletteModel.rows(found).map(\.kind) == [.command, .folder, .tab])
    }

    @Test func aSectionWithoutAMatchIsLeftOut() {
        #expect(sections("icons").map(\.kind) == [.commands])
    }

    @Test func rowsCarryTheMatchedLettersAndTheShortcut() {
        let row = sections("nf")[0].rows[0]
        #expect(row.id == "file.new-folder")
        #expect(row.titleMarks == [0, 4])
        #expect(row.shortcut == "⇧⌘N")
    }

    @Test func aWordMayNameTheMenuOrThePathButOnlyFromTheStartOfAWord() {
        let found = sections("go docum")
        #expect(ids(found, .commands) == ["go.documents"])
        #expect(found[0].rows[0].hintMarks == [0, 1])
        #expect(ids(sections("projects"), .folders) == ["/u/Projects/hap"])
        let zoom = [PaletteCommand(id: "w.zoom", title: "Zoom", menu: "Window")]
        #expect(sections("do", commands: zoom, folders: [], tabs: []).isEmpty)
        #expect(ids(sections("wind", commands: zoom, folders: [], tabs: []), .commands) == ["w.zoom"])
        #expect(ids(sections("rojec"), .folders).isEmpty)
        #expect(ids(sections("proj"), .folders) == ["/u/Projects/hap"])
    }

    @Test func nothingTypedShowsTheRecentlyUsed() {
        let found = sections(
            "", recentCommands: ["view.as-icons", "tab.new", "gone.command"],
            recentFolders: ["/u/Documents", "/u/Projects/hap", "/u/Downloads"])
        #expect(found.map(\.kind) == [.recentCommands, .recentFolders])
        #expect(ids(found, .recentCommands) == ["view.as-icons", "tab.new"])
        #expect(ids(found, .recentFolders) == ["/u/Projects/hap", "/u/Downloads"])  // the folder you are in is left out
        #expect(sections("").isEmpty)
    }

    @Test func theRecentlyUsedGetALiftButNeverBeatAClearlyBetterMatch() {
        let two = [PaletteCommand(id: "a.file", title: "New File", menu: "File"), PaletteCommand(id: "b.folder", title: "New Folder", menu: "File")]
        #expect(ids(sections("new f", commands: two), .commands) == ["a.file", "b.folder"])
        #expect(ids(sections("new f", commands: two, recentCommands: ["b.folder"]), .commands) == ["b.folder", "a.file"])
        let other = [PaletteCommand(id: "x.rename", title: "Rename", menu: "File"), PaletteCommand(id: "x.tab", title: "New Tab", menu: "File")]
        #expect(ids(sections("new", commands: other, recentCommands: ["x.rename"]), .commands).first == "x.tab")
    }

    @Test func tagsSayWhatARowIs() {
        let found = sections(
            "h",
            folders: [
                PaletteFolder(path: "/u/Home", name: "Home", display: "/u/Home", isFavorite: true),
                PaletteFolder(path: "/u/hap", name: "hap", display: "/u/hap", isFavorite: false),
            ])
        #expect(Set(found.first { $0.kind == .folders }?.rows.map(\.tag) ?? []) == [.favorite, .recent])
        #expect(sections("documents").first { $0.kind == .tabs }?.rows.first?.tag == .current)
    }

    @Test func longSectionsAreCappedAndStayFast() {
        let many = (0..<300).map { PaletteCommand(id: "c.\($0)", title: "Some Command Number \($0)", menu: "File") }
        let folders = (0..<500).map {
            PaletteFolder(path: "/u/Projects/client-\($0)/design", name: "design \($0)", display: "/u/Projects/client-\($0)/design", isFavorite: false)
        }
        #expect(sections("com", commands: many)[0].rows.count == PaletteModel.Limit.commands)
        let start = ContinuousClock.now
        for query in ["d", "de", "des", "desi", "sc num"] {
            _ = sections(query, commands: many, folders: folders)
        }
        #expect(ContinuousClock.now - start < .seconds(2))
    }

    @Test func foldersAreFavoritesThenRecentsEachOnce() {
        let list = PaletteModel.folders(
            favorites: [("/Users/me/Documents", "Papers"), ("/Users/me/Projects", "Projects")],
            recent: ["/Users/me/Downloads", "/Users/me/Documents/", "/"], home: "/Users/me")
        #expect(list.map(\.name) == ["Papers", "Projects", "Downloads", "Macintosh HD"])
        #expect(list.map(\.isFavorite) == [true, true, false, false])
        #expect(list.map(\.display) == ["~/Documents", "~/Projects", "~/Downloads", "/"])
        #expect(PaletteModel.displayPath("/Users/me", home: "/Users/me") == "~")
        #expect(PaletteModel.displayPath("/Users/meow", home: "/Users/me") == "/Users/meow")
    }
}

@Suite("K1 · Palette recents and shortcuts")
struct PaletteRecentsTests {
    @Test func whatWasUsedGoesToTheFrontOnce() {
        var recents = PaletteRecents(commands: ["b", "a"])
        recents.note(command: "a")
        #expect(recents.commands == ["a", "b"])
        for index in 0..<30 { recents.note(folder: "/f\(index)") }
        #expect(recents.folders.count == PaletteRecents.folderLimit)
        #expect(recents.folders.first == "/f29")
    }

    @Test func oneFolderWrittenTwoWaysIsOneAndTheTrashIsNotAPlace() {
        var recents = PaletteRecents(folders: ["/a/b", "/c"])
        recents.note(folder: "/a/b/")
        #expect(recents.folders == ["/a/b/", "/c"])
        recents.note(folder: "/Users/me/.Trash/old")
        #expect(recents.folders == ["/a/b/", "/c"])
    }

    @Test func aDamagedFileLosesNothingElse() throws {
        let file = Data(#"{"commands": 3, "folders": ["/x", "relative", "/x/", "/y"]}"#.utf8)
        let recents = try JSONDecoder().decode(PaletteRecents.self, from: file)
        #expect(recents.commands.isEmpty)
        #expect(recents.folders == ["/x", "/y"])
    }

    @Test func foldersFollowRenamesAndGoneOnesAreForgotten() {
        var recents = PaletteRecents(folders: ["/a/old/sub", "/b", "/a/new"])
        recents.follow([PathMove(from: URL(fileURLWithPath: "/a/old"), to: URL(fileURLWithPath: "/a/new"))])
        #expect(recents.folders == ["/a/new/sub", "/b", "/a/new"])
        recents.forget(["/b/"])
        #expect(recents.folders == ["/a/new/sub", "/a/new"])
    }

    @Test func shortcutsReadAsInMenus() {
        func glyphs(_ key: String, _ modifiers: String) -> String {
            ShortcutGlyphs.text(
                key: key, control: modifiers.contains("c"), option: modifiers.contains("o"), shift: modifiers.contains("s"),
                command: modifiers.contains("m"))
        }
        #expect(glyphs("n", "sm") == "⇧⌘N")
        #expect(glyphs("t", "cm") == "⌃⌘T")
        #expect(glyphs("l", "om") == "⌥⌘L")
        #expect(glyphs("\u{8}", "m") == "⌘⌫")
        #expect(glyphs("\u{F700}", "m") == "⌘↑")
        #expect(glyphs("\t", "cs") == "⌃⇧⇥")
        #expect(glyphs("\r", "") == "↩")
        #expect(glyphs("Z", "m") == "⇧⌘Z")
        #expect(glyphs("]", "sm") == "⇧⌘]")
        #expect(glyphs("", "m") == "")
    }
}
