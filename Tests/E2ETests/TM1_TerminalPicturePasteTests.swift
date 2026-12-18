import AppKit
import E2EKit
import Foundation
import Testing

/// ⌘V in a terminal with nothing but a picture on the clipboard (a screenshot): there is nothing to type, so the program is told
/// that a paste happened — an empty bracketed paste — and takes the picture from the clipboard itself (Claude Code attaches it,
/// as it does for its own ⌃V). The clipboard is the test's own (`SE_PASTEBOARD`), never the developer's.
@Suite("TM1 · ⌘V with a picture on the clipboard", .serialized)
struct TerminalPicturePasteTests {
    private typealias T = TerminalPaneE2ETests

    @Test("⌘V with only a picture copied sends an empty bracketed paste; a program that asked for none is sent nothing")
    func picturePaste() async throws {
        let home = try T.makeHome()
        let userData = try N2_TabsAndWindowsTests.makeUserData()
        defer { home.delete(); try? FileManager.default.removeItem(at: userData) }
        let name = "se.test.\(UUID().uuidString.prefix(8))"
        @Sendable func pasteboard() -> NSPasteboard { NSPasteboard(name: NSPasteboard.Name(name)) }
        defer { pasteboard().releaseGlobally() }
        var env = T.env
        env["SE_PASTEBOARD"] = name

        try await SuperExplorerApp.withApp(startPath: home.path("Projects/app"), home: home.path, userData: userData.path, env: env) { app in
            try await app.key("ctrl+`")
            try await T.waitForPrompt(app, "app")

            // only a picture: what a screenshot to the clipboard leaves there
            let board = pasteboard()
            board.clearContents()
            #expect(board.setData(try Self.png(), forType: .png))

            // a program that takes bracketed pastes and shows every byte it is sent
            try await app.type("printf '\\033[?2004hready-77\\n'; cat -v")
            try await app.key("return")
            try await T.waitForText(app, "\nready-77")
            try await app.key("cmd+v")
            try await T.waitForText(app, "^[[200~^[[201~")
            try await T.wait(app, "one picture paste, nothing typed") { $0["picturePastes"].int == 1 && $0["insertion"].string == "" }
            try await app.key("ctrl+c")

            // a program that did not ask for bracketed pastes is sent nothing at all (zsh switches them off for a command it runs)
            try await app.key("cmd+k")
            try await app.type("printf 'plain-77\\n'; cat -v")
            try await app.key("return")
            try await T.waitForText(app, "\nplain-77")
            try await app.key("cmd+v")
            try await app.type("after")
            try await T.waitForText(app, "\nafter")
            let terminal = try await T.terminal(app)
            #expect(terminal["picturePastes"].int == 1)
            #expect(terminal["text"].string?.contains("200~") == false)
            try await app.key("ctrl+c")

            // text beside the picture (an image copied in a browser comes with its address): a paste of text, as before
            board.clearContents()
            board.setData(try Self.png(), forType: .png)
            board.setString("picture-address-77", forType: .string)
            try await app.key("cmd+k")
            try await app.key("cmd+v")
            try await T.wait(app, "the text is pasted") { $0["insertion"].string == "picture-address-77" && $0["picturePastes"].int == 1 }
            try await app.key("ctrl+c")
        }
    }

    private static func png() throws -> Data {
        let rep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(rep.representation(using: .png, properties: [:]))
    }
}
