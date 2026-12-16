import E2EKit
import Foundation
import Testing

/// G2 — the open group's popover: at most four folders to a row, and a search box above them.
@Suite("G2 · Group popover grid and search", .serialized)
struct G2_GroupPopoverTests {
    typealias G = G1_GroupsTests

    static func bigGroupEnv() throws -> G.Env {
        var tree = G.tree
        for n in 1...14 { tree[String(format: "Folder %02d/x.txt", n)] = "x" }
        tree["Zebra/x.txt"] = "x"
        return G.Env(fx: try Fixture.make(tree), home: try Fixture.makeHome(), userData: try Fixture.make([:], prefix: "se-ud"))
    }

    @Test("Four tiles on a row, a search box that narrows the folders by name and brings them back, Esc clears it before it closes the popover")
    func gridAndSearch() async throws {
        let env = try Self.bigGroupEnv()
        defer { env.cleanup() }
        try await G.launch(env) { app in
            let names = (1...14).map { String(format: "Folder %02d", $0) } + ["Zebra"]
            try await G.select(app, env, names)
            try await app.key("ctrl+cmd+g")
            try await app.waitUntil("a group of 15") { $0.feature("groups")["groups"][0]["folders"].array.count == 15 }
            var pop = try await G.popover(app)
            _ = try await pop.waitForElement(identifier: "groups.search-field")

            // four to a row: the first row's tiles share a top edge, and there are exactly four of them
            let tiles = try await pop.elements().filter { $0.identifier.hasPrefix("groups.folder:") }
            let firstRow = tiles.filter { abs($0.frame.minY - (tiles.map(\.frame.minY).min() ?? 0)) < 2 }
            #expect(firstRow.count == 4, "tiles on the first row: \(firstRow.count)")
            #expect(try await app.screenshot("G2-group-popover") != nil)

            // a search narrows the grid by name (case ignored); no Add Folder tile while searching
            try await pop.click(identifier: "groups.search-field")
            try await pop.type("zeb")
            let found = try await Self.waitFolders(app, pop) { $0.count == 1 }
            #expect(found == ["groups.folder:\(env.path("Zebra"))"])
            #expect(try await pop.elements().contains { $0.identifier == "groups.add-folder" } == false)

            // nothing matches: a line says so
            try await pop.type("zzz")
            _ = try await pop.waitForElement(identifier: "groups.search-empty")

            // Esc clears the search first; the popover stays
            try await pop.key("escape")
            _ = try await Self.waitFolders(app, pop) { $0.count >= 4 }
            #expect(try await G.groups(app)["popover"]["windowNumber"].int != nil, "the popover is still open")
            pop = try await G.popover(app)
            _ = try await pop.waitForElement(identifier: "groups.add-folder")
        }
    }

    static func waitFolders(
        _ app: SuperExplorerApp, _ pop: SuperExplorerApp.OverlayWindow, until ok: ([String]) -> Bool
    ) async throws -> [String] {
        let deadline = Date().addingTimeInterval(5)
        while true {
            let ids = try await pop.elements().map(\.identifier).filter { $0.hasPrefix("groups.folder:") }
            if ok(ids) { return ids }
            if Date() > deadline { throw E2EError.timeout("the folders in the popover (5s), now \(ids.count)") }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
