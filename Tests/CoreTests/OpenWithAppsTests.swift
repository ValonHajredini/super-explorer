import Testing

@testable import SuperExplorerCore

@Suite("Open With")
struct OpenWithAppsTests {
    private func app(_ name: String, _ folder: String = "/Applications") -> OpenWithApp {
        OpenWithApp(path: "\(folder)/\(name).app", name: name)
    }

    @Test func namesLoseTheirAppSuffix() {
        #expect(OpenWithApps.appName("Preview.app", path: "/Applications/Preview.app") == "Preview")
        #expect(OpenWithApps.appName("Preview", path: "/Applications/Preview.app") == "Preview")
        #expect(OpenWithApps.appName(nil, path: "/Applications/Visual Studio Code.app") == "Visual Studio Code")
        #expect(OpenWithApps.appName("  ", path: "/x/Notes.app/") == "Notes")
    }

    @Test func tidyDropsNestedAppsCachesAndTheTrash() {
        let tidy = OpenWithApps.tidy([
            app("TextEdit"), app("Instruments", "/Applications/Xcode.app/Contents/Applications"),
            app("Chrome for Testing", "/Users/me/Library/Caches/puppeteer"), app("Old", "/Users/me/.Trash"),
            app("Temp", "/private/var/folders/xx"), OpenWithApp(path: "/Applications/readme.txt", name: "readme"),
        ])
        #expect(tidy.map(\.name) == ["TextEdit"])
    }

    @Test func tidyKeepsOneAppPerNamePreferringTheOrdinaryFolder() {
        let tidy = OpenWithApps.tidy([app("Notes", "/Users/me/Applications"), app("Notes"), app("Notes", "/Volumes/Backup/Applications")])
        #expect(tidy == [app("Notes")])
        // the same path twice is one app
        #expect(OpenWithApps.tidy([app("Mail"), app("Mail")]).count == 1)
    }

    @Test func tidySortsTheWayFinderDoes() {
        let tidy = OpenWithApps.tidy([app("pages"), app("Xcode 10"), app("Xcode 9"), app("Atom"), app("Numbers")])
        #expect(tidy.map(\.name) == ["Atom", "Numbers", "pages", "Xcode 9", "Xcode 10"])
    }

    @Test func cryptexPathsAreShownAsApplications() {
        let safari = OpenWithApp(path: "/System/Volumes/Preboot/Cryptexes/App/System/Applications/Safari.app", name: "Safari")
        #expect(OpenWithApps.tidy([safari]) == [OpenWithApp(path: "/Applications/Safari.app", name: "Safari")])
    }

    @Test func theDefaultIsNeverInTheOthers() {
        let list = OpenWithApps.list(defaultApp: app("Preview"), candidates: [app("Safari"), app("Preview"), app("Pixelmator")])
        #expect(list.defaultApp == app("Preview"))
        #expect(list.apps.map(\.name) == ["Pixelmator", "Safari"])
    }

    @Test func aDefaultThatIsNoAppIsIgnored() {
        let list = OpenWithApps.list(defaultApp: OpenWithApp(path: "/usr/bin/open", name: "open"), candidates: [app("TextEdit")])
        #expect(list.defaultApp == nil)
        #expect(list.apps == [app("TextEdit")])
    }

    @Test func severalFilesOfferOnlyTheAppsThatOpenAllOfThem() {
        let txt = OpenWithApps.list(defaultApp: app("TextEdit"), candidates: [app("Xcode"), app("Safari"), app("Notes")])
        let pdf = OpenWithApps.list(defaultApp: app("Preview"), candidates: [app("Safari"), app("Xcode")])
        let both = OpenWithApps.combine([txt, pdf])
        #expect(both.apps.map(\.name) == ["Safari", "Xcode"])
        #expect(both.defaultApp == nil, "two different defaults: Finder shows none")
        // a default is kept when every file agrees on it
        let same = OpenWithApps.combine([txt, OpenWithApps.list(defaultApp: app("TextEdit"), candidates: [app("Safari")])])
        #expect(same.defaultApp == app("TextEdit"))
        #expect(same.apps.map(\.name) == ["Safari"])
        // an app that is one file's DEFAULT can still be a choice for the other
        let mixed = OpenWithApps.combine([OpenWithApps.list(defaultApp: app("Preview"), candidates: []), OpenWithApps.list(defaultApp: app("Safari"), candidates: [app("Preview")])])
        #expect(mixed.defaultApp == nil)
        #expect(mixed.apps == [app("Preview")])
    }

    @Test func oneFileKeepsItsOwnListAndNoFilesHaveNone() {
        let one = OpenWithApps.list(defaultApp: app("Preview"), candidates: [app("Safari")])
        #expect(OpenWithApps.combine([one]) == one)
        #expect(OpenWithApps.combine([]).isEmpty)
    }

    @Test func theSubmenuIsDefaultDividerOthersDividerOther() {
        let list = OpenWithApps.list(defaultApp: app("Preview"), candidates: [app("Safari"), app("Pixelmator")])
        #expect(
            OpenWithApps.entries(for: list) == [
                .app(app("Preview"), isDefault: true), .separator, .app(app("Pixelmator"), isDefault: false),
                .app(app("Safari"), isDefault: false), .separator, .other,
            ])
        #expect(OpenWithApps.entries(for: OpenWithList()) == [.other])
        #expect(OpenWithApps.entries(for: OpenWithList(defaultApp: app("Preview"))) == [.app(app("Preview"), isDefault: true), .separator, .other])
        #expect(OpenWithApps.entries(for: OpenWithList(apps: [app("Safari")])) == [.app(app("Safari"), isDefault: false), .separator, .other])
    }

    @Test func theDefaultIsMarked() {
        #expect(OpenWithApps.title(app("Preview"), isDefault: true) == "Preview (default)")
        #expect(OpenWithApps.title(app("Safari"), isDefault: false) == "Safari")
    }

    @Test func aLongListIsCut() {
        let many = (0..<80).map { app("App \($0)") }
        #expect(OpenWithApps.list(defaultApp: nil, candidates: many).apps.count == OpenWithApps.maxApps)
    }

    @Test func severalFilesIntersectTheWholeListsAndCutAfter() {
        // "Zed" sorts past the cut of either file's list, yet opens both files: it must be offered for the two together
        let filler = (0..<60).map { app("App \($0)") }
        let txt = OpenWithApps.list(defaultApp: nil, candidates: filler + [app("Zed")], limit: .max)
        let md = OpenWithApps.list(defaultApp: nil, candidates: [app("Zed"), app("App 3")], limit: .max)
        #expect(OpenWithApps.combine([txt, md]).apps.map(\.name) == ["App 3", "Zed"])
        // and one file's whole list is still cut for the menu
        #expect(OpenWithApps.combine([txt]).apps.count == OpenWithApps.maxApps)
    }
}
