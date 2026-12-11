import E2EKit
import Foundation
import Testing

/// SB1's two drags — a folder dragged INTO Favorites and a favourite dragged to a new place — through the sidebar's real
/// outline view. A test cannot start a native drag session, so `sidebar.e2e-drag` (e2e only, `SidebarE2EDrag`) makes the
/// calls AppKit makes during one — `validateDrop` at a position, then `acceptDrop` — on SwiftUI's own data source for the
/// list: what is checked is that the real `onInsert` / `onMove` wiring accepts the drop and pins / reorders.
@Suite("SB1 · Sidebar drags")
struct SidebarDragTests {
    static func drag(_ app: SuperExplorerApp, userData: Fixture, _ json: String) async throws -> JSONValue {
        try json.write(toFile: userData.path("e2e-sidebar-drag.json"), atomically: true, encoding: .utf8)
        #expect(try await app.command("sidebar.e2e-drag"))
        return try await app.state().feature("sidebar")["e2eDrag"]
    }

    static func urls(_ paths: [String]) -> String { paths.map { "\"\($0)\"" }.joined(separator: ",") }

    @Test("Drop folders between Favorites to pin them; reorder by dragging; nothing is moved on disk")
    func pinAndReorderByDragging() async throws {
        let env = try SidebarTests.makeEnv(["Alpha/inner.txt": "x", "Beta": .folder, "Gamma": .folder, "Delta": .folder, "notes.md": "# n"])
        defer { env.cleanup() }
        let home = env.home
        try await SuperExplorerApp.withApp(startPath: env.fx.path, home: home.path, userData: env.userData.path, env: env.volumesEnv) { app in
            let defaults = [home.name, "Desktop", "Documents", "Downloads", "Applications"]
            #expect(try await SidebarTests.favoriteTitles(app) == defaults)

            // one folder between Desktop and Documents: it goes exactly there, and stays where it was on disk
            var outcome = try await Self.drag(app, userData: env.userData, #"{"section":"favorites","index":2,"urls":["\#(env.fx.path("Alpha"))"]}"#)
            #expect(outcome["accepted"].bool == true, "\(outcome)")
            try await app.waitUntil("Alpha is pinned") { (try? SidebarDragTests.titles($0)) == [home.name, "Desktop", "Alpha", "Documents", "Downloads", "Applications"] }
            #expect(FileManager.default.fileExists(atPath: env.fx.path("Alpha/inner.txt")), "pinning moves nothing")
            #expect(try await app.state().feature("favorites")["isDefault"].bool == false)

            // several at once, at the top; the file among them is left out
            outcome = try await Self.drag(
                app, userData: env.userData,
                #"{"section":"favorites","index":0,"urls":[\#(Self.urls([env.fx.path("Beta"), env.fx.path("notes.md"), env.fx.path("Gamma")]))]}"#)
            #expect(outcome["accepted"].bool == true)
            try await app.waitUntil("Beta and Gamma are pinned") {
                (try? SidebarDragTests.titles($0)) == ["Beta", "Gamma", home.name, "Desktop", "Alpha", "Documents", "Downloads", "Applications"]
            }

            // a folder that is pinned already, and a lone file, pin nothing
            outcome = try await Self.drag(app, userData: env.userData, #"{"section":"favorites","index":3,"urls":["\#(env.fx.path("Alpha"))"]}"#)
            outcome = try await Self.drag(app, userData: env.userData, #"{"section":"favorites","index":3,"urls":["\#(env.fx.path("notes.md"))"]}"#)
            #expect(try await app.state().feature("favorites")["items"].array.count == 8)

            // the end of the list
            _ = try await Self.drag(app, userData: env.userData, #"{"section":"favorites","index":8,"urls":["\#(env.fx.path("Delta"))"]}"#)
            try await app.waitUntil("Delta is last") { (try? SidebarDragTests.titles($0))?.last == "Delta" }
            #expect(try await SidebarTests.favoriteTitles(app) == ["Beta", "Gamma", home.name, "Desktop", "Alpha", "Documents", "Downloads", "Applications", "Delta"])
            #expect(try FileManager.default.contentsOfDirectory(atPath: env.fx.path).sorted() == ["Alpha", "Beta", "Delta", "Gamma", "notes.md"], "nothing was moved or copied")

            // reorder: Delta to the top, then Alpha down to just before Downloads, then two rows together to the end
            outcome = try await Self.drag(app, userData: env.userData, #"{"section":"favorites","index":0,"move":[8]}"#)
            #expect(outcome["accepted"].bool == true, "\(outcome)")
            try await app.waitUntil("Delta moved to the top") { (try? SidebarDragTests.titles($0))?.first == "Delta" }
            #expect(try await SidebarTests.favoriteTitles(app) == ["Delta", "Beta", "Gamma", home.name, "Desktop", "Alpha", "Documents", "Downloads", "Applications"])
            outcome = try await Self.drag(app, userData: env.userData, #"{"section":"favorites","index":7,"move":[5]}"#)
            #expect(outcome["accepted"].bool == true, "\(outcome)")
            try await app.waitUntil("Alpha moved down") { (try? SidebarDragTests.titles($0))?[5] == "Documents" }
            #expect(try await SidebarTests.favoriteTitles(app) == ["Delta", "Beta", "Gamma", home.name, "Desktop", "Documents", "Alpha", "Downloads", "Applications"])
            // dropped where it already is: nothing changes
            outcome = try await Self.drag(app, userData: env.userData, #"{"section":"favorites","index":1,"move":[0]}"#)
            #expect(try await SidebarTests.favoriteTitles(app) == ["Delta", "Beta", "Gamma", home.name, "Desktop", "Documents", "Alpha", "Downloads", "Applications"])

            // the order is what was saved
            let data = try Data(contentsOf: URL(fileURLWithPath: env.userData.path("settings/favorites.json")))
            let saved = ((try JSONSerialization.jsonObject(with: data) as? [String: Any])?["items"] as? [[String: Any]])?.compactMap { $0["path"] as? String }
            #expect(saved == [env.fx.path("Delta"), env.fx.path("Beta"), env.fx.path("Gamma"), home.path, home.path("Desktop"), home.path("Documents"), env.fx.path("Alpha"), home.path("Downloads"), "/Applications"])

            // Locations take neither pins nor reorders
            outcome = try await Self.drag(app, userData: env.userData, #"{"section":"locations","index":1,"urls":["\#(env.fx.path("Beta"))"]}"#)
            #expect(outcome["accepted"].bool != true, "Locations is not a place to pin folders: \(outcome)")
            #expect(try await app.state().feature("favorites")["items"].array.count == 9)
        }
    }

    @Test("With every favourite removed the section still says where to drop, and a drop on it pins")
    func emptyFavorites() async throws {
        let env = try SidebarTests.makeEnv(["Alpha": .folder, "Beta": .folder])
        defer { env.cleanup() }
        // somebody removed every favourite: an empty saved list is an answer, not "never changed" (which would show the defaults)
        try env.userData.write("settings/favorites.json", #"{"items": []}"#)
        try await SuperExplorerApp.withApp(startPath: env.fx.path, home: env.home.path, userData: env.userData.path, env: env.volumesEnv) { app in
            #expect(try await app.state().feature("favorites")["items"].array.isEmpty)
            let hint = try await app.waitForElement("the hint") { $0.identifier == "sidebar.empty:favorites" }
            #expect(hint.text == "Drag folders here")

            // a drop on the hint (the one row there is) pins at the start
            let outcome = try await Self.drag(app, userData: env.userData, #"{"section":"favorites","index":0,"urls":["\#(env.fx.path("Beta"))"]}"#)
            #expect(outcome["accepted"].bool == true, "\(outcome)")
            try await app.waitUntil("Beta is pinned") { (try? SidebarDragTests.titles($0)) == ["Beta"] }
            #expect(try await app.element(identifier: "sidebar.empty:favorites") == nil, "the hint goes once there is a pin")
        }
    }

    static func titles(_ state: AppState) throws -> [String] { state.feature("favorites")["items"].array.compactMap { $0["title"].string } }
}
