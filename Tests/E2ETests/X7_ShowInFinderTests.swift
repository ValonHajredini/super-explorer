import E2EKit
import Foundation
import Testing

/// X7 — "Show in Finder" opens in Super Explorer: Settings ▸ General has a checkbox that makes the app the Mac's file viewer (the
/// global `NSFileViewer` preference). **The real preference is never touched**: under `SE_E2E=1` the file
/// `<userData>/e2e-file-viewer.json` (`{"NSFileViewer": "<id>"}`, absent = no value) stands in for it, and `features.fileViewer`
/// reports what the app holds. Nothing here asks Launch Services to open anything by bundle identifier (the installed app and every
/// dev build share it): the arrival of a "Show in Finder" is R1's `application(_:open:)`, handed over by the driver.
@Suite("X7 · “Show in Finder” opens in Super Explorer", .serialized)
struct X7_ShowInFinderTests {
    static let checkbox = "settings.file-viewer"
    static let now = "settings.file-viewer-now"
    static let note = "settings.file-viewer-note"
    static let forklift = "com.binarynights.ForkLift"

    /// The stand-in preference file.
    static func store(_ userData: URL) -> URL { userData.appendingPathComponent("e2e-file-viewer.json") }

    /// What the stand-in holds (`nil` = no file / no key).
    static func stored(_ userData: URL) -> String? {
        guard let data = try? Data(contentsOf: store(userData)),
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        return object["NSFileViewer"] as? String
    }

    /// Another app takes (or Terminal sets) the preference.
    static func seed(_ userData: URL, _ id: String) throws {
        try JSONSerialization.data(withJSONObject: ["NSFileViewer": id]).write(to: store(userData))
    }

    static func makeUserData() throws -> URL { try K2_SettingsTests.makeUserData() }

    /// Wait until the checkbox in the Settings window reads `on`.
    static func waitForCheckbox(_ settings: SuperExplorerApp.OverlayWindow, _ on: Bool) async throws {
        let deadline = Date().addingTimeInterval(8)
        while true {
            let element = try await settings.elements().first { $0.identifier == checkbox && $0.role == "AXCheckBox" }
            if element?.value == (on ? "1" : "0") { return }
            if Date() > deadline { throw E2EError.timeout("the checkbox shows \(element?.value ?? "nothing"), not \(on ? "on" : "off")") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    /// The "Now: …" line, or `nil` when there is none.
    static func nowLine(_ settings: SuperExplorerApp.OverlayWindow) async throws -> String? {
        try await settings.elements().with(identifier: now)?.text
    }

    static func waitForNowLine(_ settings: SuperExplorerApp.OverlayWindow, _ expected: Set<String>) async throws {
        let deadline = Date().addingTimeInterval(8)
        while true {
            let line = try await nowLine(settings)
            if let line, expected.contains(line) { return }
            if Date() > deadline { throw E2EError.timeout("the line says \(line ?? "nothing"), not one of \(expected.sorted())") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    static func waitForNoNowLine(_ settings: SuperExplorerApp.OverlayWindow) async throws {
        let deadline = Date().addingTimeInterval(8)
        while true {
            if try await nowLine(settings) == nil { return }
            if Date() > deadline { throw E2EError.timeout("a “Now:” line is still there") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    static func viewer(_ app: SuperExplorerApp) async throws -> JSONValue { try await app.state().feature("fileViewer") }

    @Test("ticking makes Super Explorer the file viewer with the app's own identifier; unticking gives it back to Finder")
    func tickAndUntick() async throws {
        let fx = try Fixture.make(["Alpha/a.txt": "a", "notes.md": "# n"])
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            // the seam is on, and nothing is set
            let before = try await Self.viewer(app)
            #expect(before["source"].string == "file", "under e2e the real preference is never read or written")
            #expect(before["owner"].string == "finder")
            #expect(before["isOn"].bool == false)
            let ownID = try #require(before["ownID"].string)
            #expect(!ownID.isEmpty)

            let settings = try await K2_SettingsTests.openSettings(app)
            try await settings.waitForElement(identifier: Self.checkbox)
            try await Self.waitForCheckbox(settings, false)
            #expect(try await Self.nowLine(settings) == nil, "Finder holds it: no “Now:” line")
            // the explanation, in the system's secondary style, says what the box does and what it leaves alone
            let note = try #require(try await settings.elements().with(identifier: Self.note)?.text)
            #expect(note.contains("opens in Super Explorer instead"))
            #expect(note.contains("still open in Finder"))

            // tick
            try await settings.click(identifier: Self.checkbox)
            try await app.waitUntil("the preference names Super Explorer") { $0.feature("fileViewer")["value"].string == ownID }
            #expect(Self.stored(userData) == ownID)
            try await Self.waitForCheckbox(settings, true)
            #expect(try await Self.viewer(app)["owner"].string == "us")
            #expect(try await Self.nowLine(settings) == nil)
            try await settings.screenshot("X7-show-in-finder")

            // untick: the key is gone
            try await settings.click(identifier: Self.checkbox)
            try await app.waitUntil("the preference is removed") { $0.feature("fileViewer")["owner"].string == "finder" }
            #expect(Self.stored(userData) == nil)
            #expect(FileManager.default.fileExists(atPath: Self.store(userData).path) == false)
            try await Self.waitForCheckbox(settings, false)
        }
    }

    @Test("another app holding the setting: the box is off and says who; ticking takes it, and an untick never removes another app's value")
    func anotherAppHoldsIt() async throws {
        let fx = try Fixture.make(["Alpha/a.txt": "a"])
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }
        try Self.seed(userData, Self.forklift)
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            // seeded before the pane was ever shown
            let state = try await Self.viewer(app)
            #expect(state["owner"].string == "other")
            #expect(state["otherID"].string == Self.forklift)
            #expect(state["isOn"].bool == false)
            let ownID = try #require(state["ownID"].string)

            let settings = try await K2_SettingsTests.openSettings(app)
            try await Self.waitForCheckbox(settings, false)
            // ForkLift's own name when it is installed, else its bundle identifier
            try await Self.waitForNowLine(settings, ["Now: ForkLift", "Now: \(Self.forklift)"])
            try await settings.screenshot("X7-show-in-finder-other")

            // ticking replaces it
            try await settings.click(identifier: Self.checkbox)
            try await app.waitUntil("the preference names Super Explorer") { $0.feature("fileViewer")["value"].string == ownID }
            #expect(Self.stored(userData) == ownID)
            try await Self.waitForCheckbox(settings, true)
            try await Self.waitForNoNowLine(settings)

            // ForkLift takes it back behind the box's back; unticking now must leave it alone
            try Self.seed(userData, Self.forklift)
            try await settings.click(identifier: Self.checkbox)
            try await app.waitUntil("the box looked again") { $0.feature("fileViewer")["owner"].string == "other" }
            #expect(Self.stored(userData) == Self.forklift, "untick leaves another app's value alone")
            #expect(try await Self.viewer(app)["writes"].int == 1, "only the tick wrote")
            try await Self.waitForCheckbox(settings, false)
            try await Self.waitForNowLine(settings, ["Now: ForkLift", "Now: \(Self.forklift)"])
        }
    }

    @Test("the box shows the real state when the pane appears and when the app comes forward; an installed app is named")
    func followsTheSystem() async throws {
        let fx = try Fixture.make(["Alpha/a.txt": "a"])
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            let ownID = try #require(try await Self.viewer(app)["ownID"].string)
            let settings = try await K2_SettingsTests.openSettings(app)
            try await Self.waitForCheckbox(settings, false)

            // `defaults write -g NSFileViewer <our id>` in Terminal, with the window open: it shows when the app comes forward
            try Self.seed(userData, ownID)
            #expect(try await app.command("access.e2e-app-activated"))
            try await app.waitUntil("the app looked again") { $0.feature("fileViewer")["owner"].string == "us" }
            try await Self.waitForCheckbox(settings, true)

            // another app takes it: off, and it is named — TextEdit is on every Mac, so the app's name, not its identifier
            try Self.seed(userData, "com.apple.TextEdit")
            #expect(try await app.command("access.e2e-app-activated"))
            try await Self.waitForCheckbox(settings, false)
            try await Self.waitForNowLine(settings, ["Now: TextEdit"])
            #expect(try await Self.viewer(app)["otherName"].string == "TextEdit")

            // Finder spelt out, or the key deleted in Terminal: back to Finder
            try FileManager.default.removeItem(at: Self.store(userData))
            #expect(try await app.command("access.e2e-app-activated"))
            try await Self.waitForNoNowLine(settings)
            try await Self.waitForCheckbox(settings, false)

            // changed while the window is closed: it is read again when the pane appears
            try await K2_SettingsTests.closeSettings(app)
            try Self.seed(userData, ownID)
            let again = try await K2_SettingsTests.openSettings(app)
            try await Self.waitForCheckbox(again, true)
        }
    }

    @Test("a “Show in Finder” of a file arrives as an open: a tab on the file's folder with the file selected")
    func theRevealOpensTheFolderWithTheFileSelected() async throws {
        let fx = try Fixture.make(["Alpha/a.txt": "a", "Alpha/b.txt": "b", "Beta/c.txt": "c"])
        let home = try Fixture.makeHome()
        let userData = try Self.makeUserData()
        defer { fx.delete(); home.delete(); try? FileManager.default.removeItem(at: userData) }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, userData: userData.path) { app in
            try await R1_AtHomeTests.deliver(app, userData, [fx.path("Alpha/b.txt")])
            try await app.waitUntil("a tab on Alpha with b.txt selected") {
                R1_AtHomeTests.tabPaths($0) == [fx.path, fx.path("Alpha")] && $0.pane.selectedNames == ["b.txt"]
            }
            // a revealed folder is indistinguishable from an opened one (both arrive as `aevt/odoc`): it opens itself, as before
            try await R1_AtHomeTests.deliver(app, userData, [fx.path("Beta")])
            try await app.waitUntil("a tab on Beta") { $0.pane.path == fx.path("Beta") }
        }
    }
}
