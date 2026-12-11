import Foundation
import Testing

@testable import SuperExplorerCore

/// A real folder tree on disk: Go to Folder is file-system logic, so it is tested against one (ported from Hap's
/// `address-resolve.test.ts` / `address-suggestions.test.ts`).
private struct Tree {
    let root: URL
    let home: URL

    init() throws {
        let base = URL(fileURLWithPath: "/private/tmp/se-pathinput-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        root = base.appendingPathComponent("root")
        home = base.appendingPathComponent("home")
        let fm = FileManager.default
        for d in ["Alpha", "Alpha/inner", "alphabet", "Beta", ".hidden", ".hush", "with space", "item2", "item10", "many", "Foo.app"] {
            try fm.createDirectory(at: root.appendingPathComponent(d), withIntermediateDirectories: true)
        }
        for i in 0..<15 { try fm.createDirectory(at: root.appendingPathComponent("many/d\(String(format: "%02d", i))"), withIntermediateDirectories: true) }
        try "# notes".write(to: root.appendingPathComponent("notes.md"), atomically: true, encoding: .utf8)
        try "not a folder".write(to: root.appendingPathComponent("Alphafile.txt"), atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(at: root.appendingPathComponent("Alink"), withDestinationURL: root.appendingPathComponent("Beta"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("Afilelink"), withDestinationURL: root.appendingPathComponent("notes.md"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("Abroken"), withDestinationURL: root.appendingPathComponent("nowhere"))
        try fm.createDirectory(at: home.appendingPathComponent("Documents"), withIntermediateDirectories: true)
        try fm.createDirectory(at: home.appendingPathComponent("Downloads"), withIntermediateDirectories: true)
        try "x".write(to: home.appendingPathComponent("todo.txt"), atomically: true, encoding: .utf8)
    }

    func path(_ rel: String) -> URL { root.appendingPathComponent(rel).fileNormalized }
    func delete() { try? FileManager.default.removeItem(at: root.deletingLastPathComponent()) }
}

@Suite("N1 · Go to Folder: cleaning what was typed")
struct PathInputCleaningTests {
    let home = PathUtil.url("/Users/v")

    @Test func stripQuotesTrimsAndDropsOnePair() {
        #expect(PathInput.stripQuotes("  /a/b  ") == "/a/b")
        #expect(PathInput.stripQuotes("\"/a/b c\"") == "/a/b c")
        #expect(PathInput.stripQuotes("'/a/b'") == "/a/b")
        #expect(PathInput.stripQuotes("\u{201C}/a/b\u{201D}") == "/a/b")
        #expect(PathInput.stripQuotes(" \" /a/b \" ") == "/a/b")
        #expect(PathInput.stripQuotes("\"unbalanced") == "\"unbalanced")
        #expect(PathInput.stripQuotes("\"") == "\"")
    }

    @Test func tildeExpandsToHomeAndANameNoUserHasIsLeftAlone() {
        #expect(PathInput.clean("~", home: home) == .path("/Users/v"))
        #expect(PathInput.clean("~/Docs/", home: home) == .path("/Users/v/Docs/"))
        #expect(PathInput.clean("~se-no-such-user-7f3a/x", home: home) == .path("~se-no-such-user-7f3a/x"))
    }

    /// `~name` is that user's home folder, as in a shell and in Finder's Go to Folder (`root` exists on every Mac).
    @Test func tildeWithAUserNameIsThatUsersHome() {
        #expect(PathInput.clean("~root", home: home) == .path("/var/root"))
        #expect(PathInput.clean("~root/Library/", home: home) == .path("/var/root/Library/"))
        #expect(PathInput.clean(" \"~root\" ", home: home) == .path("/var/root"))
    }

    @Test func fileURLsAreDecoded() {
        #expect(PathInput.clean("file:///Users/v/My%20Docs", home: home) == .path("/Users/v/My Docs"))
        #expect(PathInput.clean("file://localhost/tmp/x", home: home) == .path("/tmp/x"))
        guard case .failure = PathInput.clean("file://otherhost/tmp/x", home: home) else {
            Issue.record("a file URL on another host is no path")
            return
        }
    }

    @Test func namesFoldAcrossCaseAccentsAndUnicodeForm() {
        #expect(PathInput.fold("Résumé") == "resume")
        #expect(PathInput.fold("Résumé".decomposedStringWithCanonicalMapping) == "resume")
        #expect(PathInput.fold("Übergröße") == "ubergrosse")
        #expect(PathInput.fold("Ærø") == "aero")
        #expect(PathInput.fold(PathInput.fold("Straße")) == PathInput.fold("Straße"), "folding twice changes nothing")
    }
}

@Suite("N1 · Go to Folder: where Enter goes")
struct PathInputResolveTests {
    @Test func anAbsoluteFolderOpens() throws {
        let t = try Tree(); defer { t.delete() }
        #expect(PathInput.resolve(t.path("Alpha").path, cwd: PathUtil.url("/"), home: t.home) == .folder(t.path("Alpha")))
    }

    @Test func trailingSlashesDotsAndDoubleDotsAreNormalised() throws {
        let t = try Tree(); defer { t.delete() }
        let want = PathInput.Resolution.folder(t.path("Alpha"))
        let cwd = PathUtil.url("/")
        #expect(PathInput.resolve("\(t.root.path)/Alpha/", cwd: cwd, home: t.home) == want)
        #expect(PathInput.resolve("\(t.root.path)//Alpha///", cwd: cwd, home: t.home) == want)
        #expect(PathInput.resolve("\(t.root.path)/Beta/../Alpha/./", cwd: cwd, home: t.home) == want)
        #expect(PathInput.resolve("/", cwd: t.path("Alpha"), home: t.home) == .folder(PathUtil.url("/")))
    }

    @Test func whitespaceQuotesAndFileURLsAreAccepted() throws {
        let t = try Tree(); defer { t.delete() }
        let want = PathInput.Resolution.folder(t.path("with space"))
        let cwd = PathUtil.url("/")
        #expect(PathInput.resolve("   \(t.root.path)/with space   ", cwd: cwd, home: t.home) == want)
        #expect(PathInput.resolve("\"\(t.root.path)/with space\"", cwd: cwd, home: t.home) == want)
        #expect(PathInput.resolve("'\(t.root.path)/with space/'", cwd: cwd, home: t.home) == want)
        #expect(PathInput.resolve("file://\(t.root.path)/with%20space", cwd: cwd, home: t.home) == want)
    }

    @Test func tildeMeansTheHomeFolder() throws {
        let t = try Tree(); defer { t.delete() }
        #expect(PathInput.resolve("~", cwd: t.root, home: t.home) == .folder(t.home.fileNormalized))
        #expect(PathInput.resolve("~/", cwd: t.root, home: t.home) == .folder(t.home.fileNormalized))
        #expect(PathInput.resolve("~/Documents", cwd: t.root, home: t.home) == .folder(t.home.appendingPathComponent("Documents").fileNormalized))
        #expect(PathInput.resolve("  \"~/Downloads/\" ", cwd: t.root, home: t.home) == .folder(t.home.appendingPathComponent("Downloads").fileNormalized))
    }

    @Test func relativePathsResolveAgainstTheCurrentFolder() throws {
        let t = try Tree(); defer { t.delete() }
        #expect(PathInput.resolve("Alpha", cwd: t.root, home: t.home) == .folder(t.path("Alpha")))
        #expect(PathInput.resolve("./Alpha/inner", cwd: t.root, home: t.home) == .folder(t.path("Alpha/inner")))
        #expect(PathInput.resolve("..", cwd: t.path("Alpha"), home: t.home) == .folder(t.root.fileNormalized))
        #expect(PathInput.resolve("../Beta", cwd: t.path("Alpha"), home: t.home) == .folder(t.path("Beta")))
    }

    @Test func aFilePathOpensItsFolderAndSelectsTheFile() throws {
        let t = try Tree(); defer { t.delete() }
        #expect(PathInput.resolve(t.path("notes.md").path, cwd: PathUtil.url("/"), home: t.home) == .file(dir: t.root.fileNormalized, select: t.path("notes.md")))
        #expect(PathInput.resolve("notes.md", cwd: t.root, home: t.home) == .file(dir: t.root.fileNormalized, select: t.path("notes.md")))
        #expect(PathInput.resolve("~/todo.txt", cwd: t.root, home: t.home) == .file(dir: t.home.fileNormalized, select: t.home.appendingPathComponent("todo.txt").fileNormalized))
        #expect(PathInput.resolve(t.path("Afilelink").path, cwd: PathUtil.url("/"), home: t.home) == .file(dir: t.root.fileNormalized, select: t.path("Afilelink")), "a link to a file is a file")
    }

    @Test func aPackageIsAFileToo() throws {
        let t = try Tree(); defer { t.delete() }
        #expect(PathInput.resolve(t.path("Foo.app").path, cwd: PathUtil.url("/"), home: t.home) == .file(dir: t.root.fileNormalized, select: t.path("Foo.app")))
    }

    @Test func aLinkToAFolderIsAFolder() throws {
        let t = try Tree(); defer { t.delete() }
        #expect(PathInput.resolve(t.path("Alink").path, cwd: PathUtil.url("/"), home: t.home) == .folder(t.path("Alink")))
    }

    @Test func aMissingFolderSaysSoInPlainWords() throws {
        let t = try Tree(); defer { t.delete() }
        let bogus = t.path("does/not/exist")
        #expect(PathInput.resolve(bogus.path, cwd: PathUtil.url("/"), home: t.home) == .failure("“\(bogus.path)” doesn’t exist."))
        #expect(PathInput.resolve("nope", cwd: t.root, home: t.home) == .failure("“\(t.path("nope").path)” doesn’t exist."))
        // a path THROUGH a file is no folder either
        let through = t.path("notes.md/x")
        #expect(PathInput.resolve(through.path, cwd: PathUtil.url("/"), home: t.home) == .failure("“\(through.path)” doesn’t exist."))
        guard case .failure = PathInput.resolve(t.path("Abroken").path, cwd: PathUtil.url("/"), home: t.home) else {
            Issue.record("a dead link leads nowhere")
            return
        }
    }

    @Test func emptyInputAndBadFileURLsAreRefused() throws {
        let t = try Tree(); defer { t.delete() }
        #expect(PathInput.resolve("   ", cwd: t.root, home: t.home) == .failure("Type a path to go to."))
        #expect(PathInput.resolve("\"\"", cwd: t.root, home: t.home) == .failure("Type a path to go to."))
        guard case .failure = PathInput.resolve("file://host/x", cwd: t.root, home: t.home) else {
            Issue.record("a file URL on another host is refused")
            return
        }
    }

    @Test func aNameTypedInAnotherSpellingSelectsTheFileAsStored() throws {
        let dir = URL(fileURLWithPath: "/private/tmp/se-pathinput-nfd-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stored = "Résumé.pdf".decomposedStringWithCanonicalMapping  // how a decomposed volume or app wrote it
        try "x".write(to: dir.appendingPathComponent(stored), atomically: true, encoding: .utf8)
        try "x".write(to: dir.appendingPathComponent("ReadMe.TXT"), atomically: true, encoding: .utf8)
        let home = PathUtil.url("/nonexistent-home")

        let typed = dir.path + "/" + "Résumé.pdf".precomposedStringWithCanonicalMapping
        guard case .file(_, let select) = PathInput.resolve(typed, cwd: PathUtil.url("/"), home: home) else {
            Issue.record("the file exists in either spelling")
            return
        }
        #expect(select.lastPathComponent == stored, "the listing's own spelling, so the row gets selected")

        // APFS ignores case: the file is found, named as stored (a case-sensitive volume has no such file)
        if case .file(_, let byCase) = PathInput.resolve(dir.path + "/readme.txt", cwd: PathUtil.url("/"), home: home) {
            #expect(byCase.lastPathComponent == "ReadMe.TXT")
        }
    }
}

@Suite("N1 · Go to Folder: a folder is named as the disk spells it")
struct PathInputSpellingTests {
    /// APFS answers to `/…/alpha` for a folder stored as "Alpha": the pane must get the stored spelling, or its title reads
    /// "alpha" and Up selects a name the parent's listing does not have.
    @Test func aFolderTypedInAnotherCaseOrUnicodeFormOpensUnderItsStoredName() throws {
        let dir = URL(fileURLWithPath: "/private/tmp/se-pathinput-spell-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let stored = "Übergröße".decomposedStringWithCanonicalMapping
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Alpha/\(stored)/Inner"), withIntermediateDirectories: true)
        try "x".write(to: dir.appendingPathComponent("Alpha/\(stored)/Note.TXT"), atomically: true, encoding: .utf8)
        let home = PathUtil.url("/nonexistent-home")
        let root = PathUtil.url("/")
        // a case-sensitive volume has no folder under the other spelling: nothing to check there
        guard FileManager.default.fileExists(atPath: dir.path + "/alpha") else { return }

        let typed = dir.path + "/ALPHA/" + "übergröße".precomposedStringWithCanonicalMapping + "/inner/"
        #expect(PathInput.resolve(typed, cwd: root, home: home) == .folder(PathUtil.url(dir.path + "/Alpha/\(stored)/Inner")))
        // a file: its folder is spelled as stored too, so the selected URL is one the listing has
        let file = dir.path + "/alpha/" + "ÜBERGRÖSSE".lowercased().replacingOccurrences(of: "ss", with: "ß").precomposedStringWithCanonicalMapping + "/note.txt"
        let folder = PathUtil.url(dir.path + "/Alpha/\(stored)")
        #expect(PathInput.resolve(file, cwd: root, home: home) == .file(dir: folder, select: folder.appendingPathComponent("Note.TXT").fileNormalized))
        // relative to the current folder as well
        #expect(PathInput.resolve("alpha", cwd: dir, home: home) == .folder(PathUtil.url(dir.path + "/Alpha")))
    }

    /// Symlinks are not resolved: the pane names a folder the way the user reached it (`/tmp/x`, not `/private/tmp/x`).
    @Test func aPathThroughALinkStaysAsTyped() throws {
        let dir = URL(fileURLWithPath: "/private/tmp/se-pathinput-link-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Real/Inner"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("Link"), withDestinationURL: dir.appendingPathComponent("Real"))
        let home = PathUtil.url("/nonexistent-home")
        #expect(PathInput.resolve(dir.path + "/Link/Inner", cwd: PathUtil.url("/"), home: home) == .folder(PathUtil.url(dir.path + "/Link/Inner")))
        let viaTmp = "/tmp/" + dir.lastPathComponent + "/Real"
        #expect(PathInput.resolve(viaTmp, cwd: PathUtil.url("/"), home: home) == .folder(PathUtil.url(viaTmp)))
        #expect(PathInput.asSpelledOnDisk(PathUtil.url("/")) == PathUtil.url("/"))
    }
}

@Suite("N1 · Go to Folder: suggestions while typing")
struct PathInputSuggestionTests {
    @Test func listsSubfoldersByTheLastSegmentIgnoringCase() throws {
        let t = try Tree(); defer { t.delete() }
        let root = PathUtil.url("/")
        #expect(PathInput.suggestions(for: "\(t.root.path)/al", cwd: root, home: t.home) == [t.path("Alink"), t.path("Alpha"), t.path("alphabet")])
        #expect(PathInput.suggestions(for: "\(t.root.path)/ALP", cwd: root, home: t.home) == [t.path("Alpha"), t.path("alphabet")])
    }

    @Test func skipsFilesPackagesDeadLinksAndDotFoldersUnlessADotWasTyped() throws {
        let t = try Tree(); defer { t.delete() }
        let root = PathUtil.url("/")
        let plain = PathInput.suggestions(for: "\(t.root.path)/", cwd: root, home: t.home)
        #expect(plain.contains(t.path("Alpha")))
        for name in ["notes.md", "Alphafile.txt", "Afilelink", "Abroken", "Foo.app", ".hidden"] { #expect(!plain.contains(t.path(name)), "\(name)") }
        #expect(PathInput.suggestions(for: "\(t.root.path)/.h", cwd: root, home: t.home) == [t.path(".hidden"), t.path(".hush")])
        #expect(PathInput.suggestions(for: "\(t.root.path)/.hu", cwd: root, home: t.home) == [t.path(".hush")])
    }

    @Test func capsAtTwelveAndSortsNaturally() throws {
        let t = try Tree(); defer { t.delete() }
        let root = PathUtil.url("/")
        let many = PathInput.suggestions(for: "\(t.root.path)/many/", cwd: root, home: t.home)
        #expect(many.count == PathInput.maxSuggestions && many.first == t.path("many/d00"))
        #expect(PathInput.suggestions(for: "\(t.root.path)/item", cwd: root, home: t.home) == [t.path("item2"), t.path("item10")])
    }

    @Test func aSlashAtTheEndSuggestsInsideThatFolder() throws {
        let t = try Tree(); defer { t.delete() }
        #expect(PathInput.suggestions(for: "\(t.root.path)/Alpha/", cwd: PathUtil.url("/"), home: t.home) == [t.path("Alpha/inner")])
    }

    @Test func relativeInputResolvesAgainstTheCurrentFolderAndTildeAgainstHome() throws {
        let t = try Tree(); defer { t.delete() }
        #expect(PathInput.suggestions(for: "Be", cwd: t.root, home: t.home) == [t.path("Beta")])
        #expect(PathInput.suggestions(for: "Alpha/in", cwd: t.root, home: t.home) == [t.path("Alpha/inner")])
        #expect(PathInput.suggestions(for: "~/Do", cwd: t.root, home: t.home) == [t.home.appendingPathComponent("Documents").fileNormalized, t.home.appendingPathComponent("Downloads").fileNormalized])
        #expect(PathInput.suggestions(for: "~", cwd: t.root, home: t.home) == [t.home])
        #expect(PathInput.suggestions(for: "\"~/Doc\"", cwd: t.root, home: t.home) == [t.home.appendingPathComponent("Documents").fileNormalized])
    }

    @Test func nothingForEmptyMissingOrNonFolderParents() throws {
        let t = try Tree(); defer { t.delete() }
        let root = PathUtil.url("/")
        #expect(PathInput.suggestions(for: "", cwd: t.root, home: t.home).isEmpty)
        #expect(PathInput.suggestions(for: "   ", cwd: t.root, home: t.home).isEmpty)
        #expect(PathInput.suggestions(for: "\(t.root.path)/nope/x", cwd: root, home: t.home).isEmpty)
        #expect(PathInput.suggestions(for: "\(t.root.path)/notes.md/x", cwd: root, home: t.home).isEmpty)
        #expect(PathInput.suggestions(for: "\(t.root.path)/zzz", cwd: root, home: t.home).isEmpty)
    }

    @Test func ignoresCaseAccentsAndUnicodeFormInFolderNames() throws {
        let dir = URL(fileURLWithPath: "/private/tmp/se-pathinput-sug-\(UUID().uuidString.lowercased().prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("Übergröße".decomposedStringWithCanonicalMapping)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("Zeta"), withIntermediateDirectories: true)
        let root = PathUtil.url("/"), home = PathUtil.url("/nonexistent-home")
        #expect(PathInput.suggestions(for: "\(dir.path)/ube", cwd: root, home: home).count == 1)
        #expect(PathInput.suggestions(for: "\(dir.path)/ÜBER", cwd: root, home: home).count == 1)
        #expect(PathInput.suggestions(for: "\(dir.path)/" + "Üb".decomposedStringWithCanonicalMapping, cwd: root, home: home).count == 1)
        #expect(PathInput.suggestions(for: "\(dir.path)/z", cwd: root, home: home) == [dir.appendingPathComponent("Zeta").fileNormalized])
    }

    @Test func completionAddsATrailingSlash() {
        #expect(PathInput.completion(for: PathUtil.url("/Users/v/Docs")) == "/Users/v/Docs/")
        #expect(PathInput.completion(for: PathUtil.url("/")) == "/")
    }
}

@Suite("N1 · Go to Folder: Enter goes exactly where you typed (Q2.12)")
struct PathFieldRulesTests {
    typealias R = PathFieldRules
    static let list = R.Suggestions(text: "/w/r", items: [PathUtil.url("/w/resumes"), PathUtil.url("/w/reports")])

    @Test func aListAnswersOnlyTheTextItWasComputedFor() {
        #expect(R.answers(Self.list, "/w/r"))
        #expect(!R.answers(Self.list, "/w/ré"))
        #expect(!R.answers(Self.list, "/w/résumé.pdf"))
        #expect(!R.answers(nil, "/w/r"))
    }

    @Test func enterUsesOnlyARowTheUserMovedOnto() {
        #expect(R.pickedSuggestion(Self.list, highlight: -1, text: "/w/r") == nil, "nothing highlighted: the typed text")
        #expect(R.pickedSuggestion(Self.list, highlight: 0, text: "/w/r") == PathUtil.url("/w/resumes"))
        #expect(R.pickedSuggestion(Self.list, highlight: 1, text: "/w/r") == PathUtil.url("/w/reports"))
    }

    @Test func enterNeverUsesAListComputedForAnEarlierShorterText() {
        // typed on to "…/résumé.pdf" while the list for "…/r" is still on screen
        #expect(R.pickedSuggestion(Self.list, highlight: 0, text: "/w/résumé.pdf") == nil)
        #expect(R.pickedSuggestion(Self.list, highlight: 0, text: "/w/") == nil)
        #expect(R.pickedSuggestion(Self.list, highlight: 5, text: "/w/r") == nil)
        #expect(R.pickedSuggestion(nil, highlight: 0, text: "/w/r") == nil)
    }

    @Test func tabCompletesTheHighlightedRowElseTheFirstOfAListForTheCurrentText() {
        #expect(R.completionTarget(Self.list, highlight: -1, text: "/w/r") == PathUtil.url("/w/resumes"))
        #expect(R.completionTarget(Self.list, highlight: 1, text: "/w/r") == PathUtil.url("/w/reports"))
        #expect(R.completionTarget(Self.list, highlight: -1, text: "/w/re") == nil, "an older list completes nothing")
        #expect(R.completionTarget(nil, highlight: -1, text: "/w/r") == nil)
        #expect(R.completionTarget(R.Suggestions(text: "/w/zz", items: []), highlight: -1, text: "/w/zz") == nil)
    }

    @Test func arrowKeysWrapAndReplayBeforeTheListArrives() {
        #expect(R.replayMoves(count: 3, []) == -1)
        #expect(R.replayMoves(count: 3, [1]) == 0)
        #expect(R.replayMoves(count: 3, [1, 1]) == 1)
        #expect(R.replayMoves(count: 3, [1, 1, 1, 1]) == 0, "wraps")
        #expect(R.replayMoves(count: 3, [-1]) == 2, "↑ from nothing goes to the last row")
        #expect(R.replayMoves(count: 3, [1, 1, -1]) == 0)
        #expect(R.replayMoves(count: 0, [1, 1]) == -1)
    }

    @Test func aHeldArrowWhileTheAnswerIsLateQueuesBoundedPresses() {
        var moves: [Int] = []
        R.queueMove(&moves, 1)
        R.queueMove(&moves, -1)
        #expect(moves == [1, -1])
        for _ in 0..<(R.maxQueuedMoves * 3) { R.queueMove(&moves, 1) }
        #expect(moves.count == R.maxQueuedMoves && Array(moves.prefix(2)) == [1, -1])
    }

    @Test func anAnswerIsTakenOnlyForTheLatestQuestionAndTheTextStillInTheField() {
        let asked = R.Ask(text: "/w/r", ticket: 3)
        #expect(R.takesAnswer(asked: asked, now: R.Ask(text: "/w/r", ticket: 3)))
        #expect(!R.takesAnswer(asked: asked, now: R.Ask(text: "/w/re", ticket: 3)), "typed on")
        #expect(!R.takesAnswer(asked: asked, now: R.Ask(text: "/w/r", ticket: 4)), "a newer question was asked")
    }
}
