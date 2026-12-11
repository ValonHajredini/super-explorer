import E2EKit
import Foundation
import Testing

/// SB1 · Sidebar: your Favorites, Locations and disk space. Everything runs through the real window: clicks on the sidebar,
/// the menu bar's File ▸ Add to Sidebar, keys. A native drag cannot be started from a test; the pin / reorder logic behind it
/// is covered by CoreTests and the drop glue by `SB1_SidebarDropTests`.
@Suite("SB1 · Sidebar")
struct SidebarTests {
    // MARK: helpers

    struct Env {
        let fx: Fixture
        let home: Fixture
        let vols: Fixture
        let userData: Fixture

        func cleanup() { fx.delete(); home.delete(); vols.delete(); userData.delete() }
        var volumesEnv: [String: String] { ["SE_VOLUMES_DIR": vols.path] }
    }

    /// A working folder, a home, a fake `/Volumes` (a link to `/` names the boot volume) and a profile folder that outlives a relaunch.
    static func makeEnv(
        _ tree: [String: Fixture.Node] = ["Alpha/inner.txt": "x", "Beta": .folder, "Gamma": .folder, "notes.md": "# n"],
        drives: [String: Fixture.Node] = ["Samsung T7/Photos": .folder]
    ) throws -> Env {
        let fx = try Fixture.make(tree)
        let home = try Fixture.makeHome(["Projects": .folder])
        let vols = try Fixture.make(drives)
        try FileManager.default.createSymbolicLink(atPath: vols.path("Macintosh HD"), withDestinationPath: "/")
        let userData = try Fixture.make([:], prefix: "se-ud")
        return Env(fx: fx, home: home, vols: vols, userData: userData)
    }

    static func sidebar(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("sidebar") }

    static func rows(_ app: SuperExplorerApp, section: String) async throws -> [JSONValue] {
        try await sidebar(app)["sections"].array.first { $0["id"].string == section }?["rows"].array ?? []
    }

    static func favoriteTitles(_ app: SuperExplorerApp) async throws -> [String] {
        try await rows(app, section: "favorites").compactMap { $0["title"].string }
    }

    static func favoritePaths(_ app: SuperExplorerApp) async throws -> [String] {
        try await app.state().feature("favorites")["items"].array.compactMap { $0["path"].string }
    }

    /// The sidebar rows that are drawn selected (the highlighted one), by their `sidebar:` identifiers.
    static func highlighted(_ app: SuperExplorerApp) async throws -> [String] {
        let els = try await app.elements()
        let outline = els.firstIndex { $0.role == "AXOutline" && $0.identifier == "sidebar" }.map { Array(els[$0...]) } ?? []
        var result: [String] = []
        for (i, e) in outline.enumerated() where e.role == "AXRow" && e.selected {
            if let text = outline[(i + 1)...].first(where: { $0.identifier.hasPrefix("sidebar:") }) { result.append(text.identifier) }
        }
        return result
    }

    // MARK: Locations and the disk card

    @Test("Locations lists this Mac and every drive; drives have an eject button, the Mac does not")
    func locationsAndDiskCard() async throws {
        let env = try Self.makeEnv(drives: ["Samsung T7/Photos": .folder, "Backup Drive": .folder])
        defer { env.cleanup() }
        let t7 = env.vols.path("Samsung T7"), backup = env.vols.path("Backup Drive")
        try await SuperExplorerApp.withApp(startPath: env.fx.path, home: env.home.path, env: env.volumesEnv) { app in
            try await app.waitUntil("the volumes are listed") { $0.feature("volumes")["locations"].array.count == 3 }
            let locations = try await Self.rows(app, section: "locations")
            #expect(locations.compactMap { $0["title"].string } == ["Macintosh HD", "Backup Drive", "Samsung T7"])  // this Mac first, then by name
            #expect(locations.compactMap { $0["symbol"].string } == ["internaldrive", "externaldrive", "externaldrive"])

            // an eject button on the drives only — and a real button with a label for VoiceOver
            var els = try await app.elements()
            #expect(els.identifiers(withPrefix: "sidebar.eject:") == ["sidebar.eject:\(backup)", "sidebar.eject:\(t7)"])
            #expect(els.with(identifier: "sidebar.eject:\(t7)")?.label == "Eject Samsung T7")
            #expect(els.with(identifier: "sidebar.eject:\(t7)")?.role == "AXButton")
            #expect(els.identifiers(withPrefix: "sidebar:").contains("sidebar:/"))

            // the disk card: the volume the pane's folder is on, "120 GB available of 494 GB"
            let card = try await app.state().feature("volumes")["disk"]
            #expect(card["name"].string == "Macintosh HD" && card["path"].string == "/")
            let caption = els.text(identifier: "sidebar.disk-card.caption") ?? ""
            #expect(caption.contains(" available of "), "caption: \(caption)")
            #expect(caption == card["caption"].string)
            // the numbers are the disk's own ("available" = what the system counts as available for important usage)
            let disk = try URL(fileURLWithPath: env.fx.path).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
            #expect(card["total"].double == Double(disk.volumeTotalCapacity ?? -1))
            let available = card["available"].double ?? -1, expected = Double(disk.volumeAvailableCapacityForImportantUsage ?? -2)
            #expect(abs(available - expected) < 3_000_000_000, "available \(available) vs the disk's \(expected)")
            #expect(available > 0 && available < (card["total"].double ?? 0))
            #expect(els.text(identifier: "sidebar.disk-card.name") == "Macintosh HD")

            // clicking a drive opens it, highlights its row and the disk card follows the folder to that drive
            try await app.click(identifier: "sidebar:\(t7)")
            try await app.waitUntil("the drive opens") { $0.pane.path == t7 }
            #expect(try await app.state().pane.visibleNames == ["Photos"])
            #expect(try await Self.highlighted(app) == ["sidebar:\(t7)"])
            try await app.waitForText(identifier: "sidebar.disk-card.name", equals: "Samsung T7")

            // this Mac opens the root of the boot volume
            try await app.click(identifier: "sidebar:/")
            try await app.waitUntil("the boot volume opens") { $0.pane.path == "/" }
            #expect(try await Self.highlighted(app) == ["sidebar:/"])
            try await app.waitForText(identifier: "sidebar.disk-card.name", equals: "Macintosh HD")

            // plugging a drive in adds its row at once; unplugging takes it away
            try env.vols.mkdir("Camera Card")
            try await app.waitUntil("the new drive shows") { $0.feature("volumes")["locations"].array.count == 4 }
            els = try await app.elements()
            #expect(els.with(identifier: "sidebar.eject:\(env.vols.path("Camera Card"))") != nil)
            try env.vols.remove("Camera Card")
            try await app.waitUntil("the drive is gone") { $0.feature("volumes")["locations"].array.count == 3 }
            #expect(try await app.element(identifier: "sidebar:\(env.vols.path("Camera Card"))") == nil)
        }
    }

    @Test("Eject: the drive goes, a pane inside it moves home; a drive that is busy says so in plain words")
    func ejecting() async throws {
        let env = try Self.makeEnv(drives: ["Samsung T7/Photos": .folder, "Backup Drive/.busy": "x"])
        defer { env.cleanup() }
        let t7 = env.vols.path("Samsung T7"), backup = env.vols.path("Backup Drive")
        try await SuperExplorerApp.withApp(startPath: env.fx.path, home: env.home.path, env: env.volumesEnv) { app in
            try await app.waitUntil("the volumes are listed") { $0.feature("volumes")["locations"].array.count == 3 }

            // busy: a sheet explains, nothing is ejected, the row stays
            try await app.click(identifier: "sidebar.eject:\(backup)")
            try await app.waitUntil("the alert is up") { !$0.feature("sidebar")["alert"].isNull }
            let alert = try await Self.sidebar(app)["alert"]
            #expect(alert["title"].string == "“Backup Drive” couldn’t be ejected.")
            #expect(alert["detail"].string?.contains("One or more programs may be using it") == true)
            #expect(alert["buttons"].strings == ["OK"])
            #expect(try await app.command("sidebar.alert-default"))
            try await app.waitUntil("the alert is dismissed") { $0.feature("sidebar")["alert"].isNull }
            #expect(try await app.state().feature("volumes")["locations"].array.count == 3)

            // go into the drive, then eject it from the sidebar: the row goes and the pane leaves the drive
            try await app.click(identifier: "sidebar:\(t7)")
            try await app.waitUntil("inside the drive") { $0.pane.path == t7 }
            try await app.click(identifier: "sidebar.eject:\(t7)")
            try await app.waitUntil("the drive is gone from Locations") { $0.feature("volumes")["locations"].array.count == 2 }
            #expect(try await app.state().feature("volumes")["ejects"].strings == [backup, t7])
            try await app.waitUntil("the pane left the drive") { $0.pane.path == env.home.path }
            #expect(try await app.element(identifier: "sidebar:\(t7)") == nil)
            #expect(try await app.state().feature("sidebar")["alert"].isNull)
        }
    }

    @Test("File ▸ Eject (⌘E) ejects the drive the folder is on, and is dimmed on the boot volume")
    func ejectCommand() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        let t7 = env.vols.path("Samsung T7")
        try await SuperExplorerApp.withApp(startPath: env.fx.path, home: env.home.path, env: env.volumesEnv) { app in
            try await app.waitUntil("the volumes are listed") { $0.feature("volumes")["locations"].array.count == 2 }
            #expect(try await app.menu(["File", "Eject"], perform: false).enabled == false, "the working folder is on the boot volume")
            try await app.click(identifier: "sidebar:\(t7)")
            try await app.waitUntil("inside the drive") { $0.pane.path == t7 }
            let menu = try await app.menu(["File", "Eject"], perform: false)
            #expect(menu.enabled && menu.found)
            try await app.key("cmd+e")
            try await app.waitUntil("ejected") { $0.feature("volumes")["ejects"].strings == [t7] }
            try await app.waitUntil("the drive is gone") { $0.feature("volumes")["locations"].array.count == 1 }
        }
    }

    // MARK: Favorites

    @Test("Favorites start as the five Finder has, are not saved until you change them, and ⌃⌘T pins folders")
    func pinWithTheKeyboardAndTheMenu() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        let saved = URL(fileURLWithPath: env.userData.path("settings/favorites.json"))
        try await SuperExplorerApp.withApp(startPath: env.fx.path, home: env.home.path, userData: env.userData.path, env: env.volumesEnv) { app in
            let home = env.home
            #expect(try await Self.favoritePaths(app) == [home.path, home.path("Desktop"), home.path("Documents"), home.path("Downloads"), "/Applications"])
            #expect(try await Self.favoriteTitles(app) == [home.name, "Desktop", "Documents", "Downloads", "Applications"])
            #expect(try await app.state().feature("favorites")["isDefault"].bool == true)
            #expect(!FileManager.default.fileExists(atPath: saved.path), "defaults are shown, not saved")

            // nothing selected: ⌃⌘T pins the folder the pane shows
            let menu = try await app.menu(["File", "Add to Sidebar"], perform: false)
            #expect(menu.found && menu.enabled)
            #expect(try await app.key("ctrl+cmd+t") == "menu")
            try await app.waitUntil("the folder is pinned") { $0.feature("favorites")["items"].array.last?["path"].string == env.fx.path }
            #expect(try await Self.favoriteTitles(app).last == env.fx.name)
            #expect(try await app.state().feature("favorites")["isDefault"].bool == false)
            #expect(FileManager.default.fileExists(atPath: saved.path), "the first change writes the file")
            // it is pinned now: the menu item dims, nothing doubles
            #expect(try await app.menu(["File", "Add to Sidebar"], perform: false).enabled == false)
            try await app.key("ctrl+cmd+t")
            #expect(try await Self.favoritePaths(app).count == 6)
            // and the pane is in it, so its row is the highlighted one
            #expect(try await Self.highlighted(app) == ["sidebar:\(env.fx.path)"])

            // two selected folders go in together, in the order the list shows them
            try await app.click(identifier: "entry:\(env.fx.path("Alpha"))")
            try await app.click(identifier: "entry:\(env.fx.path("Beta"))", modifiers: [.cmd])
            try await app.waitUntil("two selected") { $0.pane.selectedNames == ["Alpha", "Beta"] }
            try await app.key("ctrl+cmd+t")
            try await app.waitUntil("both pinned") { $0.feature("favorites")["items"].array.count == 8 }
            #expect(try await Self.favoriteTitles(app).suffix(3) == [env.fx.name, "Alpha", "Beta"])

            // a file in the selection dims the item (Finder does the same) — and a menu click on a folder pins it
            try await app.click(identifier: "entry:\(env.fx.path("notes.md"))")
            try await app.click(identifier: "entry:\(env.fx.path("Gamma"))", modifiers: [.cmd])
            try await app.waitUntil("a folder and a file selected") { $0.pane.selectedNames == ["Gamma", "notes.md"] }
            #expect(try await app.menu(["File", "Add to Sidebar"], perform: false).enabled == false)
            try await app.click(identifier: "entry:\(env.fx.path("Gamma"))")
            try await app.waitUntil("Gamma alone") { $0.pane.selectedNames == ["Gamma"] }
            try await app.menu(["File", "Add to Sidebar"])
            try await app.waitUntil("Gamma pinned") { $0.feature("favorites")["items"].array.count == 9 }
            #expect(try await Self.favoriteTitles(app).last == "Gamma")

            // the file on disk lists what was pinned, in order
            let data = try Data(contentsOf: saved)
            let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            let items = (json?["items"] as? [[String: Any]]) ?? []
            #expect(items.compactMap { $0["path"] as? String }.suffix(4) == [env.fx.path, env.fx.path("Alpha"), env.fx.path("Beta"), env.fx.path("Gamma")])
            #expect(items.allSatisfy { $0["bookmark"] != nil }, "every pin carries a bookmark")

            // clicking a pin opens the folder; right-click ▸ Remove from Sidebar is on every pin (defaults too)
            try await app.click(identifier: "sidebar:\(env.fx.path("Beta"))")
            try await app.waitUntil("Beta opens") { $0.pane.path == env.fx.path("Beta") }
            #expect(try await Self.highlighted(app) == ["sidebar:\(env.fx.path("Beta"))"])
            let menus = try await Self.rows(app, section: "favorites").map { $0["menu"].strings }
            #expect(menus.allSatisfy { $0 == ["Remove from Sidebar"] })
            // remove: Beta is the folder the pane is in
            #expect(try await app.command("favorites.remove"))
            try await app.waitUntil("Beta is no longer pinned") { !(($0.feature("favorites")["items"].array.compactMap { $0["path"].string }).contains(env.fx.path("Beta"))) }
            #expect(try await app.state().pane.path == env.fx.path("Beta"), "removing a pin goes nowhere")
            #expect(try await app.command("favorites.remove") == false, "the folder is not pinned any more")
            try await app.screenshot("SB1-sidebar-favorites")
        }
    }

    @Test("A pin follows a renamed folder, dims when the folder is in the Trash, comes back when it is put back")
    func pinsFollowTheDisk() async throws {
        let env = try Self.makeEnv(["Alpha/inner.txt": "x", "Beta": .folder, "Gamma": .folder, ".Trash": .folder, "notes.md": "n"])
        defer { env.cleanup() }
        try await SuperExplorerApp.withApp(startPath: env.fx.path, home: env.home.path, userData: env.userData.path, env: env.volumesEnv) { app in
            for name in ["Alpha", "Beta", "Gamma"] {
                try await app.click(identifier: "entry:\(env.fx.path(name))")
                try await app.key("ctrl+cmd+t")
            }
            try await app.waitUntil("three pinned") { $0.feature("favorites")["items"].array.count == 8 }

            // renamed in a shell / the Finder: the pin is the same folder under its new name
            try env.fx.rename("Alpha", to: "Alpha renamed")
            try await app.waitUntil(timeout: 10, "the pin follows the rename") {
                $0.feature("favorites")["items"].array.contains { $0["title"].string == "Alpha renamed" && $0["missing"].bool == false }
            }
            #expect(!(try await Self.favoritePaths(app)).contains(env.fx.path("Alpha")))
            try await app.click(identifier: "sidebar:\(env.fx.path("Alpha renamed"))")
            try await app.waitUntil("the renamed folder opens") { $0.pane.path == env.fx.path("Alpha renamed") && $0.pane.visibleNames == ["inner.txt"] }

            // moved into another folder: still found
            try env.fx.mkdir("Archive")
            try env.fx.rename("Gamma", to: "Archive/Gamma")
            try await app.waitUntil(timeout: 10, "the pin follows the move") {
                $0.feature("favorites")["items"].array.contains { $0["path"].string == env.fx.path("Archive/Gamma") && $0["missing"].bool == false }
            }

            // in the Trash: dimmed, with no place to go
            try env.fx.rename("Beta", to: ".Trash/Beta")
            try await app.waitUntil(timeout: 10, "Beta is dimmed") {
                $0.feature("favorites")["items"].array.contains { $0["title"].string == "Beta" && $0["missing"].bool == true }
            }
            let dimmed = try await Self.rows(app, section: "favorites").filter { $0["dimmed"].bool == true }
            #expect(dimmed.compactMap { $0["title"].string } == ["Beta"])
            try await app.screenshot("SB1-sidebar-dimmed-pin")

            // clicking it offers to remove it; Cancel keeps it
            try await app.click(identifier: "sidebar:\(env.fx.path("Beta"))")
            try await app.waitUntil("the alert is up") { !$0.feature("sidebar")["alert"].isNull }
            let alert = try await Self.sidebar(app)["alert"]
            #expect(alert["title"].string == "“Beta” can’t be found.")
            #expect(alert["buttons"].strings == ["Remove from Sidebar", "Cancel"])
            #expect(try await app.state().pane.path == env.fx.path("Alpha renamed"), "a missing folder is not navigated to")
            #expect(try await app.command("sidebar.alert-cancel"))
            try await app.waitUntil("dismissed") { $0.feature("sidebar")["alert"].isNull }
            #expect(try await Self.favoriteTitles(app).contains("Beta"))

            // put back (⌘Z in the app, a shell here): the same pin is whole again
            try env.fx.rename(".Trash/Beta", to: "Beta")
            try await app.waitUntil(timeout: 10, "Beta is back") {
                $0.feature("favorites")["items"].array.contains { $0["title"].string == "Beta" && $0["missing"].bool == false }
            }

            // gone for good: the click offers, Remove from Sidebar removes
            try env.fx.remove("Beta")
            try await app.waitUntil(timeout: 10, "Beta is dimmed again") {
                $0.feature("favorites")["items"].array.contains { $0["title"].string == "Beta" && $0["missing"].bool == true }
            }
            try await app.click(identifier: "sidebar:\(env.fx.path("Beta"))")
            try await app.waitUntil("the alert is up") { !$0.feature("sidebar")["alert"].isNull }
            #expect(try await app.command("sidebar.alert-default"))
            try await app.waitUntil("the pin is removed") { !(try Self.titles($0).contains("Beta")) }
        }
    }

    static func titles(_ state: AppState) throws -> [String] { state.feature("favorites")["items"].array.compactMap { $0["title"].string } }

    @Test("Pins, their order and a collapsed section survive a relaunch")
    func relaunch() async throws {
        let env = try Self.makeEnv(["Alpha": .folder, "Beta": .folder, ".Trash": .folder])
        defer { env.cleanup() }
        var expected: [String] = []
        let first = try await SuperExplorerApp.launch(startPath: env.fx.path, home: env.home.path, userData: env.userData.path, env: env.volumesEnv)
        do {
            for name in ["Beta", "Alpha"] {
                try await first.click(identifier: "entry:\(env.fx.path(name))")
                try await first.key("ctrl+cmd+t")
            }
            try await first.waitUntil("pinned") { $0.feature("favorites")["items"].array.count == 7 }
            // Locations hides (the header's own Hide button), Favorites stays
            try await first.press(label: "Hide", role: "AXUnknown", index: 1)  // the header's own Hide (hover-only: a VoiceOver press)
            try await first.waitUntil("Locations is collapsed") { $0.feature("sidebar")["collapsed"].strings == ["locations"] }
            expected = try await Self.favoritePaths(first)
            #expect(try await first.elements().identifiers(withPrefix: "sidebar:").contains("sidebar:/") == false, "the collapsed rows are gone")
            // one pin goes to the Trash before quitting: it must come back dimmed
            try env.fx.rename("Alpha", to: ".Trash/Alpha")
            try await first.waitUntil(timeout: 10, "Alpha is dimmed") { $0.feature("favorites")["items"].array.contains { $0["title"].string == "Alpha" && $0["missing"].bool == true } }
        } catch {
            await first.quit()
            throw error
        }
        await first.quit()

        try await SuperExplorerApp.withApp(startPath: env.fx.path, home: env.home.path, userData: env.userData.path, env: env.volumesEnv) { app in
            #expect(try await Self.favoritePaths(app) == expected)
            #expect(try await app.state().feature("favorites")["isDefault"].bool == false)
            try await app.waitUntil("the pin in the Trash is dimmed") {
                let last = $0.feature("favorites")["items"].array.last
                return last?["title"].string == "Alpha" && last?["missing"].bool == true
            }
            #expect(try await Self.sidebar(app)["collapsed"].strings == ["locations"])
            let els = try await app.elements()
            #expect(els.identifiers(withPrefix: "sidebar:").contains("sidebar:/") == false)
            #expect(els.identifiers(withPrefix: "sidebar:").contains("sidebar:\(env.fx.path("Beta"))"))
            // and Show brings it back
            try await app.press(label: "Show", role: "AXUnknown", index: 0)
            try await app.waitUntil("Locations is open again") { $0.feature("sidebar")["collapsed"].strings.isEmpty }
            try await app.waitForElement("the Mac row is back") { $0.identifier == "sidebar:/" }
        }
    }

    @Test("Right-click ▸ Add to Sidebar is on a folder that is not pinned yet — not on a file, a mix, or a pinned folder")
    func contextMenu() async throws {
        let env = try Self.makeEnv()
        defer { env.cleanup() }
        try await SuperExplorerApp.withApp(startPath: env.fx.path, home: env.home.path, userData: env.userData.path, env: env.volumesEnv) { app in
            func menu(choosing title: String? = nil) async throws -> [String] {
                try Data((title.map { #"{"title": "\#($0)"}"# } ?? "{}").utf8).write(to: URL(fileURLWithPath: env.userData.path("e2e-context-menu.json")))
                _ = try await app.command("sidebar.e2e-context-menu")
                return try await app.state().feature("sidebar")["contextMenu"].strings
            }
            try await app.click(identifier: "entry:\(env.fx.path("Alpha"))")
            #expect(try await menu().contains("Add to Sidebar"))
            // a file, or a file among folders: Finder dims it, the menu leaves it out
            try await app.click(identifier: "entry:\(env.fx.path("notes.md"))")
            #expect(try await menu().contains("Add to Sidebar") == false)
            try await app.click(identifier: "entry:\(env.fx.path("Alpha"))", modifiers: [.cmd])
            try await app.waitUntil("two selected") { $0.pane.selectedNames.count == 2 }
            #expect(try await menu().contains("Add to Sidebar") == false)

            // choosing it pins the folder; the menu then no longer offers it
            try await app.click(identifier: "entry:\(env.fx.path("Alpha"))")
            try await app.waitUntil("Alpha alone") { $0.pane.selectedNames == ["Alpha"] }
            _ = try await menu(choosing: "Add to Sidebar")
            try await app.waitUntil("Alpha is pinned") { $0.feature("favorites")["items"].array.last?["path"].string == env.fx.path("Alpha") }
            #expect(try await menu().contains("Add to Sidebar") == false)
            #expect(try await app.state().pane.path == env.fx.path, "pinning goes nowhere")
        }
    }

    // MARK: the keyboard

    @Test("A click in the sidebar goes there and leaves the keys with the file list, like Finder")
    func sidebarClickKeepsKeysInTheList() async throws {
        let env = try Self.makeEnv(["Alpha/inner.txt": "x", "Beta": .folder, "notes.md": "# n"])
        defer { env.cleanup() }
        try await SuperExplorerApp.withApp(startPath: env.fx.path, home: env.home.path, userData: env.userData.path, env: env.volumesEnv) { app in
            try await app.click(identifier: "sidebar:\(env.home.path("Documents"))")
            try await app.waitUntil("Documents is open") { $0.pane.path == env.home.path("Documents") }
            try await app.click(identifier: "sidebar:\(env.home.path)")
            try await app.waitUntil("home is open") { $0.pane.path == env.home.path }
            // ↓ walks the files of the folder; it must not walk the sidebar to the next favourite (Desktop)
            try await app.key("down")
            try await app.waitUntil("the first folder of home is selected") { $0.pane.path == env.home.path && $0.pane.selectedNames == ["Desktop"] }
            #expect(try await Self.highlighted(app) == ["sidebar:\(env.home.path)"], "the sidebar still shows where the pane is")
        }
    }

    // MARK: how it looks

    @Test("The sidebar the way a user sees it, light and dark: pins, a pin that is gone, drives, the disk card")
    func screenshots() async throws {
        let tree: [String: Fixture.Node] = [
            "Invoices/2026-11.pdf": "x", "Reports": .folder, "Archive": .folder, ".Trash": .folder, "Old project": .folder,
            "notes.md": "# notes", "budget-2026.xlsx": .sized(18_000), "invoice-2026-11.pdf": .sized(184_000),
        ]
        for (appearance, name) in [(Appearance.light, "SB1-sidebar"), (.dark, "SB1-sidebar-dark")] {
            let env = try Self.makeEnv(tree, drives: ["Samsung T7/Photos": .folder, "Backup Drive": .folder])
            defer { env.cleanup() }
            try await SuperExplorerApp.withApp(
                startPath: env.fx.path, home: env.home.path, userData: env.userData.path, appearance: appearance, env: env.volumesEnv
            ) { app in
                try await app.waitUntil("the volumes are listed") { $0.feature("volumes")["locations"].array.count == 3 }
                // the folder the window shows is pinned first (nothing selected): its row is the highlighted one
                try await app.key("ctrl+cmd+t")
                try await app.waitUntil("the folder itself is pinned") { $0.feature("favorites")["items"].array.contains { $0["path"].string == env.fx.path } }
                for folder in ["Reports", "Archive", "Old project"] {
                    try await app.click(identifier: "entry:\(env.fx.path(folder))")
                    try await app.key("ctrl+cmd+t")
                    try await app.waitUntil("\(folder) pinned") { $0.feature("favorites")["items"].array.contains { $0["title"].string == folder } }
                }
                try env.fx.rename("Old project", to: ".Trash/Old project")  // a pin whose folder is gone
                try await app.waitUntil(timeout: 10, "the pin is dimmed") {
                    $0.feature("favorites")["items"].array.contains { $0["title"].string == "Old project" && $0["missing"].bool == true }
                }
                let caption = try await app.state().feature("volumes")["disk"]["caption"].string ?? ""
                try await app.waitForText(identifier: "sidebar.disk-card.caption", equals: caption)
                try await app.screenshot(name)
            }
        }
    }
}
