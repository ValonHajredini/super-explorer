import E2EKit
import Foundation
import Testing

/// X2 — Choosing a folder in the window title's menu goes there in this window (it used to open the Finder).
@Suite("X2 · The title's menu navigates", .serialized)
struct X2_TitleMenuTests {
    @Test("The title menu lists the folder and its parents, and a choice opens in the window")
    func titleMenuNavigates() async throws {
        let fx = try Fixture.make(["Alpha/Inner/note.txt": "n"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("Alpha/Inner")) { app in
            var state = try await app.state()
            let titles = state.feature("navigation")["titleMenu"].array.compactMap(\.string)
            #expect(Array(titles.prefix(3)) == ["Inner", "Alpha", fx.name], "\(titles)")
            #expect(titles.last == "Macintosh HD", "\(titles)")

            try await app.command("navigation.test.title-menu-parent")
            try await app.waitUntil("in Alpha, the folder we came from selected") {
                $0.pane.path == fx.path("Alpha") && $0.pane.selectedNames == ["Inner"]
            }
            state = try await app.state()
            #expect(state.windows.count == 1 && state.focusedWindow?.title == "Alpha")

            try await app.command("navigation.test.title-menu-top")
            try await app.waitUntil("at the top of the disk") { $0.pane.path == "/" }
            try await app.key("cmd+[")
            try await app.waitUntil("Back returns") { $0.pane.path == fx.path("Alpha") }
        }
    }
}
