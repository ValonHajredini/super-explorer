import AppKit
import E2EKit
import Foundation
import Testing

/// X1 — New Window from a window that fills the screen is a window you can see, the sidebar says how much memory the app uses, and
/// the button beside it opens the terminal.
@Suite("X1 · New windows, memory and the terminal button", .serialized)
struct X1_WindowsMemoryTerminalTests {
    @Test("⌘N from a window that fills the screen opens a smaller window over it")
    func newWindowOverAFullOne() async throws {
        let home = try TerminalPaneE2ETests.makeHome()
        defer { home.delete() }

        try await SuperExplorerApp.withApp(startPath: home.path, home: home.path) { app in
            let screen = await MainActor.run { NSScreen.screens[0].visibleFrame }
            let full = try await app.setFrame(screen)
            #expect(try await app.key("cmd+n") == "menu")
            try await app.waitUntil("a second window") { $0.windows.count == 2 }
            let new = try await app.state().windows[1].frame
            #expect(new.width < full.width && new.height < full.height, "it does not cover the first one: \(new) in \(full)")
            #expect(new.minX > full.minX && new.maxX < full.maxX, "and lies inside it")
        }
    }

    @Test("the sidebar shows the app's memory, and the button beside it opens a terminal in the folder")
    func memoryAndTerminalButton() async throws {
        let home = try TerminalPaneE2ETests.makeHome()
        defer { home.delete() }

        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: TerminalPaneE2ETests.env) { app in
            try await app.waitUntil("the memory figure") { $0.feature("app-memory")["bytes"].int ?? 0 > 10_000_000 }
            let elements = try await app.elements()
            let row = try #require(elements.first { $0.identifier == "sidebar.app-memory" })
            #expect((row.label + row.value).contains("Memory:"), "\(row)")
            let button = try #require(elements.first { $0.identifier == "sidebar.terminal" })
            #expect(button.frame.minX > row.frame.minX && abs(button.frame.midY - row.frame.midY) < 6, "on the same line, after the figure")

            try await app.click(identifier: "sidebar.terminal")
            try await TerminalPaneE2ETests.wait(app, "a shell in the folder", timeout: 15) {
                $0["running"].bool == true && ($0["folder"].string ?? "").hasSuffix("Projects/app")
            }
            try await app.screenshot("X1-memory-and-terminal-button")
        }
    }
}
