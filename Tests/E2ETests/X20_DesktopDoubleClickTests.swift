import E2EKit
import Foundation
import Testing

/// X20 — double-click a folder on the Desktop: it opens here and Finder opens nothing. Under `SE_E2E=1` there is no event tap and no
/// permission: the test says what was double-clicked (`finder-takeover.e2e`, op `desktop-click`), the rules and the opening are the app's.
/// By hand: the real click, Finder opening no window and starting no rename (see CLAUDE.md, X20).
@Suite("X20 · Desktop folders open without Finder's window", .serialized)
struct X20_DesktopDoubleClickTests {
    typealias X8 = X8_DesktopTakeoverTests

    @Test("Allowed: the folder opens in a window of its own and Finder is not involved. ⌥, files and apps stay with Finder")
    func opensDirectly() async throws {
        let fx = try Fixture.make(["Alpha/a.txt": "a", "Beta/b.txt": "b", "Tool.app/Contents/x": "x", "notes.txt": "notes"])
        let userData = try X8.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            // not allowed yet: the click is Finder's
            try await X8.fake(app, userData, [["op": "desktop-click", "path": fx.path("Alpha")]])
            let before = try await app.state()
            #expect(X8.takeover(before)["catchesDesktopClicks"].bool == false && X8.takeover(before)["desktopClicks"]["passed"].int == 1)

            try await X8.fake(app, userData, [["op": "accessibility", "value": "allowed"], ["op": "desktop-click", "path": fx.path("Alpha")]])
            try await app.waitUntil("Alpha opened in a window of its own") { X8.shown($0).contains(fx.path("Alpha")) }
            let opened = try await app.state()
            #expect(opened.windows.count == 2 && X8.tabPaths(opened) == [fx.path("Alpha")])
            #expect(X8.closed(opened).isEmpty && X8.takeover(opened)["fake"]["targetCalls"].int == 0, "Finder was asked nothing")

            // what stays with Finder
            try await X8.fake(app, userData, [
                ["op": "desktop-click", "path": fx.path("Beta"), "option": true], ["op": "desktop-click", "path": fx.path("notes.txt")],
                ["op": "desktop-click", "path": fx.path("Tool.app")],
            ])
            try await app.waitUntil("three clicks were left to Finder") { X8.takeover($0)["desktopClicks"]["passed"].int == 4 }
            #expect(try await app.state().windows.count == 2)

            // a folder a window already shows comes forward; no second window
            try await Task.sleep(for: .milliseconds(1600))   // past the double-open guard
            try await X8.fake(app, userData, [["op": "desktop-click", "path": fx.path("Alpha")]])
            try await app.waitUntil("the second double-click was taken") { X8.takeover($0)["desktopOpened"].array.count == 2 }
            try await X8.quietMoment()
            #expect(try await app.state().windows.count == 2)

            // the permission is withdrawn: Finder gets its clicks back at once
            try await X8.fake(app, userData, [["op": "accessibility", "value": "denied"], ["op": "desktop-click", "path": fx.path("Beta")]])
            let after = try await app.state()
            #expect(X8.takeover(after)["desktopClicks"]["running"].bool == false && X8.takeover(after)["desktopClicks"]["passed"].int == 5)
        }
    }

    @Test("A folder that cannot be opened here goes back to Finder")
    func givesBack() async throws {
        let fx = try Fixture.make(["Alpha/a.txt": "a"])
        let userData = try X8.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            try await X8.fake(app, userData, [["op": "accessibility", "value": "allowed"], ["op": "desktop-click", "path": fx.path("Gone")]])
            try await app.waitUntil("Finder gets it") { X8.takeover($0)["leftInFinder"].int == 1 }
            let state = try await app.state()
            #expect(state.windows.count == 1 && X8.takeover(state)["expected"].array.count == 1, "its window will not be taken")
        }
    }

    @Test("Settings: the button asks for the permission and goes away once it is given; unticking the box stops everything")
    func settings() async throws {
        let fx = try Fixture.make(["Alpha/a.txt": "a"])
        let userData = try X8.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            let settings = try await X8.openSettings(app)
            #expect(X8.takeover(try await app.state())["desktopClicks"]["asks"].int == 0, "nothing is asked unasked")
            try await settings.waitForElement(identifier: "settings.finder-takeover.direct")
            try await settings.screenshot("X20-settings-direct")
            try await settings.click(identifier: "settings.finder-takeover.direct")
            try await app.waitUntil("macOS is asked") { X8.takeover($0)["desktopClicks"]["asks"].int == 1 }

            try await X8.fake(app, userData, [["op": "accessibility", "value": "allowed"]])
            try await app.waitUntil("double-clicks are caught") { X8.takeover($0)["catchesDesktopClicks"].bool == true }
            let deadline = Date().addingTimeInterval(5)
            while try await settings.elements().contains(where: { $0.identifier == "settings.finder-takeover.direct" }) {
                if Date() > deadline { throw E2EError.timeout("the button did not go away") }
                try await Task.sleep(for: .milliseconds(50))
            }
            try await settings.click(identifier: "settings.finder-takeover")
            try await app.waitUntil("off") { X8.takeover($0)["desktopClicks"]["running"].bool == false && X8.takeover($0)["enabled"].bool == false }
        }
    }
}
