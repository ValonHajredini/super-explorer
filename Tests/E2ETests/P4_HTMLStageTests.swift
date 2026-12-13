import E2EKit
import Foundation
import Testing

/// Pages that a browser would draw as nothing (template fragments, composition indexes) are drawn; a page that still draws nothing
/// says why.
@Suite("P4 · template and composition pages")
struct P4_HTMLStageTests {
    static func scene(_ title: String, colour: String) -> String {
        """
        <template>
          <style>#root { position: absolute; inset: 0; background: \(colour); color: #fff; font: 700 120px sans-serif; padding: 120px }</style>
          <div id="root" data-composition-id="s" data-width="1920" data-height="1080">\(title)</div>
          <script>const t = gsap.timeline()</script>
        </template>
        """
    }

    @Test("a template-only scene and a composition index are drawn, fitted to the pane; an empty page says why")
    func drawn() async throws {
        let index = """
            <!doctype html><html><head><style>#root{position:relative}</style></head><body>
            <div id="root" data-composition-id="main" data-width="1920" data-height="1080">
              <div data-composition-src="compositions/open.html" data-start="0"></div>
            </div></body></html>
            """
        let fx = try Fixture.make([
            "scene.html": .file(Self.scene("One gateway", colour: "#14532d")),
            "index.html": .file(index),
            "compositions/open.html": .file(Self.scene("Opening", colour: "#1e3a8a")),
            "captions.html": .file(
                """
                <template><style>.line{opacity:0;font:700 120px sans-serif;color:#fff;position:absolute;top:500px;left:100px}</style>
                <div id="root" data-composition-id="captions" data-width="1920" data-height="1080"></div>
                <script>for (const text of ['First line', 'Second line']) { const d = document.createElement('div'); d.className = 'line';
                d.textContent = text; document.getElementById('root').appendChild(d) }; gsap.timeline()</script></template>
                """),
            "empty.html": .file("<!doctype html><script src=\"https://cdn.example/x.js\"></script><div></div>"),
        ])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            for (name, shot) in [("scene.html", "P4-preview-html-template"), ("index.html", "P4-preview-html-composition")] {
                try await P4_PreviewHTMLTests.select(app, fx, name)
                try await app.waitUntil(timeout: 20, "\(name) staged and drawn") {
                    P4.renderer($0)["staged"].bool == true && P4.renderer($0)["pageBackground"].string != nil
                }
                let html = P4.renderer(try await app.state())
                #expect(html["scale"].double == 1, "a canvas page scales itself, not by page zoom: \(html["scale"].double ?? 0)")
                #expect((html["note"].string ?? "").hasPrefix("A still frame"))
                try await Task.sleep(for: .milliseconds(1800))
                #expect(P4.renderer(try await app.state())["blank"].bool == false)
                _ = try await app.screenshot(shot)
            }

            try await P4_PreviewHTMLTests.select(app, fx, "captions.html")
                try await app.waitUntil(timeout: 20, "the captions are drawn") {
                    P4.renderer($0)["staged"].bool == true && P4.renderer($0)["pageBackground"].string != nil
                }
                try await Task.sleep(for: .milliseconds(2200))
                #expect(P4.renderer(try await app.state())["blank"].bool == false, "the first line is shown")
                _ = try await app.screenshot("P4-preview-html-captions")

            try await P4_PreviewHTMLTests.select(app, fx, "empty.html")
            try await app.waitUntil(timeout: 20, "the empty page says why") { P4.renderer($0)["blank"].bool == true }
        }
    }
}
