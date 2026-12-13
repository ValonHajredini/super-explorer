import E2EKit
import Foundation
import Testing

/// X10 — a folder taken over from Finder opens where Finder's window was, at its size, and Finder's window is closed only once ours
/// is on screen: the window seems to turn into Super Explorer. Before, Finder's window (920 × 436, say) faded first and ours opened
/// ~0.2 s later at 1,400 × 700 somewhere else — "a small window opens, then it grows". The fake Finder of X8 says where its window is
/// (`"frame"`, AppKit coordinates); that ours lands ABOVE Finder's real window, and with no zoom, is a hand check (CLAUDE.md, X10).
@Suite("X10 · A taken folder opens in Finder's window's place", .serialized)
struct X10_WindowInFindersPlaceTests {
    static let tree: [String: Fixture.Node] = ["Alpha/a.txt": "a", "Beta/b.txt": "b", "Gamma/c.txt": "c", "notes.txt": "notes"]

    static func frame(_ rect: CGRect) -> [String: Double] {
        ["x": rect.minX, "y": rect.minY, "width": rect.width, "height": rect.height]
    }

    /// The window that shows `path` (its selected tab's folder).
    static func window(showing path: String, in state: AppState) -> WindowSnapshot? {
        state.windows.first { $0.activeTab?.activePane?.path == path }
    }

    @Test("The folder opens at exactly the frame of Finder's window; a Finder window smaller than our smallest one grows from its top-left corner; no frame = cascaded as before")
    func opensInFindersPlace() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try X8_DesktopTakeoverTests.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            try await X8_DesktopTakeoverTests.fake(app, userData, [["op": "front", "value": true]])
            try await app.waitUntil("the watch began") { X8_DesktopTakeoverTests.takeover($0)["watching"].bool == true }
            try await X8_DesktopTakeoverTests.quietMoment(1500)
            // Finder's window, on the screen of our first window: Finder's usual 920 × 436
            let first = try #require(try await app.state().windows.first).frame
            let finder = CGRect(x: first.minX + 60, y: first.maxY - 120 - 436, width: 920, height: 436)
            try await X8_DesktopTakeoverTests.fake(app, userData, [
                ["op": "open", "id": 801, "path": fx.path("Alpha") + "/", "frame": Self.frame(finder)],
            ])
            try await app.waitUntil("Alpha opened and Finder's window was closed") {
                X8_DesktopTakeoverTests.closed($0) == [801] && Self.window(showing: fx.path("Alpha"), in: $0) != nil
            }
            let alpha = try #require(Self.window(showing: fx.path("Alpha"), in: try await app.state()))
            #expect(alpha.frame == finder, "the window takes the place of Finder's, at its size: \(alpha.frame)")
            #expect(alpha.isFocused)
            try await app.screenshot("X10-window-in-finders-place")

            // a Finder window smaller than our smallest window (640 × 400): it grows down and to the right, the title bar stays put
            try await X8_DesktopTakeoverTests.quietMoment(1600)
            let small = CGRect(x: first.minX + 200, y: first.maxY - 80 - 300, width: 500, height: 300)
            try await X8_DesktopTakeoverTests.fake(app, userData, [
                ["op": "open", "id": 802, "path": fx.path("Beta") + "/", "frame": Self.frame(small)],
            ])
            try await app.waitUntil("Beta opened") {
                X8_DesktopTakeoverTests.closed($0) == [801, 802] && Self.window(showing: fx.path("Beta"), in: $0) != nil
            }
            let beta = try #require(Self.window(showing: fx.path("Beta"), in: try await app.state())).frame
            #expect(beta == CGRect(x: small.minX, y: small.maxY - 400, width: 640, height: 400), "grown from its top-left corner: \(beta)")

            // the window server and Finder say nothing about where the window is: cascaded from the front window, as before X10
            try await X8_DesktopTakeoverTests.quietMoment(1600)
            try await X8_DesktopTakeoverTests.fake(app, userData, [["op": "open", "id": 803, "path": fx.path("Gamma") + "/"]])
            try await app.waitUntil("Gamma opened") {
                X8_DesktopTakeoverTests.closed($0) == [801, 802, 803] && Self.window(showing: fx.path("Gamma"), in: $0) != nil
            }
            let gamma = try #require(Self.window(showing: fx.path("Gamma"), in: try await app.state())).frame
            #expect(gamma.minX == beta.minX + 22 && gamma.maxY == beta.maxY - 22 && gamma.size == beta.size, "cascaded from Beta's: \(gamma)")
            #expect(try await app.state().windows.count == 4)
        }
    }

    @Test("Finder's window is closed only once Super Explorer's window is open (it fades out underneath, there is no gap)")
    func findersWindowClosesAfterOurs() async throws {
        let fx = try Fixture.make(Self.tree)
        let userData = try X8_DesktopTakeoverTests.makeUserData(enabled: true)
        defer { fx.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: userData.path) { app in
            // a quick Finder (every Apple event 5 ms): with the close sent first (X9), it was closed long before our window existed
            try await X8_DesktopTakeoverTests.fake(app, userData, [["op": "delay", "ms": 5], ["op": "front", "value": true]])
            try await app.waitUntil("the watch began") { X8_DesktopTakeoverTests.takeover($0)["watching"].bool == true }
            try await X8_DesktopTakeoverTests.quietMoment(1500)
            for (id, folder) in [(811, "Alpha"), (812, "Beta")] {
                let before = try await app.state().windows.count
                try await X8_DesktopTakeoverTests.fake(app, userData, [["op": "open", "id": id, "path": fx.path(folder) + "/"]])
                // look as often as the driver can: the moment Finder's window is gone, ours must be there already
                try await app.waitUntil(interval: 0.005, "Finder's window \(id) was closed") { X8_DesktopTakeoverTests.closed($0).contains(id) }
                let state = try await app.state()
                #expect(state.windows.count == before + 1, "\(folder)'s window was open when Finder's closed")
                #expect(Self.window(showing: fx.path(folder), in: state) != nil)
                try await X8_DesktopTakeoverTests.quietMoment(1600)
            }
        }
    }
}
