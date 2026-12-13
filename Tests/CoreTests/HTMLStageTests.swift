import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("HTML stage: template fragments and composition indexes")
struct HTMLStageTests {
    private func stage(_ html: String, slots: [String: String] = [:]) -> (html: String, info: HTMLStage.Info)? {
        HTMLStage.stage(Data(html.utf8), slot: { slots[$0].map { Data($0.utf8) } })
            .map { (String(decoding: $0.html, as: UTF8.self), $0.info) }
    }

    private let scene = """
        <template>
          <style>#root { inset: 0 }</style>
          <div id="root" data-composition-id="s1" data-width="1080" data-height="1920">Hello</div>
          <script>const s = "</template>"; </script>
        </template>
        """

    @Test("a file that is only a template is unwrapped and sized to its canvas")
    func fragment() throws {
        let result = try #require(stage(scene))
        #expect(result.html.hasPrefix("<!DOCTYPE html>"))
        #expect(!result.html.contains("<template>"))
        #expect(!result.html.contains("const s"))  // a composition's animation script is taken out
        #expect(result.html.contains("Hello"))
        #expect(result.html.contains("width:1080px;height:1920px"))
        #expect(result.html.contains("innerHeight/1920"))
        #expect(result.info == HTMLStage.Info(width: 1080, height: 1920))
    }

    @Test("a captions layer keeps the script that builds its lines; every composition shows its first text when all start hidden")
    func captions() throws {
        let result = try #require(
            stage(#"<template><div data-composition-id="captions" data-width="1080" data-height="1920"></div><script>build()</script></template>"#))
        #expect(result.html.contains("build()"))
        #expect(result.html.contains("t.every(off)"))
        #expect(try #require(stage(scene)).html.contains("t.every(off)"))
    }

    @Test("a 3D harness is sent the sources its stage page holds; without them it is left alone")
    func harness() throws {
        let harness = "<script>window.__previewReady = true; addEventListener('message', e => TL.step(d))</script><div id=root></div>"
        let stagePage = #"<script>const FILES = [{"name": "App.jsx", "lang": "jsx", "text": "a[0] = \"]\" </script>"}];  /* [x] */</script>"#
        let result = try #require(stage(harness, slots: ["index.html": stagePage]))
        #expect(result.info.isScene)
        #expect(result.html.hasPrefix(harness))
        #expect(result.html.contains("window.postMessage({tl:true"))
        #expect(result.html.contains("++n<90"))
        #expect(result.html.contains(#""name":"App.jsx""#))
        #expect(!result.html.dropFirst(harness.count).dropLast(12).contains("</script>"))
        #expect(stage(harness) == nil)
        #expect(stage(harness, slots: ["index.html": "<p>no sources</p>"]) == nil)
    }

    @Test("a template inside an otherwise empty document is unwrapped too")
    func wrappedInBody() throws {
        let result = try #require(
            stage("<!doctype html><html><head><meta charset=\"UTF-8\" /><title>x</title></head><body><!-- a --> <template><p>Hi</p></template></body></html>"))
        #expect(result.html.contains("<body><!-- a --> <p>Hi</p></body>"))
        #expect(result.info == HTMLStage.Info())
    }

    @Test(
        "ordinary pages are left alone",
        arguments: [
            "<html><body><p>Text</p><template><li></li></template></body></html>",
            "<template><p>a</p></template><template><p>b</p></template>",
            "<p>no template</p>",
            "<!-- <template> --><div></div>",
            "<script>document.write('<template></template>')</script>",
            "<template><p>never closed</p>",
            // a page whose own script stamps its template is an app, not a composition
            "<template><p>a</p></template><script>stamp()</script>",
        ])
    func untouched(html: String) {
        #expect(stage(html) == nil)
    }

    @Test("the slots that start at 0 are filled with their scene; later ones stay empty")
    func index() throws {
        let page = """
            <!doctype html><html><body>
            <div id="root" data-composition-id="main" data-width="1920" data-height="1080">
              <div data-composition-src="compositions/a.html" data-start="0"></div>
              <div data-start="4.2" data-composition-src="compositions/b.html"></div>
              <div data-composition-src="compositions/c.html" data-start="0.0"></div>
              <div data-composition-src="compositions/captions.html" data-start="0"></div>
            </div></body></html>
            """
        let result = try #require(
            stage(
                page,
                slots: [
                    "compositions/a.html": "<template><p>first</p></template>",
                    "compositions/b.html": "<template><p>later</p></template>",
                    "compositions/c.html": "<html><body><template><p>layer</p></template></body></html>",
                    "compositions/captions.html": "<template><p>every line at once</p></template>",
                ]))
        #expect(result.html.contains(#"data-start="0"><p>first</p></div>"#))
        #expect(result.html.contains(#"data-start="0.0"><p>layer</p></div>"#))
        #expect(!result.html.contains("later"))
        #expect(!result.html.contains("every line at once"))
        #expect(result.info == HTMLStage.Info(width: 1920, height: 1080))
    }

    @Test("each scene's root gets a name of its own, so the index's style and the other scenes' do not reach it")
    func scopedRoots() throws {
        let page = """
            <style>#root { background: black }</style><div id="root" data-composition-id="main">
            <div data-composition-src="a.html"></div><div data-composition-src="b.html"></div></div>
            """
        let scene = #"<template><style>#root{color:red} #root .x, #root-list{}</style><div id="root" data-id="root"></div></template>"#
        let result = try #require(stage(page, slots: ["a.html": scene, "b.html": scene]))
        #expect(result.html.contains(#"<div id="se-scene-1" data-id="root">"#))
        #expect(result.html.contains("#se-scene-2{color:red} #se-scene-2 .x, #root-list{}"))
        #expect(result.html.contains("<style>#root { background: black }</style>"))
    }

    @Test(
        "a slot names a page below the folder, nothing else",
        arguments: ["../x.html", "/etc/x.html", "file:///x.html", "https://a.example/x.html", "a/../../x.html", "secret.txt", ""])
    func slotPaths(path: String) {
        #expect(!HTMLStage.isSlotPath(path))
    }

    @Test("a slot that links out of the folder reads nothing")
    func slotLink() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("se-stage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        let folder = base.appendingPathComponent("page")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("<p>outside</p>".utf8).write(to: base.appendingPathComponent("outside.html"))
        try Data("<p>inside</p>".utf8).write(to: folder.appendingPathComponent("inside.html"))
        try Data().write(to: folder.appendingPathComponent("index.html"))
        try FileManager.default.createSymbolicLink(
            at: folder.appendingPathComponent("link.html"), withDestinationURL: base.appendingPathComponent("outside.html"))
        let resolver = try #require(HTMLResourceResolver(document: folder.appendingPathComponent("index.html")))
        #expect(resolver.slot("inside.html") == Data("<p>inside</p>".utf8))
        #expect(resolver.slot("link.html") == nil)
        #expect(resolver.slot("../outside.html") == nil)
    }
}
