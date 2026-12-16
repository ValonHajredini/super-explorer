import E2EKit
import Foundation
import Testing

/// X17 (second half) — the viewer shows **videos** as well as pictures, in the pane's order. A real H.264 clip (P6's AVAssetWriter fixture),
/// an `.mkv` macOS cannot play, a WAV (audio: skipped), a PDF, a picture ImageIO cannot read and a few pictures. Under e2e a video always
/// plays muted (volume zero), as P6's players do; the driver reads `features.imageviewer.{kind, presentation, playing, player}`.
@Suite("X17 · Videos in the viewer", .serialized)
struct X17_MediaViewerTests {
    /// a.png, b.mp4 (2 s), c.png, d.mkv (unplayable), e.png, f.wav and g.pdf (not in the viewer), z-broken.png (nothing can draw it).
    static func tree() async throws -> Fixture {
        let fx = try Fixture.make([
            "a.png": .data(X17_ImageViewerTests.picture(160, 100, hue: 0.02)), "c.png": .data(X17_ImageViewerTests.picture(220, 140, hue: 0.33)),
            "e.png": .data(X17_ImageViewerTests.picture(300, 200, hue: 0.78)), "g.pdf": .data(X17_ImageViewerTests.pdf()),
            "z-broken.png": .data(Data("this is not a picture".utf8)),
        ])
        try await P6MediaFixtures.video(at: fx.url.appendingPathComponent("b.mp4"), seconds: 2)
        try P6MediaFixtures.matroskaStub(at: fx.url.appendingPathComponent("d.mkv"))
        try P6MediaFixtures.tone(at: fx.url.appendingPathComponent("f.wav"))
        return fx
    }

    static let sequence = ["a.png", "b.mp4", "c.png", "d.mkv", "e.png", "z-broken.png"]

    static func viewer(_ app: SuperExplorerApp) async throws -> JSONValue { try await X17_ImageViewerTests.viewer(app) }

    /// Wait until the viewer shows `name` as `presentation` (and, for a picture, that its first pass is on screen).
    static func waitPresenting(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String, _ presentation: String) async throws {
        let path = fx.path(name)
        try await app.waitUntil(timeout: 20, "the viewer shows \(name) as \(presentation)") { state in
            let v = state.feature("imageviewer")
            guard v["open"].bool == true, v["path"].string == path, v["presentation"].string == presentation else { return false }
            switch presentation {
            case "image": return v["zoom"]["path"].string == path && v["zoom"]["state"].string == "loaded"
            case "video": return v["player"]["phase"].string == "ready"
            default: return true
            }
        }
    }

    static func open(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String, as presentation: String) async throws -> SuperExplorerApp.OverlayWindow {
        try await app.doubleClick(identifier: X17_ImageViewerTests.row(fx, name))
        try await waitPresenting(app, fx, name, presentation)
        let viewer = try await X17_ImageViewerTests.window(app)
        // (a window wide enough for the whole toolbar: a narrow one folds the filmstrip button, the last one, into its » menu)
        #expect(try await app.command("imageviewer.test.widen"))
        // (the first click into a never-key window is spent on making it key — see `X17_ImageViewerTests.open`)
        try await viewer.click(identifier: "toolbar.imageviewer.filmstrip-toggle")
        try await viewer.click(identifier: "toolbar.imageviewer.filmstrip-toggle")
        return viewer
    }

    @Test("pictures and videos are one sequence in the pane's order; audio, a PDF and the rest are skipped")
    func oneSequence() async throws {
        let fx = try await Self.tree()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            _ = try await Self.open(app, fx, "a.png", as: "image")
            let v = try await Self.viewer(app)
            #expect(X17_ImageViewerTests.names(v["items"].strings) == Self.sequence)
            #expect(v["kind"].string == "picture" && v["subtitle"].string == "1 of 6")
            // a video's tile carries a play badge and its length; a picture's tile does not
            try await app.waitUntil(timeout: 15, "the video's tile shows its duration") {
                $0.feature("imageviewer")["filmstripBadges"][fx.path("b.mp4")].string == "0:02"
            }
            let badges = try await Self.viewer(app)["filmstripBadges"]
            #expect(badges[fx.path("d.mkv")].string != nil, "the unplayable video is a video tile too")
            #expect(badges[fx.path("a.png")].string == nil && badges[fx.path("f.wav")].string == nil)
        }
    }

    @Test("→ from a picture lands on the video: the system player, playing from the start, muted under e2e; Space pauses and plays; ← → still step")
    func playsAVideo() async throws {
        let fx = try await Self.tree()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let viewer = try await Self.open(app, fx, "a.png", as: "image")
            _ = try await viewer.key("right")
            try await Self.waitPresenting(app, fx, "b.mp4", "video")
            try await app.waitUntil(timeout: 10, "the video is playing") { $0.feature("imageviewer")["player"]["playing"].bool == true }
            var v = try await Self.viewer(app)
            #expect(v["kind"].string == "video" && v["subtitle"].string == "2 of 6")
            #expect(v["player"]["muted"].bool == true && v["player"]["volume"].double == 0)
            #expect(v["player"]["path"].string == fx.path("b.mp4"))
            // the system player is in the window, its keys are the viewer's
            #expect(try await viewer.elements().contains { $0.role == "AXCheckBox" && $0.label == "pause" }, "the system player's own pause button is on screen")
            // Space pauses, Space plays
            _ = try await viewer.key("space")
            try await app.waitUntil("paused") { $0.feature("imageviewer")["player"]["playing"].bool == false }
            _ = try await viewer.key("space")
            try await app.waitUntil("playing again") { $0.feature("imageviewer")["player"]["playing"].bool == true }
            // ← is a step (to the picture before), not a seek
            _ = try await viewer.key("left")
            try await Self.waitPresenting(app, fx, "a.png", "image")
            v = try await Self.viewer(app)
            #expect(v["player"]["phase"].string == "empty" && v["player"]["playing"].bool == false, "stepping away stops the video and lets it go")
            // → twice: the video again, then past it
            _ = try await viewer.key("right")
            try await Self.waitPresenting(app, fx, "b.mp4", "video")
            _ = try await viewer.key("right")
            try await Self.waitPresenting(app, fx, "c.png", "image")
            v = try await Self.viewer(app)
            #expect(v["player"]["playing"].bool == false && v["subtitle"].string == "3 of 6")
            // Space on a picture does nothing
            _ = try await viewer.key("space")
            try await Task.sleep(for: .milliseconds(200))
            #expect(try await Self.viewer(app)["path"].string == fx.path("c.png"))
        }
    }

    @Test("a double-click on a video opens the viewer on it, and Esc closes it")
    func doubleClickAVideo() async throws {
        let fx = try await Self.tree()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let viewer = try await Self.open(app, fx, "b.mp4", as: "video")
            try await app.waitUntil(timeout: 10, "playing") { $0.feature("imageviewer")["player"]["playing"].bool == true }
            let state = try await app.state()
            #expect(state.opened.isEmpty, "a video does not go to QuickTime Player")
            #expect(state.feature("imageviewer")["index"].int == 1 && state.feature("imageviewer")["count"].int == 6)
            // the browser's own selection follows
            try await app.waitUntil("b.mp4 is selected") { $0.pane.selection == [fx.path("b.mp4")] }
            // the zoom lines have nothing to zoom
            #expect(try await app.command("imageviewer.test.make-key"))
            let zoomIn = try await app.menu(["View", "Zoom In"], perform: false)
            #expect(zoomIn.found && !zoomIn.enabled)
            _ = try await viewer.key("escape")
            try await X17_ImageViewerTests.waitClosed(app)
        }
    }

    @Test("a video that was playing is let go when the viewer closes: no viewer, no player is left alive")
    func closingFreesTheVideo() async throws {
        let fx = try await Self.tree()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            for round in 0..<3 {
                let viewer = try await Self.open(app, fx, "b.mp4", as: "video")
                try await app.waitUntil(timeout: 10, "round \(round): playing") { $0.feature("imageviewer")["player"]["playing"].bool == true }
                _ = try await viewer.key(round == 1 ? "cmd+w" : "escape")
                try await X17_ImageViewerTests.waitClosed(app)
                try await app.waitUntil(timeout: 10, "round \(round): the viewer and its player were released") {
                    let v = $0.feature("imageviewer")
                    return v["liveControllers"].int == 0 && v["player"]["playing"].bool != true
                }
            }
        }
    }

    @Test("a video macOS cannot play stays in the sequence and says so, with Open With…; a picture nothing can draw does the same")
    func unavailableItems() async throws {
        let fx = try await Self.tree()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let viewer = try await Self.open(app, fx, "c.png", as: "image")
            _ = try await viewer.key("right")
            try await Self.waitPresenting(app, fx, "d.mkv", "message")
            var v = try await Self.viewer(app)
            #expect(v["kind"].string == "video" && v["subtitle"].string == "4 of 6")
            #expect(v["message"].string?.hasPrefix("This video can’t be played") == true, "P6's words: \(v["message"].string ?? "")")
            #expect(v["player"]["playing"].bool == false)
            let elements = try await viewer.elements()
            #expect(elements.contains { $0.role == "AXButton" && $0.label == "Open With…" })
            // it is a step like any other: → goes on, ← comes back
            _ = try await viewer.key("right")
            try await Self.waitPresenting(app, fx, "e.png", "image")
            _ = try await viewer.key("left")
            try await Self.waitPresenting(app, fx, "d.mkv", "message")
            // the last item: bytes that are no picture at all (Quick Look makes no thumbnail of them either)
            _ = try await viewer.key("end")
            try await Self.waitPresenting(app, fx, "z-broken.png", "message")
            v = try await Self.viewer(app)
            #expect(v["kind"].string == "picture" && v["message"].string?.hasPrefix("This picture can’t be shown") == true)
            #expect(try await viewer.elements().contains { $0.role == "AXButton" && $0.label == "Open With…" })
            #expect(v["zoom"]["state"].string == "empty", "no picture is left behind the message")
        }
    }

    @Test("several selected, pictures and a video: exactly those; with the setting off a video opens in its default app")
    func selectionAndSetting() async throws {
        let fx = try await Self.tree()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.click(identifier: X17_ImageViewerTests.row(fx, "c.png"))
            try await app.click(identifier: X17_ImageViewerTests.row(fx, "b.mp4"), modifiers: [.cmd])
            try await app.waitUntil("two are selected") { $0.pane.selection.count == 2 }
            _ = try await app.key("cmd+o")
            try await Self.waitPresenting(app, fx, "b.mp4", "video")
            let v = try await Self.viewer(app)
            #expect(X17_ImageViewerTests.names(v["items"].strings) == ["b.mp4", "c.png"] && v["source"].string == "fixed")
            // the setting
            let settings = try await X17SettingsHelpers.openSettings(app)
            try await settings.click(identifier: "settings.image-viewer")
            try await app.waitUntil("the viewer is off") { $0.feature("imageviewer")["opensInViewer"].bool == false }
            try await X17SettingsHelpers.closeSettings(app)
            try await app.doubleClick(identifier: X17_ImageViewerTests.row(fx, "b.mp4"))
            try await app.waitUntil("b.mp4 was handed to its default app") { $0.opened == [fx.path("b.mp4")] }
        }
    }

    @Test("the viewer with a video in its filmstrip", .needsAwakeDisplay)
    func screenshot() async throws {
        let fx = try await Self.tree()
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            _ = try await Self.open(app, fx, "c.png", as: "image")
            try await app.waitUntil(timeout: 15, "the video tile has its duration") {
                $0.feature("imageviewer")["filmstripBadges"][fx.path("b.mp4")].string == "0:02"
            }
            try await Task.sleep(for: .seconds(1.5))
            var method: SuperExplorerApp.ScreenshotMethod?
            var note: String?
            for _ in 0..<(Display.flatScreenshotsAllowed ? 1 : 6) {
                _ = try await app.screenshot("X17-image-viewer", target: "imageviewer")
                method = await app.lastScreenshotMethod
                note = await app.lastScreenshotNote
                if method == .compositor { break }
                try await Task.sleep(for: .seconds(2))
            }
            #expect(method == .compositor || Display.flatScreenshotsAllowed, "the screenshot has no Liquid Glass in it: \(note ?? "")")
        }
    }
}
