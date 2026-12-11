import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Launcher setup draft (LB1): override, reset, reorder")
struct LauncherDraftTests {
    private func app(_ id: String, when: LauncherShowWhen = .always) -> LauncherItem { .app(path: "/Applications/\(id).app", showWhen: when, id: id) }
    private let home = "/Users/f"
    private let defaults: [LauncherItem] = [.app(path: "/System/Applications/Utilities/Terminal.app", id: "default:terminal")]
    private let projects = "/Users/f/Projects"
    private let web = "/Users/f/Projects/web"

    @Test func aFolderWithoutASetOpensOnSameAsAndStartsFromACopyOfWhatItInherits() {
        let saved = [projects: LauncherSet(items: [app("Code"), app("Fork")])]
        let (draft, inherited) = LauncherDraft.initial(for: web, saved: saved, defaultItems: defaults, home: home)
        #expect(draft.source == .inherit && draft.inherit)
        #expect(inherited.folder == projects)
        #expect(draft.items.compactMap(\.appPath) == ["/Applications/Code.app", "/Applications/Fork.app"])
        // copies: editing them never touches the ancestor's set (new ids)
        #expect(Set(draft.items.map(\.id)).isDisjoint(with: ["Code", "Fork"]))
    }

    @Test func aFolderWithItsOwnSetOpensOnCustom() {
        let saved = [projects: LauncherSet(items: [app("Code")]), web: LauncherSet(items: [app("Browser")], inherit: false)]
        let (draft, inherited) = LauncherDraft.initial(for: web, saved: saved, defaultItems: defaults, home: home)
        #expect(draft.source == .custom && !draft.inherit && draft.items.compactMap(\.appPath) == ["/Applications/Browser.app"])
        #expect(inherited.folder == projects)  // "Same as Projects" is still what it would go back to
    }

    @Test func savingCustomOverridesTheInheritedSetForThatFolderOnly() {
        let saved = [projects: LauncherSet(items: [app("Code")])]
        var (draft, _) = LauncherDraft.initial(for: web, saved: saved, defaultItems: defaults, home: home)
        draft.source = .custom
        draft.items = [app("Browser")]
        let after = draft.applied(to: saved, folder: web)
        #expect(after[projects] == saved[projects])
        #expect(after[web]?.items.compactMap(\.appPath) == ["/Applications/Browser.app"] && after[web]?.inherit == true)
        #expect(LauncherRules.resolve(for: web + "/src", saved: after, defaultItems: defaults, home: home).folder == web)
        #expect(LauncherRules.resolve(for: projects + "/api", saved: after, defaultItems: defaults, home: home).folder == projects)
    }

    @Test func savingSameAsRemovesTheFoldersOwnSetAndItGoesBackToTheInheritedOne() {
        let saved = [projects: LauncherSet(items: [app("Code")]), web: LauncherSet(items: [app("Browser")])]
        var (draft, _) = LauncherDraft.initial(for: web, saved: saved, defaultItems: defaults, home: home)
        draft.source = .inherit
        let after = draft.applied(to: saved, folder: web)
        #expect(after[web] == nil && after[projects] == saved[projects])
        #expect(LauncherRules.resolve(for: web, saved: after, defaultItems: defaults, home: home).folder == projects)
    }

    @Test func savingWritesUnderTheNormalisedKey() {
        let draft = LauncherDraft(source: .custom, items: [app("Code")], inherit: false)
        let after = draft.applied(to: [:], folder: "/Users/f/Projects/")
        #expect(Array(after.keys) == [projects] && after[projects]?.inherit == false)
    }

    @Test func aBlankCustomPatternRefusesTheSaveOnlyInCustomMode() {
        var draft = LauncherDraft(source: .custom, items: [app("Code"), app("Studio", when: .has([""]))])
        #expect(draft.blankPatternItem?.id == "Studio")
        draft.items[1].showWhen = .has(["build.gradle*"])
        #expect(draft.blankPatternItem == nil)
        let sameAs = LauncherDraft(source: .inherit, items: [app("Studio", when: .has([""]))])
        #expect(sameAs.blankPatternItem == nil)
    }

    // MARK: reordering

    private var five: [LauncherItem] { ["a", "b", "c", "d", "e"].map { app($0) } }
    private func ids(_ items: [LauncherItem]) -> String { items.map(\.id).joined() }

    @Test func draggingOntoARowPutsTheItemWhereThatRowIs() {
        #expect(ids(LauncherDraft.moved(five, id: "a", to: "c")) == "bcade")
        #expect(ids(LauncherDraft.moved(five, id: "e", to: "b")) == "aebcd")
        #expect(ids(LauncherDraft.moved(five, id: "c", to: "c")) == "abcde")
        #expect(ids(LauncherDraft.moved(five, id: "zzz", to: "c")) == "abcde")
    }

    @Test func droppingBetweenRowsUsesTheTablesSlotNumbers() {
        #expect(ids(LauncherDraft.moved(five, id: "a", toSlot: 3)) == "bcade")  // between c and d
        #expect(ids(LauncherDraft.moved(five, id: "d", toSlot: 1)) == "adbce")
        #expect(ids(LauncherDraft.moved(five, id: "a", toSlot: 5)) == "bcdea")  // below the last
        #expect(ids(LauncherDraft.moved(five, id: "e", toSlot: 0)) == "eabcd")
        #expect(ids(LauncherDraft.moved(five, id: "b", toSlot: 1)) == "abcde" && ids(LauncherDraft.moved(five, id: "b", toSlot: 2)) == "abcde")  // dropped on itself
        #expect(LauncherDraft.moved(five, id: "b", toSlot: 99).last?.id == "b")
    }

    @Test func theKeyboardMovesOneRowAndStopsAtTheEnds() {
        #expect(ids(LauncherDraft.moved(five, id: "c", by: -1)) == "acbde")
        #expect(ids(LauncherDraft.moved(five, id: "c", by: 1)) == "abdce")
        #expect(ids(LauncherDraft.moved(five, id: "a", by: -1)) == "abcde")
        #expect(ids(LauncherDraft.moved(five, id: "e", by: 1)) == "abcde")
    }
}

@Suite("Launcher follows a renamed or moved folder (LB1)")
struct LauncherFollowTests {
    private func set(_ app: String = "/Applications/Code.app") -> LauncherSet { LauncherSet(items: [.app(path: app, id: "x")]) }

    @Test func aSetFollowsItsFolderAndTheSubfoldersBelow() {
        let sets = ["/u/Projects": set(), "/u/Projects/web": set(), "/u/Other": set()]
        let after = LauncherFollow.rebased(sets, [LauncherMove(from: "/u/Projects", to: "/u/Work")])
        #expect(Set(after?.keys ?? [:].keys) == ["/u/Work", "/u/Work/web", "/u/Other"])
    }

    @Test func aNameThatMerelyStartsTheSameIsNotInside() {
        #expect(LauncherFollow.rebase("/u/Projects2/x", [LauncherMove(from: "/u/Projects", to: "/u/Work")]) == "/u/Projects2/x")
        #expect(LauncherFollow.rebase("/u/Projects/x", [LauncherMove(from: "/u/Projects", to: "/u/Work")]) == "/u/Work/x")
        #expect(LauncherFollow.rebase("/u/Projects", [LauncherMove(from: "/u/Projects", to: "/u/Work")]) == "/u/Work")
    }

    @Test func theInnermostMoveWins() {
        let moves = [LauncherMove(from: "/u/a", to: "/u/b"), LauncherMove(from: "/u/a/c", to: "/u/z")]
        #expect(LauncherFollow.rebase("/u/a/c/d", moves) == "/u/z/d")
        #expect(LauncherFollow.rebase("/u/a/e", moves) == "/u/b/e")
    }

    @Test func anAppThatMovedIsFollowedToo() {
        let sets = ["/u/Projects": set("/u/Tools/Code.app")]
        let after = LauncherFollow.rebased(sets, [LauncherMove(from: "/u/Tools/Code.app", to: "/Applications/Code.app")])
        #expect(after?["/u/Projects"]?.items.first?.appPath == "/Applications/Code.app")
    }

    @Test func nothingMovedMeansNilSoNothingIsSaved() {
        #expect(LauncherFollow.rebased(["/u/Projects": set()], [LauncherMove(from: "/u/Elsewhere", to: "/u/Else")]) == nil)
        #expect(LauncherFollow.rebased(["/u/Projects": set()], []) == nil)
    }

    @Test func aMovedSetWinsOverAStaleOneAtItsNewPath() {
        let moved = LauncherSet(items: [.app(path: "/Applications/Fork.app", id: "m")])
        let stale = LauncherSet(items: [.app(path: "/Applications/Old.app", id: "s")])
        let after = LauncherFollow.rebased(["/u/Projects": moved, "/u/Work": stale], [LauncherMove(from: "/u/Projects", to: "/u/Work")])
        #expect(after?["/u/Work"] == moved && after?.count == 1)
    }
}
