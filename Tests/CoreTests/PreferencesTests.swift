import Foundation
import SuperExplorerCore
import Testing

@Suite("K2 · Preferences")
struct PreferencesTests {
    let current = URL(fileURLWithPath: "/u/here", isDirectory: true).fileNormalized
    let home = URL(fileURLWithPath: "/u", isDirectory: true).fileNormalized

    @Test("untouched settings keep what the app did before there were any")
    func defaults() {
        let p = AppPreferences()
        #expect(p.newWindowFolder(current: current, home: home, folderMissing: false) == current)
        #expect(p.viewMode(inheriting: "column", available: ["list", "column"]) == "column")
        #expect(p.viewMode(inheriting: nil, available: ["list"]) == "list")
        #expect(!p.showHidden && p.chosenFolder == nil && p.showsSection("tags"))
    }

    @Test("a new tab opens the Desktop until another place is chosen; a file from before the choice, or a damaged one, means the Desktop")
    func newTabs() throws {
        func folder(_ choice: AppPreferences.NewTabs) -> URL? { AppPreferences.newTabFolder(choice, current: current, home: home) }
        #expect(AppPreferences().newTabs == .desktop)
        #expect(folder(.desktop)?.path == "/u/Desktop" && folder(.current) == current && folder(.home) == home && folder(.windows) == nil)
        for text in [#"{"newWindows":"folder","folder":"/u/Target"}"#, #"{"newTabs":"moon"}"#] {
            #expect(try JSONDecoder().decode(AppPreferences.self, from: Data(text.utf8)).newTabs == .desktop)
        }
        var p = AppPreferences()
        p.newTabs = .home
        #expect(try JSONDecoder().decode(AppPreferences.self, from: JSONEncoder().encode(p)) == p)
        #expect(AppEnvironment(env: ["SE_NEW_TABS": "home"], realHome: home).newTabs == nil, "only under e2e")
        #expect(AppEnvironment(env: ["SE_E2E": "1", "SE_NEW_TABS": "home"], realHome: home).newTabs == .home)
    }

    @Test("new windows open home or in the chosen folder; a chosen folder that is gone gives way to the current one")
    func newWindows() {
        var p = AppPreferences()
        p.newWindows = .home
        #expect(p.newWindowFolder(current: current, home: home, folderMissing: false) == home)
        p.choose(folder: URL(fileURLWithPath: "/u/Target", isDirectory: true))
        #expect(p.newWindows == .folder && p.folder == "/u/Target")
        #expect(p.newWindowFolder(current: current, home: home, folderMissing: false).path == "/u/Target")
        #expect(p.newWindowFolder(current: current, home: home, folderMissing: true) == current)
        // the folder is kept while another choice is selected
        p.newWindows = .current
        #expect(p.folder == "/u/Target" && p.chosenFolder == nil)
    }

    @Test("\"a folder\" without one is the current folder")
    func folderWithoutOne() {
        var p = AppPreferences()
        p.newWindows = .folder
        #expect(p.effectiveNewWindows == .current)
        #expect(p.newWindowFolder(current: current, home: home, folderMissing: false) == current)
    }

    @Test("the default view wins over the pane's, unless there is no such view")
    func defaultView() {
        var p = AppPreferences()
        p.defaultView = "icon"
        #expect(p.viewMode(inheriting: "list", available: ["list", "icon"]) == "icon")
        #expect(p.viewMode(inheriting: "list", available: ["list"]) == "list")
    }

    @Test("sections switch off and on")
    func sections() {
        var p = AppPreferences()
        p.setSection("tags", shown: false)
        #expect(!p.showsSection("tags") && p.showsSection("locations"))
        p.setSection("tags", shown: true)
        #expect(p.showsSection("tags"))
    }

    @Test("the chosen folder follows a rename or a move, and nothing else does")
    func follow() {
        var p = AppPreferences()
        p.choose(folder: URL(fileURLWithPath: "/u/a/b", isDirectory: true))
        p.follow([PathMove(from: URL(fileURLWithPath: "/u/ab"), to: URL(fileURLWithPath: "/u/x"))])
        #expect(p.folder == "/u/a/b")
        p.follow([PathMove(from: URL(fileURLWithPath: "/u/a"), to: URL(fileURLWithPath: "/u/c"))])
        #expect(p.folder == "/u/c/b")
    }

    @Test("round trip through the settings file, and a damaged file falls back field by field")
    func storage() throws {
        var p = AppPreferences()
        p.choose(folder: URL(fileURLWithPath: "/u/Target", isDirectory: true))
        p.defaultView = "gallery"
        p.showHidden = true
        p.setSection("tags", shown: false)
        let data = try JSONEncoder().encode(p)
        #expect(try JSONDecoder().decode(AppPreferences.self, from: data) == p)

        let damaged = Data(#"{"newWindows":"everywhere","folder":"relative","showHidden":"yes","hiddenSections":["tags"]}"#.utf8)
        let read = try JSONDecoder().decode(AppPreferences.self, from: damaged)
        #expect(read.newWindows == .current && read.folder == nil && !read.showHidden && read.defaultView == nil)
        #expect(read.hiddenSections == ["tags"])
        #expect(try JSONDecoder().decode(AppPreferences.self, from: Data("{}".utf8)) == AppPreferences())
    }
}
