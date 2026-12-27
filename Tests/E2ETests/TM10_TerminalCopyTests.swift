import AppKit
import E2EKit
import Foundation
import Testing

/// TM10 — selecting in a terminal never copies; ⌘C does, and so does ⌃C while something is selected (with nothing selected it
/// interrupts). A program that has the mouse selects by itself: ⌘C is handed to it. The clipboard is the test's own.
@Suite("TM10 · Copy out of a terminal", .serialized)
struct TerminalCopyE2ETests {
    private typealias T = TerminalPaneE2ETests

    private static func inTerminal(_ body: @Sendable (SuperExplorerApp, _ clipboard: @Sendable () -> String?) async throws -> Void) async throws {
        let home = try T.makeHome()
        defer { home.delete() }
        let name = "se.test.\(UUID().uuidString.prefix(8))"
        @Sendable func board() -> NSPasteboard { NSPasteboard(name: NSPasteboard.Name(name)) }
        defer { board().releaseGlobally() }
        board().clearContents()
        board().setString("before", forType: .string)
        var env = T.env
        env["SE_PASTEBOARD"] = name
        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, env: env) { app in
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "app")
            try await body(app) { board().string(forType: .string) }
        }
    }

    /// The middle of the word that starts screen row `row` (the driver's window coordinates).
    private static func point(_ app: SuperExplorerApp, onRowWith word: String) async throws -> CGPoint {
        let terminal = try await T.terminal(app)
        let screen = terminal["screen"].array.map { $0.string ?? "" }
        let row = try #require(screen.lastIndex { $0.hasPrefix(word) }, "\(screen)")
        let frame = try #require(try await app.element(identifier: "terminal.screen")).frame
        let rows = CGFloat(terminal["rows"].int ?? 1)
        return CGPoint(x: frame.minX + 24, y: frame.minY + (CGFloat(row) + 0.5) * (frame.height / rows))
    }

    @Test("a double-click and a drag select and copy nothing; ⌘C copies; ⌃C copies what is selected, then interrupts")
    func selectingDoesNotCopy() async throws {
        try await Self.inTerminal { app, clipboard in
            // a program that runs on without a word
            try await T.run(app, "clear; echo alpha-word; echo beta-word; sleep 600")
            try await T.waitForText(app, "\nbeta-word")
            let alpha = try await Self.point(app, onRowWith: "alpha-word")
            let beta = try await Self.point(app, onRowWith: "beta-word")

            try await app.click(x: alpha.x, y: alpha.y, count: 2)
            try await T.wait(app, "the word is selected") { $0["selection"].string?.hasPrefix("alpha") == true }
            #expect(clipboard() == "before", "a double-click copies nothing")
            let first = try #require(try await T.terminal(app)["selection"].string)
            try await app.key("cmd+c")
            #expect(clipboard() == first)

            // in fine steps, as a hand does: the selection starts where the first movement is
            try await app.drag(fromX: beta.x - 20, fromY: beta.y, toX: beta.x + 200, toY: beta.y, steps: 80)
            try await T.wait(app, "the line is selected") { $0["selection"].string?.contains("beta") == true }
            #expect(clipboard() == first, "a drag copies nothing")
            let second = try #require(try await T.terminal(app)["selection"].string)

            // ⌃C: copied, the selection is gone, the program still runs — and the next one ends it
            try await app.key("ctrl+c")
            try await T.wait(app, "copied and let go") { $0["selection"].string == "" }
            #expect(clipboard() == second)
            #expect(try await T.terminal(app)["busy"].string?.contains("sleep") == true, "the program was not interrupted")
            try await app.key("ctrl+c")
            try await T.wait(app, "interrupted") { $0["busy"].string == "" }
            #expect(clipboard() == second, "an interrupt copies nothing")
        }
    }

    @Test("what is selected stays selected while a program prints, so ⌘C copies it; written over, it is let go (TM11)")
    func selectionLivesThroughOutput() async throws {
        try await Self.inTerminal { app, clipboard in
            let folder = try #require(try await T.terminal(app)["folder"].string)
            func say(_ name: String) { FileManager.default.createFile(atPath: folder + "/" + name, contents: nil) }
            // prints two lines when told to, then writes over the first word
            try await T.run(
                app,
                "clear; echo alpha-word; echo ready-77; until [ -e go ]; do sleep 0.1; done; echo log-1; echo log-2; until [ -e over ]; do sleep 0.1; done; printf '\\033[HOTHER-text\\033[9;1Hdone-77\\n'; sleep 600")
            try await T.waitForText(app, "\nready-77")
            let alpha = try await Self.point(app, onRowWith: "alpha-word")
            try await app.click(x: alpha.x, y: alpha.y, count: 2)
            try await T.wait(app, "the word is selected") { $0["selection"].string?.hasPrefix("alpha") == true }
            let word = try #require(try await T.terminal(app)["selection"].string)

            say("go")
            try await T.waitForText(app, "\nlog-2")
            #expect(try await T.terminal(app)["selection"].string == word, "two lines were printed: still selected")
            try await app.key("cmd+c")
            #expect(clipboard() == word)

            say("over")
            try await T.waitForText(app, "\ndone-77")
            #expect(try await T.terminal(app)["selection"].string == "", "another text stands there now")
            #expect(clipboard() == word)
        }
    }

    @Test("⌘C is handed to a program that has the mouse and reads the keys, and to no other")
    func programCopiesItsOwn() async throws {
        try await Self.inTerminal { app, clipboard in
            // it has the mouse, but would take the key for typed text: sent nothing, and Copy is dimmed
            try await T.run(app, "clear; printf '\\033[?1002h\\033[?1006h\\nmouse-77\\n'; cat -v")
            try await T.waitForText(app, "\nmouse-77")
            #expect(try await app.menu(["Edit", "Copy"], perform: false).enabled == false)
            try await app.key("cmd+c")
            #expect(try await T.terminal(app)["programCopies"].int == 0)
            try await app.key("ctrl+c")
            try await T.wait(app, "interrupted") { $0["busy"].string == "" }

            // as Claude Code asks for it: the mouse and the keyboard protocol
            try await T.run(app, "clear; printf '\\033[?1002h\\033[?1006h\\033[>5u\\nkeys-77\\n'; cat -v")
            try await T.waitForText(app, "\nkeys-77")
            let word = try await Self.point(app, onRowWith: "keys-77")
            try await app.click(x: word.x, y: word.y, count: 2)
            try await T.waitForText(app, "^[[<0;")
            #expect(try await T.terminal(app)["selection"].string == "", "the click is the program's")
            #expect(try await app.menu(["Edit", "Copy"], perform: false).enabled == true)
            try await app.key("cmd+c")
            try await T.waitForText(app, "^[[99;9u")
            #expect(try await T.terminal(app)["programCopies"].int == 1)
            #expect(clipboard() == "before", "what the program copies is the program's to write")
        }
    }
}
