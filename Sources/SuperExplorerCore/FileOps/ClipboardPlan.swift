import Foundation

/// The items ⌘X marked as cut. They stay where they are (on the pasteboard like a copy, so Finder can paste them too) until ⌘V
/// moves them; the mark is only trusted while the pasteboard is still the one ⌘X wrote (`changeCount`).
public struct CutMark: Sendable, Equatable {
    public var urls: [URL]
    /// `NSPasteboard.changeCount` right after ⌘X wrote the items.
    public var changeCount: Int

    public init(urls: [URL], changeCount: Int) {
        self.urls = urls.map(\.fileNormalized)
        self.changeCount = changeCount
    }
}

/// Decisions of the clipboard that need no pasteboard: what ⌘V does with what it finds.
public enum ClipboardPlan {
    /// ⌘V moves when the items on the pasteboard are exactly the ones ⌘X cut and nobody wrote to the pasteboard since (a ⌘C in
    /// Finder, a Safari copy …); anything else is a copy. (⌥⌘V is `.move` whatever was cut.)
    public static func pasteMode(cut: CutMark?, pasteboardChangeCount: Int, pasted: [URL]) -> PasteMode {
        guard let cut, cut.changeCount == pasteboardChangeCount else { return .copy }
        return Set(cut.urls) == Set(pasted.map(\.fileNormalized)) ? .move : .copy
    }

    /// After a move the items have a new home, so the URLs on the pasteboard point at nothing: the pasteboard is emptied (as Windows
    /// and Hap do) — unless something else has written to it since the paste read it.
    public static func shouldClearPasteboardAfterMove(readAtChangeCount: Int, now: Int) -> Bool {
        readAtChangeCount == now
    }
}

/// The wording of the menus, Finder's: "Copy “a.txt”" / "Copy 3 Items", "Paste Item" / "Paste 3 Items".
public enum FileMenuTitles {
    public static func copy(_ names: [String]) -> String { names.count == 1 ? "Copy “\(names[0])”" : "Copy \(names.count) Items" }
    public static func cut(_ names: [String]) -> String { names.count == 1 ? "Cut “\(names[0])”" : "Cut \(names.count) Items" }
    public static func paste(count: Int) -> String { count <= 1 ? "Paste Item" : "Paste \(count) Items" }
    public static func moveHere(count: Int) -> String { count <= 1 ? "Move Item Here" : "Move \(count) Items Here" }
    public static let duplicate = "Duplicate"
    public static let rename = "Rename"
    /// With several items selected: it opens "Rename N Items".
    public static let renameMany = "Rename…"
    public static let moveToTrash = "Move to Trash"
    public static let newFolder = "New Folder"
    public static let newTextFile = "New Text File"
    public static let newMarkdownFile = "New Markdown File"
}

/// When a click on a name starts a rename, Finder's way: the item was the ONLY one selected before the click, it is a plain
/// single click (no ⇧ ⌘ ⌥ ⌃), and no second click follows within the double-click interval (then it is an open). The files were what
/// the user was in: a click that comes back to them — from the terminal beside them, the search field, another window — only means "here".
public enum RenameArming {
    public static func shouldArm(selectedBeforeClick: [URL], clicked: URL, clickCount: Int, hasModifiers: Bool, filesHadTheKeyboard: Bool) -> Bool {
        filesHadTheKeyboard && !hasModifiers && clickCount == 1 && selectedBeforeClick.count == 1
            && selectedBeforeClick[0].fileNormalized == clicked.fileNormalized
    }
}
