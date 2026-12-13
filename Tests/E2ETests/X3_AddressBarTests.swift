import E2EKit
import Foundation
import Testing

/// X3 — The address bar in the toolbar, as the artboards draw it.
@Suite("X3 · Address bar", .serialized)
struct X3_AddressBarTests {
    @Test("The path is in the toolbar with the ⌘L hint; hiding the path bar brings the title back")
    func addressBar() async throws {
        let home = try Fixture.makeHome(["Projects/app/README.md": "# app"])
        defer { home.delete() }
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path) { app in
            try await app.setFrame(CGRect(x: 40, y: 200, width: 2000, height: 700))
            try await app.waitForElement("the hint") { $0.identifier == "pathbar.hint" }
            let els = try await app.elements()
            let bar = try #require(els.with(identifier: "pathbar"))
            let up = try #require(els.with(identifier: "toolbar.go.enclosing"))
            #expect(bar.frame.maxY <= N1_PathBarTests.toolbarHeight && bar.frame.minX >= up.frame.maxX, "in the toolbar, after the arrows: \(bar.frame)")
            #expect(bar.frame.width > 500, "it takes the room there is: \(bar.frame)")
            try await app.screenshot("X3-address-bar")

            // a wide window: the bar stretches over the toolbar (not just over its crumbs) and the search field stays a field
            let wide = try await app.setFrame(CGRect(x: 0, y: 200, width: 2600, height: 700))
            if wide.width >= 2600 {
                try await app.waitUntil("wide") { $0.focusedWindow?.width ?? 0 >= 2600 }
                try await app.waitForElement("the search field") { $0.identifier == "search.field" && $0.frame.width > 250 }
                let stretched = try #require(try await app.element(identifier: "pathbar")).frame
                #expect(stretched.width > 1100, "\(stretched)")
            }
            try await app.setFrame(CGRect(x: 40, y: 200, width: 2000, height: 700))
            try await app.waitForElement("the bar at 2000") { $0.identifier == "pathbar" && $0.frame.width < 1250 }

            // editing is in place: a click on the folder you are in, or on the empty part of the bar — no sheet
            let current = try await N1_PathBarTests.crumb(app, "app")
            try await app.click(x: current.frame.midX, y: current.frame.midY)
            try await app.waitUntil("a field, in place") { $0.feature("pathbar")["editing"].bool == true }
            #expect(try await app.state().feature("navigation")["goToFolderOpen"].bool == false)
            try await app.key("escape")
            try await app.waitUntil("crumbs again") { $0.feature("pathbar")["editing"].bool == false }
            try await app.click(x: bar.frame.maxX - 60, y: bar.frame.midY)
            try await app.waitUntil("a click on the hint edits too") { $0.feature("pathbar")["editing"].bool == true }
            try await app.key("escape")
            try await app.waitUntil("crumbs") { $0.feature("pathbar")["editing"].bool == false }

            try await app.menu(["View", "Show Path Bar"])
            try await app.waitUntil("hidden") { $0.feature("pathbar")["visible"].bool == false }
            // (the title takes the bar's place; the driver does not list window titles, so: the bar is out of the toolbar)
            let deadline = Date().addingTimeInterval(5)
            while try await app.element(identifier: "pathbar") != nil, Date() < deadline { try await Task.sleep(for: .milliseconds(60)) }
            #expect(try await app.element(identifier: "pathbar") == nil)
            try await app.menu(["View", "Show Path Bar"])
            try await app.waitForElement("the bar again") { $0.identifier == "pathbar" }
        }
    }

    @Test("A folder inside your home shows the whole path from the disk, not from your home")
    func crumbsStartAtTheDisk() async throws {
        // (the real home: `NSPathControl` shortens that one only. Nothing is written and no picture is taken.)
        try await SuperExplorerApp.withApp(startPath: NSHomeDirectory()) { app in
            let crumbs = try await app.state().feature("pathbar")["crumbs"].strings
            #expect(Array(crumbs.prefix(2)) == ["Macintosh HD", "Users"] && crumbs.count == 3, "\(crumbs.count) crumbs")
        }
    }
}
