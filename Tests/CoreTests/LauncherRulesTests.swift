import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("Launcher rules (LB1): which set applies, what fits where")
struct LauncherRulesTests {
    private func app(_ name: String, when: LauncherShowWhen = .always) -> LauncherItem {
        .app(path: "/Applications/\(name).app", bundleID: "x.\(name)", showWhen: when, id: name)
    }
    private func set(_ names: String..., inherit: Bool = true) -> LauncherSet { LauncherSet(items: names.map { app($0) }, inherit: inherit) }
    private func names(_ items: [LauncherItem]) -> [String] { items.map(\.id) }
    private let home = "/Users/fixture"
    private let defaults: [LauncherItem] = [.app(path: "/System/Applications/Utilities/Terminal.app", id: "default:terminal")]

    // MARK: inheritance — a folder's set serves all its subfolders, the nearest wins

    @Test func aFoldersSetIsUsedByAllItsSubfolders() {
        let saved = ["/Users/fixture/Projects": set("Code")]
        for path in ["/Users/fixture/Projects", "/Users/fixture/Projects/web", "/Users/fixture/Projects/web/src/deep"] {
            let r = LauncherRules.resolve(for: path, saved: saved, defaultItems: defaults, home: home)
            #expect(r.folder == "/Users/fixture/Projects" && names(r.items) == ["Code"] && !r.isDefault, "\(path)")
        }
    }

    @Test func theNearestFolderWinsAndASubfolderSetOverridesTheInheritedOne() {
        let saved = ["/Users/fixture/Projects": set("Code"), "/Users/fixture/Projects/web": set("Browser", "Fork")]
        let web = LauncherRules.resolve(for: "/Users/fixture/Projects/web/src", saved: saved, defaultItems: defaults, home: home)
        #expect(web.folder == "/Users/fixture/Projects/web" && names(web.items) == ["Browser", "Fork"])
        // the sibling and the parent still use the parent's set
        let api = LauncherRules.resolve(for: "/Users/fixture/Projects/api", saved: saved, defaultItems: defaults, home: home)
        #expect(api.folder == "/Users/fixture/Projects" && names(api.items) == ["Code"])
    }

    @Test func aThisFolderOnlySetServesItsOwnFolderAndNoSubfolder() {
        let saved = ["/Users/fixture/Projects": set("Code"), "/Users/fixture/Projects/web": set("Browser", inherit: false)]
        let own = LauncherRules.resolve(for: "/Users/fixture/Projects/web", saved: saved, defaultItems: defaults, home: home)
        #expect(names(own.items) == ["Browser"] && !own.inherit)
        // below it, the search goes on upwards: the parent's set
        let below = LauncherRules.resolve(for: "/Users/fixture/Projects/web/src", saved: saved, defaultItems: defaults, home: home)
        #expect(below.folder == "/Users/fixture/Projects" && names(below.items) == ["Code"])
    }

    @Test func withNothingSavedTheDefaultSetLivesOnHomeAndServesEveryFolder() {
        let inHome = LauncherRules.resolve(for: "/Users/fixture/Documents/x", saved: [:], defaultItems: defaults, home: home)
        #expect(inHome.folder == home && inHome.isDefault && names(inHome.items) == ["default:terminal"])
        let outside = LauncherRules.resolve(for: "/Volumes/Backup/photos", saved: [:], defaultItems: defaults, home: home)
        #expect(outside.folder == home && outside.isDefault)
        // a saved set on home (shared) serves folders outside home too; one for "this folder only" does not
        let sharedHome = LauncherRules.resolve(for: "/Volumes/Backup", saved: [home: set("Code")], defaultItems: defaults, home: home)
        #expect(names(sharedHome.items) == ["Code"] && !sharedHome.isDefault)
        let ownHome = LauncherRules.resolve(for: "/Volumes/Backup", saved: [home: set("Code", inherit: false)], defaultItems: defaults, home: home)
        #expect(names(ownHome.items) == ["default:terminal"] && ownHome.isDefault)
    }

    @Test func aTrailingSlashOrDotsDoNotChangeWhichSetApplies() {
        let saved = ["/Users/fixture/Projects": set("Code")]
        #expect(LauncherRules.resolve(for: "/Users/fixture/Projects/", saved: saved, defaultItems: defaults, home: home).folder == "/Users/fixture/Projects")
        #expect(LauncherRules.resolve(for: "/Users/fixture/./Projects/web/..", saved: saved, defaultItems: defaults, home: home).folder == "/Users/fixture/Projects")
    }

    // MARK: "Same as …" and reset

    @Test func sameAsNamesWhatTheFolderWouldInheritIgnoringItsOwnSet() {
        let saved = ["/Users/fixture/Projects": set("Code"), "/Users/fixture/Projects/web": set("Browser")]
        let inherited = LauncherRules.inherited(for: "/Users/fixture/Projects/web", saved: saved, defaultItems: defaults, home: home)
        #expect(inherited.folder == "/Users/fixture/Projects" && names(inherited.items) == ["Code"])
        // a top-level folder with nothing above it inherits the default
        let top = LauncherRules.inherited(for: "/Users/fixture/Projects", saved: saved, defaultItems: defaults, home: home)
        #expect(top.isDefault && names(top.items) == ["default:terminal"])
    }

    // MARK: apps show only where they fit

    @Test func xcodeFitsAFolderWithAnXcodeProjectWorkspaceOrSwiftPackage() {
        let fit = LauncherDefaults.candidate(forBundleID: "com.apple.dt.Xcode")?.fit
        #expect(fit == .has(["*.xcodeproj", "*.xcworkspace", "Package.swift"]))
        #expect(fit?.holds(for: ["README.md", "App.xcodeproj", "Sources"]) == true)
        #expect(fit?.holds(for: ["App.xcworkspace"]) == true)
        #expect(fit?.holds(for: ["Package.swift", "Sources"]) == true)
        #expect(fit?.holds(for: ["package.json", "src", "notes.txt"]) == false)
        #expect(fit?.holds(for: []) == false)
    }

    @Test func anEditorOrTerminalFitsEverywhere() {
        for id in ["com.apple.Terminal", "com.microsoft.VSCode", "com.DanPristupov.Fork", "com.fournova.Tower3", "com.todesktop.230313mzl4w4u92"] {
            #expect(LauncherDefaults.suggestedFit(forBundleID: id) == .always, "\(id)")
        }
        #expect(LauncherDefaults.suggestedFit(forBundleID: nil) == .always)
        #expect(LauncherDefaults.suggestedFit(forBundleID: "com.example.Unknown") == .always)
        #expect(LauncherDefaults.suggestedFit(forBundleID: "com.google.android.studio") == .has(["build.gradle*"]))
    }

    @Test func visibleKeepsTheOrderAndDropsWhatDoesNotFit() {
        let items = [app("Terminal"), app("Xcode", when: .has(["*.xcodeproj"])), app("Code"), app("Studio", when: .has(["build.gradle*"]))]
        #expect(names(LauncherRules.visible(items, names: ["a.xcodeproj"])) == ["Terminal", "Xcode", "Code"])
        #expect(names(LauncherRules.visible(items, names: ["build.gradle.kts", "app"])) == ["Terminal", "Code", "Studio"])
        #expect(names(LauncherRules.visible(items, names: [])) == ["Terminal", "Code"])
        #expect(LauncherRules.needsNames(items) && !LauncherRules.needsNames([app("Terminal")]))
    }

    @Test func matchedGivesTheSameAnswersAsMatchingEveryPatternAgainstEveryName() {
        let patterns = [
            "Package.swift", "*.xcodeproj", "*.xcworkspace", "build.gradle*", "package.json", "?.txt", "a*b*c", "**", "*", "", "  ", ".git",
            " *.SLN ", "readme*", "*.md", "*é*", "no-such-file", "docs?",
        ]
        let nameSets: [[String]] = [
            [], ["a.xcodeproj"], ["Package.swift", "src"], ["PACKAGE.SWIFT"], ["build.gradle.kts", "app"], ["x.txt", "xy.txt"], ["aXXbYYc"], ["aXXbYY"],
            [".git", ".DS_Store"], ["My App.xcodeproj.bak"], ["README.md", "Readme.txt"], ["café.md", "cafe\u{301}.md"], ["docs1", "docs"], ["Solution.SLN"],
            ["package.json", "node_modules", "src", "a.txt", "ab.txt"],
        ]
        for names in nameSets {
            let expected = Set(patterns.filter { p in names.contains { LauncherGlob.matches(pattern: p, name: $0) } })
            #expect(LauncherGlob.matched(patterns: patterns, names: names) == expected, "\(names)")
            #expect(LauncherGlob.anyMatch(patterns: patterns, names: names) == !expected.isEmpty, "\(names)")
        }
    }

    @Test func visibleFromMatchedPatternsIsTheSameAsVisibleFromNames() {
        let items = [app("Terminal"), app("Xcode", when: .has(["*.xcodeproj", "Package.swift"])), app("Studio", when: .has(["build.gradle*"])), app("Blank", when: .has([""]))]
        #expect(LauncherRules.patterns(of: items) == ["*.xcodeproj", "Package.swift", "build.gradle*", ""])
        #expect(LauncherRules.patterns(of: [app("Terminal")]).isEmpty)
        let matched = LauncherGlob.matched(patterns: Array(LauncherRules.patterns(of: items)), names: ["Package.swift"])
        #expect(matched == ["Package.swift"])
        #expect(names(LauncherRules.visible(items, matched: matched)) == ["Terminal", "Xcode"])
        #expect(names(LauncherRules.visible(items, matched: [])) == ["Terminal"], "a folder not read yet shows only what always fits")
        #expect(names(LauncherRules.visible(items, matched: ["build.gradle*"])) == ["Terminal", "Studio"])
    }

    @Test func aHundredThousandNamesAreMatchedInAFewHundredMilliseconds() {
        let names = (0..<100_000).map { "file-\($0).txt" } + ["Package.swift"]
        let started = ContinuousClock.now
        let matched = LauncherGlob.matched(patterns: ["*.xcodeproj", "*.xcworkspace", "Package.swift"], names: names)
        let elapsed = ContinuousClock.now - started
        #expect(matched == ["Package.swift"])
        #expect(elapsed < .seconds(2), "\(elapsed)")
    }

    @Test func globsAreSimpleAnchoredAndCaseInsensitive() {
        #expect(LauncherGlob.matches(pattern: "*.xcodeproj", name: "My App.xcodeproj"))
        #expect(!LauncherGlob.matches(pattern: "*.xcodeproj", name: "My App.xcodeproj.bak"))
        #expect(LauncherGlob.matches(pattern: "package.json", name: "Package.JSON"))
        #expect(LauncherGlob.matches(pattern: "build.gradle*", name: "build.gradle.kts"))
        #expect(LauncherGlob.matches(pattern: "build.gradle*", name: "build.gradle"))
        #expect(LauncherGlob.matches(pattern: "?.txt", name: "a.txt") && !LauncherGlob.matches(pattern: "?.txt", name: "ab.txt"))
        #expect(LauncherGlob.matches(pattern: "a*b*c", name: "aXXbYYc") && !LauncherGlob.matches(pattern: "a*b*c", name: "aXXbYY"))
        #expect(LauncherGlob.matches(pattern: "**", name: "anything") && LauncherGlob.matches(pattern: "*", name: ""))
        // regex characters are plain characters; a blank pattern matches nothing
        #expect(LauncherGlob.matches(pattern: "a.b(c)", name: "a.b(c)") && !LauncherGlob.matches(pattern: "a.b(c)", name: "aXb(c)"))
        #expect(!LauncherGlob.matches(pattern: "", name: "x") && !LauncherGlob.matches(pattern: "  ", name: "  "))
        // a hostile pattern does not take long
        #expect(!LauncherGlob.matches(pattern: String(repeating: "a*", count: 200) + "b", name: String(repeating: "a", count: 2000)))
    }

    @Test func aCustomConditionTakesSeveralAlternativesAndABlankOneNeverMatches() {
        let csharp = LauncherShowWhen.custom(text: "*.csproj, *.sln")
        #expect(csharp == .has(["*.csproj", "*.sln"]) && csharp.holds(for: ["x.sln"]) && csharp.holds(for: ["y.csproj"]) && !csharp.holds(for: ["z.txt"]))
        #expect(csharp.choice == .custom && csharp.patternText == "*.csproj, *.sln")
        let blank = LauncherShowWhen.custom(text: "  ")
        #expect(blank.isBlankPattern && !blank.holds(for: ["anything"]))
        #expect(LauncherShowWhen.always.isBlankPattern == false)
    }

    @Test func thePopUpChoicesRoundTripAndKeepACustomPattern() {
        #expect(LauncherShowWhen.always.choice == .always)
        #expect(LauncherShowWhen.has(["package.json"]).choice == .preset(.packageJSON))
        #expect(LauncherShowWhen.has(["build.gradle"]).choice == .preset(.gradle))  // what an older sheet wrote
        #expect(LauncherShowWhen.has(LauncherWhenPreset.xcodeProject.patterns).choice == .preset(.xcodeProject))
        let custom = LauncherShowWhen.has(["*.csproj"])
        #expect(custom.choice == .custom)
        #expect(LauncherShowWhen.from(choice: .preset(.gradle), previous: custom) == .has(["build.gradle*"]))
        #expect(LauncherShowWhen.from(choice: .custom, previous: custom) == custom)
        #expect(LauncherShowWhen.from(choice: .custom, previous: .always).isBlankPattern)
        #expect(LauncherShowWhen.from(choice: .always, previous: custom) == .always)
    }

    // MARK: defaults

    @Test func theDefaultSetIsTheInstalledOnesInOrderAndNothingElse() {
        let installed: [String: String] = [
            "com.apple.Terminal": "/System/Applications/Utilities/Terminal.app", "com.apple.dt.Xcode": "/Applications/Xcode.app",
            "com.DanPristupov.Fork": "/Applications/Fork.app", "com.googlecode.iterm2": "/Applications/iTerm.app",
        ]
        let items = LauncherDefaults.items { candidate in
            for id in candidate.bundleIDs { if let path = installed[id] { return (path, id) } }
            return nil
        }
        #expect(items.compactMap(\.appPath) == ["/System/Applications/Utilities/Terminal.app", "/Applications/Xcode.app", "/Applications/Fork.app"])
        #expect(items.map(\.id) == ["default:terminal", "default:xcode", "default:fork"])  // stable ids
        #expect(items[1].showWhen == .has(["*.xcodeproj", "*.xcworkspace", "Package.swift"]) && items[0].showWhen == .always)
        // nothing installed: an empty set (the bar just offers "Add app")
        #expect(LauncherDefaults.items { _ in nil }.isEmpty)
    }

    @Test func towerIsFoundUnderAnyOfItsBundleIdentifiers() {
        let items = LauncherDefaults.items { candidate in
            candidate.id == "tower" ? ("/Applications/Tower.app", candidate.bundleIDs[1]) : nil
        }
        #expect(items.count == 1 && items[0].id == "default:tower" && items[0].appPath == "/Applications/Tower.app")
    }

    // MARK: where the target is

    @Test func theTargetIsTheOneSelectedFolderElseThePanesFolder() {
        let pane = URL(fileURLWithPath: "/Users/fixture/Projects")
        func entry(_ name: String, dir: Bool, package: Bool = false) -> FileEntry {
            FileEntry(url: pane.appendingPathComponent(name), isDirectory: dir, isPackage: package)
        }
        #expect(LauncherRules.launchTarget(folder: pane, selection: []) == pane)
        #expect(LauncherRules.launchTarget(folder: pane, selection: [entry("web", dir: true)]).path == "/Users/fixture/Projects/web")
        #expect(LauncherRules.launchTarget(folder: pane, selection: [entry("a.txt", dir: false)]) == pane)
        #expect(LauncherRules.launchTarget(folder: pane, selection: [entry("web", dir: true), entry("api", dir: true)]) == pane)
        #expect(LauncherRules.launchTarget(folder: pane, selection: [entry("Foo.app", dir: false, package: true)]) == pane)
    }

    // MARK: the label

    @Test func theLabelSaysWhereTheSetComesFrom() {
        let projects = LauncherResolved(folder: "/Users/fixture/Projects", items: [], inherit: true, isDefault: false)
        let own = LauncherOrigin.label(for: "/Users/fixture/Projects", resolved: projects)
        #expect(own.text == "Set on Projects · used by all subfolders" && own.name == "Projects")
        let below = LauncherOrigin.label(for: "/Users/fixture/Projects/api-server/src/auth", resolved: projects)
        #expect(below.text == "Set on Projects · used by api-server › src › auth" && below.name == "Projects")
        let thisOnly = LauncherResolved(folder: "/Users/fixture/Projects", items: [], inherit: false, isDefault: false)
        let only = LauncherOrigin.label(for: "/Users/fixture/Projects", resolved: thisOnly)
        #expect(only.text == "Set on this folder" && only.name == "this folder")
        // a folder outside the set's folder (the default lives on home): "all subfolders"
        let outside = LauncherOrigin.label(for: "/Volumes/Backup", resolved: LauncherResolved(folder: "/Users/fixture", items: [], inherit: true, isDefault: true))
        #expect(outside.text == "Set on fixture · used by all subfolders")
        // a name that merely starts the same is not below
        let sibling = LauncherOrigin.label(for: "/Users/fixture/Projects2/x", resolved: projects)
        #expect(sibling.text == "Set on Projects · used by all subfolders")
    }
}

@Suite("Launcher settings file (LB1)")
struct LauncherSettingsTests {
    @Test func aSetSurvivesAJSONRoundTrip() throws {
        let settings = LauncherSettings(sets: [
            "/Users/f/Projects": LauncherSet(
                items: [
                    .app(path: "/Applications/Xcode.app", bundleID: "com.apple.dt.Xcode", showWhen: .has(["*.xcodeproj", "Package.swift"]), id: "a"),
                    .command(label: "Dev", "npm run dev", showWhen: .has(["package.json"]), id: "b"),
                    .command(label: "", "make", id: "c"),
                ], inherit: false)
        ])
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(LauncherSettings.self, from: data) == settings)
    }

    @Test func aHandEditedFileKeepsWhatIsReadableAndHapsShapeStillLoads() throws {
        let json = """
            { "sets": {
                "/Users/f/Projects/": { "inherit": true, "items": [
                    { "id": "i1", "kind": "app", "appPath": "/Applications/Fork.app", "showWhen": { "type": "always" } },
                    { "id": "i2", "kind": "command", "label": "Dev", "command": "npm run dev", "showWhen": { "type": "has", "pattern": "package.json" } },
                    { "id": "i1", "kind": "app", "appPath": "/Applications/Tower.app" },
                    { "kind": "app", "appPath": "" },
                    { "kind": "command", "command": "   " },
                    { "kind": "mystery" },
                    7
                ] },
                "relative/path": { "items": [] },
                "/Users/f/Broken": 12
            } }
            """
        let settings = try JSONDecoder().decode(LauncherSettings.self, from: Data(json.utf8))
        #expect(Array(settings.sets.keys) == ["/Users/f/Projects"])  // normalised key; relative and damaged folders dropped
        let items = settings.sets["/Users/f/Projects"]?.items ?? []
        #expect(items.count == 3)
        #expect(items[0].appPath == "/Applications/Fork.app" && items[0].showWhen == .always)
        #expect(items[1].commandTitle == "Dev" && items[1].showWhen == .has(["package.json"]))
        #expect(items[2].appPath == "/Applications/Tower.app" && items[2].id == "i1-2")  // unique ids
        #expect(Set(items.map(\.id)).count == 3)
    }

    @Test func garbageIsAnEmptySettingsNotACrash() throws {
        #expect(try JSONDecoder().decode(LauncherSettings.self, from: Data("{}".utf8)).sets.isEmpty)
        #expect(try JSONDecoder().decode(LauncherSettings.self, from: Data(#"{"sets": []}"#.utf8)).sets.isEmpty)
    }
}
