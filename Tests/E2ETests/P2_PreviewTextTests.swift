import AppKit
import E2EKit
import Foundation
import Testing

/// P2 — Preview text, code and Markdown. Every test launches the real `dist/Super Explorer.app` on a fixture and drives it through
/// the in-process test driver (real mouse / key events, the real menu bar, the real accessibility tree); the renderer's own state
/// (`features.preview.rendererState`) is asserted next to what is on screen.
@Suite("P2 · Preview text, code and Markdown")
struct P2_PreviewTextTests {
    // MARK: fixtures

    static let swiftSource = """
        import Foundation

        /// A greeting.
        struct Greeter {
            let name: String
            var count = 3

            func greet() -> String {
                // say it
                return "Hello, \\(name)!"
            }
        }

        @MainActor
        final class Counter {
            private(set) var value: Int = 42
            func bump() { value += 1 }
        }
        """

    static let markdownSource = """
        # Release notes

        Some *emphasis*, **strong** text, `inline code` and a [link](https://example.com/docs) in a paragraph.

        ## Checklist

        - [x] write the parser
        - [ ] write the tests
        - a plain item

        1. first
        2. second

        | Name | Qty |
        |------|----:|
        | Apple | 3 |
        | Pear | 12 |

        ```swift
        let answer = 42
        print("hello")
        ```

        > A quotation worth keeping.

        ![the logo](https://example.com/logo.png)

        A [bad link](javascript:alert(1)) stays plain text.

        ---

        The end.
        """

    static func entry(_ fx: Fixture, _ name: String) -> String { "entry:\(fx.path(name))" }

    // MARK: reading the pane

    static func preview(_ state: AppState) -> JSONValue { state.feature("preview") }
    static func text(_ state: AppState) -> JSONValue { state.feature("preview")["rendererState"] }
    static func rows(_ state: AppState) -> [String: String] {
        Dictionary(uniqueKeysWithValues: preview(state)["rows"].array.map { ($0["label"].string ?? "", $0["value"].string ?? "") })
    }

    /// Select an HTML page, switch it to Source (P4) and give what the text view inside the HTML preview shows.
    static func showPageSource(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String) async throws -> JSONValue {
        try await app.click(identifier: entry(fx, name))
        try await app.waitUntil(timeout: 20, "\(name) is in the HTML preview") {
            preview($0)["title"].string == name && preview($0)["renderer"].string == "preview.html"
        }
        try await app.command("preview.html.source")
        try await app.waitUntil("the source of \(name)") { text($0)["sourceView"]["state"].string == "ready" }
        return text(try await app.state())["sourceView"]
    }

    /// Select `name` in the list and wait until the text renderer is `phase` for it.
    @discardableResult
    static func show(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String, phase: String = "ready", timeout: TimeInterval = 15) async throws -> JSONValue {
        try await app.click(identifier: entry(fx, name))
        try await app.waitUntil(timeout: timeout, "\(name) is \(phase) in the text preview") {
            preview($0)["title"].string == name && preview($0)["renderer"].string == "preview.text" && text($0)["state"].string == phase
        }
        return text(try await app.state())
    }

    static func userData() throws -> String {
        let url = URL(fileURLWithPath: "/private/tmp/se-ud-\(UUID().uuidString.lowercased().prefix(8))")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.path
    }

    static func pasteboardName() -> String { "se.test.\(UUID().uuidString.prefix(8))" }

    static func image(_ file: URL) -> Int { (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0 }

    /// A real compositor screenshot (Liquid Glass), tried again while the display sleeps; `SE_ALLOW_FLAT_SCREENSHOTS=1` accepts the flat render.
    static func shoot(_ app: SuperExplorerApp, _ name: String) async throws {
        try await Task.sleep(for: .milliseconds(300))
        var url = try await app.screenshot(name)
        for _ in 0..<5 where await app.lastScreenshotMethod != .compositor {
            try await Task.sleep(for: .seconds(4))
            url = try await app.screenshot(name)
        }
        let method = await app.lastScreenshotMethod
        let note = await app.lastScreenshotNote ?? ""
        #expect(method == .compositor || Display.flatScreenshotsAllowed, "\(name): no Liquid Glass in the screenshot: \(note)")
        #expect(image(url) > 20_000, "the screenshot at \(url.path) looks empty")
    }

    // MARK: code

    @Test("a Swift file shows coloured source with line numbers, and its length in the Lines row")
    func swiftCode() async throws {
        let fx = try Fixture.make(["Greeter.swift": .file(Self.swiftSource), "notes.txt": "plain"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let t = try await Self.show(app, fx, "Greeter.swift")
            #expect(t["kind"].string == "code" && t["language"].string == "swift" && t["label"].string == "Swift")
            #expect(t["mode"].string == "code")
            #expect(t["encoding"].string == "UTF-8")
            #expect(t["lines"].int == 18)
            #expect(t["string"].string?.hasPrefix("import Foundation") == true, "the text is what the file holds")

            // colour: a run for each kind, none of them the plain text colour, the right words in the right kinds
            let colors = t["colors"]
            let plain = colors["text"].string ?? "?"
            let byWord = Dictionary(
                colors["runs"].array.map { ($0["text"].string ?? "", $0["token"].string ?? "") }, uniquingKeysWith: { first, _ in first })
            #expect(byWord["import"] == "keyword" && byWord["struct"] == "keyword" && byWord["func"] == "keyword")
            #expect(byWord["Greeter"] == "type" && byWord["String"] == "type")
            #expect(byWord["// say it"] == "comment" && byWord["/// A greeting."] == "comment")
            #expect(byWord["42"] == "number")
            #expect(byWord["@MainActor"] == "attribute")
            #expect(byWord["\"Hello, \\(name)!\""] == "string")
            for kind in ["keyword", "type", "string", "number", "comment", "attribute"] {
                let color = colors["tokens"][kind].string ?? "?"
                #expect(color != plain && color != "?", "\(kind) is coloured (\(color) vs the text colour \(plain))")
            }
            #expect(Set(["keyword", "type", "string", "number"].compactMap { colors["tokens"][$0].string }).count == 4, "the four main kinds look different")

            // line numbers: a gutter beside the text, one number per line, as wide as its digits need
            #expect(t["gutter"]["visible"].bool == true && t["gutter"]["lines"].int == 18 && t["gutter"]["digits"].int == 2)
            let els = try await app.elements()
            #expect(els.contains { $0.identifier == "preview.text.view" }, "the text view is in the accessibility tree")
            #expect(els.contains { $0.identifier == "preview.text.gutter" })

            // the information rows: the file's length is one of them (the pane's own rows stay)
            let state = try await app.state()
            #expect(Self.rows(state)["Lines"] == "18")
            #expect(Self.rows(state)["Encoding"] == nil, "UTF-8 is the usual case: no row")
            #expect(Self.preview(state)["actions"].strings.contains("preview.open"), "the pane's buttons are still there")
            try await Self.shoot(app, "P2-code-light")

            // another file: the pane switches renderer content, and the first file's rows are gone
            let plainText = try await Self.show(app, fx, "notes.txt")
            #expect(plainText["kind"].string == "text" && plainText["mode"].string == "plain")
            #expect(plainText["gutter"]["visible"].bool == false, "plain text has no line numbers")
            #expect(Self.rows(try await app.state())["Lines"] == "1")
        }
    }

    @Test("the colours follow dark mode")
    func darkCode() async throws {
        let fx = try Fixture.make(["Greeter.swift": .file(Self.swiftSource), "README.md": .file(Self.markdownSource)])
        defer { fx.delete() }
        var light: [String: String] = [:]
        try await SuperExplorerApp.withApp(startPath: fx.path, appearance: .light) { app in
            let t = try await Self.show(app, fx, "Greeter.swift")
            for kind in ["keyword", "type", "string", "number", "comment"] { light[kind] = t["colors"]["tokens"][kind].string }
            light["text"] = t["colors"]["text"].string
        }
        try await SuperExplorerApp.withApp(startPath: fx.path, appearance: .dark) { app in
            let t = try await Self.show(app, fx, "Greeter.swift")
            #expect(t["colors"]["text"].string != light["text"], "the text colour is the dark one: \(light["text"] ?? "?")")
            for kind in ["keyword", "type", "string", "number", "comment"] {
                let color = t["colors"]["tokens"][kind].string
                #expect(color != nil && color != "?", "\(kind) is coloured in dark mode")
                #expect(color != t["colors"]["text"].string)
            }
            #expect(
                ["keyword", "string", "number"].contains { t["colors"]["tokens"][$0].string != light[$0] },
                "the system colours resolve differently in dark mode")
            try await Self.shoot(app, "P2-code-dark")
            _ = try await Self.show(app, fx, "README.md")
            try await Self.shoot(app, "P2-markdown-dark")
        }
    }

    @Test("source files of many languages are recognised and coloured")
    func languages() async throws {
        let files: [(String, String, String, String)] = [
            // name, content, language, a token kind that must be present
            ("app.js", "const x = 1;\n// hi\nfunction f() { return \"a\"; }\n", "javascript", "keyword"),
            ("app.ts", "interface A { n: number }\nconst a: A = { n: 1 }\n", "typescript", "keyword"),
            ("tool.py", "def f(x):\n    # note\n    return \"s\" + str(x)\n", "python", "keyword"),
            ("data.json", "{\"name\": \"x\", \"n\": 3, \"ok\": true}\n", "json", "string"),
            ("conf.yaml", "name: demo\nitems:\n  - one\n  - 2\n# c\n", "yaml", "comment"),
            ("run.sh", "#!/bin/sh\necho \"hi\" # greet\nif [ -f x ]; then exit 1; fi\n", "shell", "keyword"),
            ("page.html", "<!doctype html>\n<html><body class=\"a\"><p>Hi</p></body></html>\n", "html", "tag"),
            ("style.css", "a:hover { color: #fff; margin: 0 }\n/* c */\n", "css", "comment"),
            ("main.c", "#include <stdio.h>\nint main(void) { return 0; /* done */ }\n", "c", "keyword"),
            ("main.go", "package main\nfunc main() { println(\"hi\") }\n", "go", "keyword"),
            ("lib.rs", "fn main() { let x: u32 = 1; println!(\"{}\", x); }\n", "rust", "keyword"),
            ("script.rb", "def hello\n  puts \"hi\" # c\nend\n", "ruby", "keyword"),
            ("Foo.java", "public class Foo { private int x = 1; }\n", "java", "keyword"),
            ("Makefile", "all:\n\techo hi # c\n", "makefile", "comment"),
        ]
        var tree: [String: Fixture.Node] = ["unknown.zzq": "no idea what this is\n", "LICENSE": "Permission is hereby granted\n"]
        for (name, content, _, _) in files { tree[name] = .file(content) }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            for (name, _, language, token) in files {
                // an HTML file is the HTML preview's (P4): its Source is this text view, asked for with the Rendered / Source switch
                let t = name.hasSuffix(".html") ? try await Self.showPageSource(app, fx, name) : try await Self.show(app, fx, name)
                #expect(t["kind"].string == "code" && t["language"].string == language, "\(name): \(t["kind"]) / \(t["language"])")
                #expect((t["tokens"][token].int ?? 0) > 0, "\(name) has \(token) runs: \(t["tokens"])")
                #expect(t["gutter"]["visible"].bool == true, "\(name) has line numbers")
            }
            // a file with no extension at all (LICENSE, README…) is probably text: shown as plain text, with no gutter
            let t = try await Self.show(app, fx, "LICENSE")
            #expect(t["kind"].string == "text" && t["gutter"]["visible"].bool == false)
            // an extension nobody knows is not claimed: the info card stays
            try await app.click(identifier: Self.entry(fx, "unknown.zzq"))
            try await app.waitUntil("the card of unknown.zzq") { Self.preview($0)["title"].string == "unknown.zzq" }
            #expect(Self.preview(try await app.state())["renderer"].string == nil)
        }
    }

    // MARK: plain text

    @Test("plain text is selectable: ⌘A selects all, ⌘C copies it, and the text is not editable")
    func plainText() async throws {
        // the text is shown without the file's last line break (what a text editor shows as its last line)
        let body = (1...40).map { "line \($0) of the notes" }.joined(separator: "\n")
        let fx = try Fixture.make(["notes.txt": .file(body + "\n"), "Other.txt": "other"])
        defer { fx.delete() }
        let name = Self.pasteboardName()
        @Sendable func pasteboard() -> NSPasteboard { NSPasteboard(name: NSPasteboard.Name(name)) }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_PASTEBOARD": name]) { app in
            var t = try await Self.show(app, fx, "notes.txt")
            #expect(t["kind"].string == "text" && t["label"].string == "Plain text")
            #expect(t["lines"].int == 40 && t["wraps"].bool == true)
            #expect(t["tokens"].object.isEmpty, "plain text has no syntax colours")
            try await Self.shoot(app, "P2-plain-text")

            // click into the text (a real mouse click: it takes the keyboard), then Select All and Copy from the Edit menu
            try await app.click(identifier: "preview.text.view")
            try await app.waitUntil("the text has the keyboard") { Self.text($0)["firstResponder"].bool == true }
            try await app.key("cmd+a")
            try await app.waitUntil("everything is selected") { Self.text($0)["selectedLength"].int == body.count }
            let copied = try await app.menu(["Edit", "Copy"])
            #expect(copied.performed)
            try await app.waitUntil("the text is on the clipboard") { _ in pasteboard().string(forType: .string) != nil }
            #expect(pasteboard().string(forType: .string) == body, "⌘C copies the selected text, not the file")

            // typing does nothing to a read-only view
            try await app.type("zzz")
            t = Self.text(try await app.state())
            #expect(t["string"].string?.contains("zzz") == false)
            #expect(t["length"].int == body.count)

            // ⌘F: the text view offers its own find bar (the key itself is checked by hand: the menu's ⌘F is the folder search)
            #expect(t["findBar"].bool == true)
        }
    }

    @Test("UTF-16, Latin-1 and UTF-8 text are all read as text; the encoding is a row")
    func encodings() async throws {
        let utf16 = Data([0xFF, 0xFE]) + "Grüße, 世界 — héllo\n".data(using: .utf16LittleEndian)!
        let utf16be = Data([0xFE, 0xFF]) + "Big endian ünïcode\n".data(using: .utf16BigEndian)!
        let latin1 = "café crème — nothing but Latin-1 here: ÿ\n".replacingOccurrences(of: "—", with: "-").data(using: .isoLatin1)!
        let bom = Data([0xEF, 0xBB, 0xBF]) + "bom first\n".data(using: .utf8)!
        let fx = try Fixture.make([
            "utf16.txt": .data(utf16), "utf16be.txt": .data(utf16be), "latin1.txt": .data(latin1), "bom.txt": .data(bom),
            "plain.txt": "ünicode 世界\n",
        ])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var t = try await Self.show(app, fx, "utf16.txt")
            #expect(t["encoding"].string == "UTF-16 LE" && t["string"].string == "Grüße, 世界 — héllo", "\(t["string"])")
            #expect(Self.rows(try await app.state())["Encoding"] == "UTF-16 LE")
            t = try await Self.show(app, fx, "utf16be.txt")
            #expect(t["encoding"].string == "UTF-16 BE" && t["string"].string == "Big endian ünïcode")
            t = try await Self.show(app, fx, "latin1.txt")
            #expect(t["state"].string == "ready" && t["string"].string?.hasPrefix("café crème") == true, "\(t["string"])")
            #expect(t["encoding"].string == "Latin-1" || t["encoding"].string == "Windows-1252", "\(t["encoding"])")
            t = try await Self.show(app, fx, "bom.txt")
            #expect(t["string"].string == "bom first", "the byte order mark is not shown")
            t = try await Self.show(app, fx, "plain.txt")
            #expect(t["encoding"].string == "UTF-8" && t["string"].string == "ünicode 世界")
            #expect(Self.rows(try await app.state())["Encoding"] == nil)
        }
    }

    // MARK: Markdown

    @Test("Markdown is rendered: headings, a table, a task list, a code block, a quote, emphasis and links; Source shows the text")
    func markdownRendered() async throws {
        let fx = try Fixture.make(["README.md": .file(Self.markdownSource)])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var t = try await Self.show(app, fx, "README.md")
            #expect(t["kind"].string == "markdown" && t["mode"].string == "rendered")
            let md = t["markdown"]
            #expect(md["headings"].int == 2 && md["tables"].int == 1 && md["codeBlocks"].int == 1 && md["quotes"].int == 1)
            #expect(md["tasksDone"].int == 1 && md["tasksOpen"].int == 1, "the task list: one ticked, one open")
            #expect(md["lists"].int == 2 && md["rules"].int == 1, "a bulleted list that holds the tasks, and a numbered one")
            #expect(md["links"].int == 1, "the web link is a link")
            #expect(md["inertLinks"].int == 1, "the javascript: link is not")
            #expect(md["images"].int == 1)
            let shown = t["string"].string ?? ""
            #expect(shown.contains("Release notes") && !shown.contains("# Release"), "headings lose their hashes")
            #expect(shown.contains("\u{2611}") && shown.contains("\u{2610}"), "ticked and open boxes")
            #expect(shown.contains("write the parser") && shown.contains("write the tests") && !shown.contains("[ ]") && !shown.contains("[x]"))
            #expect(shown.contains("Apple") && shown.contains("Pear") && !shown.contains("|"), "the table is cells, not pipes")
            #expect(shown.contains("let answer = 42") && !shown.contains("```"), "the code block is code, without its fences")
            #expect(shown.contains("A quotation worth keeping.") && !shown.contains("> "))
            #expect(shown.contains("[Image: the logo]"), "an image is never loaded: its alt text stands in")
            #expect(shown.contains("bad link"))
            #expect(t["gutter"]["visible"].bool == false, "rendered Markdown has no line numbers")
            #expect(t["colors"]["runs"].array.map { $0["text"].string ?? "" } == ["let", "42", "print", "\"hello\""], "the only syntax colours are the code block's: \(t["colors"]["runs"])")
            try await Self.shoot(app, "P2-markdown-rendered")

            // Rendered / Source is a segmented control under the text
            let els = try await app.elements()
            #expect(els.contains { $0.role == "AXRadioButton" && $0.label == "Rendered" && $0.value == "1" }, "the Rendered / Source switch, on Rendered")
            #expect(els.contains { $0.role == "AXRadioButton" && $0.label == "Source" && $0.value == "0" })
            try await app.click(label: "Source", role: "AXRadioButton")
            try await app.waitUntil("the source is shown") { Self.text($0)["mode"].string == "source" }
            t = Self.text(try await app.state())
            #expect(t["string"].string?.hasPrefix("# Release notes\n") == true, "Source is the file as written")
            #expect(t["gutter"]["visible"].bool == true && t["gutter"]["lines"].int == Self.markdownSource.split(separator: "\n", omittingEmptySubsequences: false).count)
            #expect((t["tokens"]["heading"].int ?? 0) > 0, "and it is coloured: \(t["tokens"])")
            try await Self.shoot(app, "P2-markdown-source")

            // the View menu has the same switch, with a wording that follows the mode
            let toRendered = try await app.menu(["View", "Show Rendered Markdown"])
            #expect(toRendered.performed)
            try await app.waitUntil("rendered again") { Self.text($0)["mode"].string == "rendered" }
            let toSource = try await app.menu(["View", "Show Markdown Source"], perform: false)
            #expect(toSource.found)
        }
    }

    @Test("the Rendered / Source choice is remembered across launches, and only Markdown has the switch")
    func markdownRemembered() async throws {
        let fx = try Fixture.make(["README.md": .file(Self.markdownSource), "a.swift": .file("let a = 1\n")])
        defer { fx.delete() }
        let ud = try Self.userData()
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: ud) { app in
            try await Self.show(app, fx, "README.md")
            try await app.click(label: "Source", role: "AXRadioButton")
            try await app.waitUntil("the source is shown") { Self.text($0)["mode"].string == "source" }
            let els = try await app.elements()
            #expect(els.contains { $0.role == "AXRadioButton" && $0.label == "Source" && $0.value == "1" })
            _ = try await Self.show(app, fx, "a.swift")
            let after = try await app.elements()
            #expect(!after.contains { $0.role == "AXRadioButton" && $0.label == "Source" }, "a Swift file has no Rendered / Source switch")
            let item = try await app.menu(["View", "Show Markdown Source"], perform: false)
            #expect(item.enabled == false, "and the menu item is dimmed")
        }
        let file = URL(fileURLWithPath: ud).appendingPathComponent("settings/previewtext.json")
        let saved = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file))) as? [String: Any]
        #expect(saved?["markdownMode"] as? String == "source", "the choice is in the settings file: \(String(describing: saved))")
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: ud) { app in
            let t = try await Self.show(app, fx, "README.md")
            #expect(t["mode"].string == "source", "the next launch starts in Source")
            try await app.click(label: "Rendered", role: "AXRadioButton")
            try await app.waitUntil("rendered") { Self.text($0)["mode"].string == "rendered" }
        }
        try await SuperExplorerApp.withApp(startPath: fx.path, userData: ud) { app in
            let t = try await Self.show(app, fx, "README.md")
            #expect(t["mode"].string == "rendered")
        }
    }

    // MARK: links

    @Test("a click on a link asks first: Copy Link copies it, Cancel does nothing, Open in Browser opens it; other links are inert")
    func links() async throws {
        let fx = try Fixture.make(["README.md": .file(Self.markdownSource)])
        defer { fx.delete() }
        let name = Self.pasteboardName()
        @Sendable func pasteboard() -> NSPasteboard { NSPasteboard(name: NSPasteboard.Name(name)) }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_PASTEBOARD": name]) { app in
            var t = try await Self.show(app, fx, "README.md")
            let frames = t["linkFrames"].array
            #expect(frames.count == 1 && frames.first?["url"].string == "https://example.com/docs", "only the web link is a link: \(frames)")
            guard let frame = frames.first, let x = frame["x"].double, let y = frame["y"].double, let w = frame["width"].double, let h = frame["height"].double
            else { return }

            // nothing opens by itself
            #expect(t["openedLinks"].strings.isEmpty && t["lastLink"].object.isEmpty)

            // click → the sheet names the address; Cancel
            try await app.click(x: x + w / 2, y: y + h / 2)
            try await app.waitUntil("the question is asked") { Self.text($0)["lastLink"]["outcome"].string == "asking" }
            #expect(Self.text(try await app.state())["lastLink"]["url"].string == "https://example.com/docs")
            let sheet = try await app.waitForSheetElement("the link question") { $0.value.contains("https://example.com/docs") || $0.label.contains("https://example.com/docs") }
            #expect(sheet.role.hasPrefix("AX"))
            let buttons = try await app.sheetElements().filter { $0.role == "AXButton" }.map(\.label)
            #expect(buttons.contains("Open in Browser") && buttons.contains("Copy Link") && buttons.contains("Cancel"), "\(buttons)")
            // (a sheet's buttons are in the window's own element list, and a click on the window is routed into the sheet)
            try await app.click(label: "Cancel", role: "AXButton")
            try await app.waitForNoSheet()
            try await app.waitUntil("cancelled") { Self.text($0)["lastLink"]["outcome"].string == "cancelled" }
            #expect(pasteboard().string(forType: .string) == nil, "Cancel copies nothing")
            #expect(Self.text(try await app.state())["openedLinks"].strings.isEmpty)

            // Copy Link
            t = Self.text(try await app.state())
            try await app.click(x: x + w / 2, y: y + h / 2)
            try await app.waitForSheetElement("the link question") { $0.label == "Copy Link" }
            try await app.click(label: "Copy Link", role: "AXButton")
            try await app.waitForNoSheet()
            try await app.waitUntil("the address is copied") { Self.text($0)["lastLink"]["outcome"].string == "copied" }
            #expect(pasteboard().string(forType: .string) == "https://example.com/docs")

            // Open in Browser: recorded (an e2e app launches nothing)
            try await app.click(x: x + w / 2, y: y + h / 2)
            try await app.waitForSheetElement("the link question") { $0.label == "Open in Browser" }
            try await app.click(label: "Open in Browser", role: "AXButton")
            try await app.waitForNoSheet()
            try await app.waitUntil("opened") { Self.text($0)["openedLinks"].strings == ["https://example.com/docs"] }

            // the right-click menu of a link offers nothing that would open it without the question ("Open With", Quick Look of the
            // page) and nothing that edits. (Its "Open Link" is sent to the key window's text view, which asks like a click; an e2e
            // app has no key window, so choosing it here would do nothing.)
            let lines = try #require(try await app.contextMenu(x: x + w / 2, y: y + h / 2), "the link has a menu")
            #expect(lines.contains("Open Link") && lines.contains("Copy Link"), "\(lines)")
            for gone in ["Open With", "Quick Look", "Cut", "Paste", "Font", "Spelling", "Substitutions"] {
                #expect(!lines.contains { $0.hasPrefix(gone) }, "\(gone) is in the menu: \(lines)")
            }
        }
    }

    // MARK: limits and failures

    @Test("a binary file says so, an empty file says so, an unreadable file says so — none shows garbage or crashes")
    func notText() async throws {
        var binary = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        binary[100] = 0
        let fx = try Fixture.make([
            "blob.dat": .data(binary), "image.xyz": .data(Data([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0x0D, 0x49, 0x48, 0x44, 0x52])),
            "empty.txt": .file(""), "empty.swift": .file(""), "locked.txt": "secret words\n", "script.py": .data(Data([0x23, 0x0A, 0x00, 0x01, 0x02])),
        ])
        defer { fx.delete() }
        chmod(fx.path("locked.txt"), 0)
        defer { chmod(fx.path("locked.txt"), 0o644) }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // a file with a text name that holds binary: "Binary file", no matter the extension
            var t = try await Self.show(app, fx, "script.py", phase: "binary")
            #expect(t["message"].string == "Binary file")
            let onScreen = try await app.elements().contains { $0.value == "Binary file" || $0.label == "Binary file" }
            #expect(onScreen, "it is on screen too")
            try await Self.shoot(app, "P2-binary")
            // a file with no text name is not the text renderer's at all (the info card stays)
            try await app.click(identifier: Self.entry(fx, "blob.dat"))
            try await app.waitUntil("the card of blob.dat") { Self.preview($0)["title"].string == "blob.dat" }
            let blob = try await app.state()
            #expect(Self.preview(blob)["renderer"].string != "preview.text" || Self.text(blob)["state"].string == "binary")

            t = try await Self.show(app, fx, "empty.txt", phase: "empty")
            #expect(t["message"].string == "This file is empty.")
            t = try await Self.show(app, fx, "empty.swift", phase: "empty")
            #expect(t["message"].string == "This file is empty.")

            t = try await Self.show(app, fx, "locked.txt", phase: "unreadable")
            #expect(t["message"].string == "This file can’t be read.")
            #expect(Self.rows(try await app.state())["Lines"] == nil, "no facts about a file that was not read")
            // and the pane is still alive
            _ = try await Self.show(app, fx, "empty.txt", phase: "empty")
        }
    }

    @Test("a 5 MB log shows its first 1 MB with a note; a file of 30,000 lines shows 20,000; a one-line megabyte stays responsive")
    func hugeFiles() async throws {
        var log = ""
        log.reserveCapacity(5_100_000)
        var i = 0
        while log.utf8.count < 5_000_000 {
            log += "2026-12-12 10:\(String(format: "%02d", i % 60)):00 INFO request \(i) handled in \(i % 90)ms\n"
            i += 1
        }
        let shortLines = String(repeating: "x\n", count: 30_000)
        let minified = String(repeating: "a{b:c}", count: 200_000)  // 1.2 MB on one line
        let fx = try Fixture.make(["big.log": .file(log), "lines.txt": .file(shortLines), "min.js": .file(minified)])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            let began = Date()
            var t = try await Self.show(app, fx, "big.log")
            let took = Date().timeIntervalSince(began)
            print("P2-TIMING big.log ready after \(took) s")
            #expect(took < 8, "a megabyte of log is on screen within seconds: \(took) s")
            #expect(t["truncated"].bool == true && t["byteLimited"].bool == true)
            #expect(t["note"].string == "Showing the first 1 MB", "\(t["note"])")
            let length = t["length"].int ?? 0
            #expect(length <= 1_000_000 && length > 900_000, "about a megabyte of text, not five: \(length)")
            #expect(t["string"].string?.hasPrefix("2026-12-12 10:00:00 INFO request 0 handled in 0ms\n") == true)
            #expect(t["linesLabel"].string?.hasSuffix("+") == true, "the Lines row says there is more: \(t["linesLabel"])")
            #expect(Self.rows(try await app.state())["Lines"]?.hasSuffix("+") == true)
            let onScreen = try await app.elements().contains { $0.role == "AXStaticText" && $0.value == "Showing the first 1 MB" }
            #expect(onScreen, "the note is on screen")
            try await Self.shoot(app, "P2-truncated")

            t = try await Self.show(app, fx, "lines.txt")
            #expect(t["lineLimited"].bool == true && t["shownLines"].int == 20_000)
            #expect(t["note"].string == "Showing the first \(20_000.formatted()) lines", "\(t["note"])")
            #expect(t["linesLabel"].string == 30_000.formatted(), "the whole file was read, so its length is exact: \(t["linesLabel"])")

            let started = Date()
            t = try await Self.show(app, fx, "min.js", timeout: 20)
            #expect(t["state"].string == "ready")
            #expect((t["linesCut"].int ?? 0) >= 1, "a line of a million characters is cut: \(t["linesCut"])")
            #expect((t["length"].int ?? Int.max) < 10_000, "…to something an NSTextView can lay out: \(t["length"])")
            #expect(Date().timeIntervalSince(started) < 20)
            // and the app still answers
            _ = try await Self.show(app, fx, "lines.txt")
        }
    }

    @Test("Markdown that is built to be slow stays quick: a 19,000-row table shows its first rows, a 200-column table is text, 20,000 tasks render")
    func hostileMarkdown() async throws {
        func table(_ rows: Int, _ columns: Int) -> String {
            "|" + String(repeating: " h |", count: columns) + "\n|" + String(repeating: "---|", count: columns) + "\n"
                + String(repeating: "|" + String(repeating: " c |", count: columns) + "\n", count: rows)
        }
        let fx = try Fixture.make([
            "long.md": .file("Before\n\n" + table(19_000, 3) + "\nAfter\n"), "wide.md": .file(table(5, 200)), "sheet.md": .file(table(1_000, 60)),
            "many.md": .file(String(repeating: table(40, 5) + "\ntext between\n\n", count: 300)),
            "tasks.md": .file(String(repeating: "- [ ] a\n", count: 19_000)),
            "quotes.md": .file(String(repeating: "> ", count: 3_000) + "deep\n\n" + String(repeating: String(repeating: ">", count: 24) + " text\n\n", count: 3_000)),
            "small.md": .file("# ok\n"),
        ])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            /// Shows the file and says how long it took until the renderer was ready AND the app answered again.
            func timed(_ name: String) async throws -> JSONValue {
                let began = Date()
                let t = try await Self.show(app, fx, name, timeout: 60)
                _ = try await app.state()
                let took = Date().timeIntervalSince(began)
                print("P2-TIMING \(name) ready after \(took) s")
                // (a text table is laid out whole on the main thread: uncut, these took 6 to 16 seconds)
                #expect(took < 5, "\(name) is on screen and the app answers within seconds: \(took) s")
                return t
            }

            // a long table: its header and first rows are a real table, a line under it says how many there are
            var t = try await timed("long.md")
            var md = t["markdown"]
            #expect(md["tables"].int == 1 && md["tablesCut"].int == 1 && md["tablesAsText"].int == 0, "\(md)")
            let hidden = md["tableRowsHidden"].int ?? 0
            #expect(hidden > 18_000 && hidden < 19_000, "most of the 19,000 rows are left out: \(hidden)")
            let shown = 19_000 - hidden
            let all = t["string"].string ?? ""
            #expect(all.hasPrefix("Before\nh\nh\nh\nc\n"), "the text before the table, then its cells")
            #expect(all.contains("Showing the first \(shown.formatted()) of \(19_000.formatted()) rows. Source has them all."), "\(all.suffix(120))")
            #expect(all.hasSuffix("After"), "what comes after the table is still there")
            #expect(t["length"].int == all.count, "and nothing more than that is in the view: \(t["length"])")
            try await Self.shoot(app, "P2-long-table")
            // Source has every row
            try await app.click(label: "Source", role: "AXRadioButton")
            try await app.waitUntil("the source of the long table") { Self.text($0)["mode"].string == "source" }
            #expect(Self.text(try await app.state())["gutter"]["lines"].int == 19_006)
            try await app.click(label: "Rendered", role: "AXRadioButton")
            try await app.waitUntil("rendered again") { Self.text($0)["mode"].string == "rendered" }

            // tables too wide for any pane: their rows as text, with a line that says why
            t = try await timed("wide.md")
            md = t["markdown"]
            #expect(md["tables"].int == 1 && md["tablesAsText"].int == 1 && md["tablesCut"].int == 0, "\(md)")
            #expect(t["string"].string?.hasPrefix("h | h | h") == true)
            #expect(t["string"].string?.contains("A table of 200 columns is shown as text.") == true)
            t = try await timed("sheet.md")
            #expect(t["markdown"]["tablesAsText"].int == 1)

            // many tables: the first ones are tables, the rest text; nothing is left out
            t = try await timed("many.md")
            md = t["markdown"]
            #expect((md["tables"].int ?? 0) >= 300 && (md["tablesAsText"].int ?? 0) > 200 && (md["tablesAsText"].int ?? 0) < (md["tables"].int ?? 0), "\(md)")
            #expect(md["tableRowsHidden"].int == 0 || md["tablesCut"].int == 1, "at most the table at the edge of the budget is cut: \(md)")

            t = try await timed("tasks.md")
            #expect(t["markdown"]["tasksOpen"].int == 19_000)
            t = try await timed("quotes.md")
            #expect((t["markdown"]["paragraphs"].int ?? 0) > 3_000)

            // and an ordinary file after all that
            t = try await timed("small.md")
            #expect(t["string"].string == "ok")
        }
    }

    @Test("find in the text: the find bar searches the preview, survives the file changing, and a mode switch starts at the top with nothing selected")
    func findAndSwitch() async throws {
        let body = (1...3_000).map { "needle line \($0) of the log" }.joined(separator: "\n")
        let list = (1...400).map { "- needle item \($0)" }.joined(separator: "\n")
        let fx = try Fixture.make(["a.log": .file(body + "\n"), "b.md": .file(list + "\n")])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var t = try await Self.show(app, fx, "a.log")
            #expect(t["findBarShown"].bool == false)
            #expect(try await app.command("preview.text.find"))
            try await app.waitUntil("the find bar is up") { Self.text($0)["findBarShown"].bool == true }
            try await app.type("needle")
            let typed = try await app.waitForElement("the find bar's field holds what was typed") { $0.role == "AXTextField" && $0.value == "needle" }
            #expect(typed.identifier != "search.field", "it is the preview's own field, not the toolbar's search")
            #expect(try await app.state().pane.path == fx.path, "and nothing searched the folder")

            // the file shrinks to one line under the open find bar: the preview follows and the bar still works
            try fx.write("a.log", "short needle\n")
            try await app.waitUntil(timeout: 60, "the new text is shown") { Self.text($0)["string"].string == "short needle" }
            try await app.type("s")
            _ = try await app.waitForElement("typing goes on") { $0.role == "AXTextField" && $0.value == "needles" }
            t = Self.text(try await app.state())
            #expect(t["state"].string == "ready" && t["findBarShown"].bool == true && t["scrollOffset"].double == 0)

            // Markdown: select everything in the rendered text, then switch — the selection belonged to the old text
            t = try await Self.show(app, fx, "b.md")
            // (the text is longer than the pane: its middle is off screen, so the click goes to its first lines)
            let whole = try #require(try await app.element(identifier: "preview.text.view")).frame
            try await app.click(x: whole.minX + 60, y: whole.minY + 40)
            try await app.waitUntil("the text has the keyboard") { Self.text($0)["firstResponder"].bool == true }
            try await app.key("cmd+a")
            try await app.waitUntil("everything is selected") { (Self.text($0)["selectedLength"].int ?? 0) > 1_000 }
            #expect(try await app.command("preview.text.find"))
            try await app.waitUntil("the find bar is up") { Self.text($0)["findBarShown"].bool == true }
            try await app.type("item 4")
            #expect(try await app.command("preview.text.toggle-markdown"))
            try await app.waitUntil("the source is shown") { Self.text($0)["mode"].string == "source" }
            t = Self.text(try await app.state())
            #expect(t["string"].string?.hasPrefix("- needle item 1\n") == true)
            #expect(t["scrollOffset"].double == 0, "the first line is under the find bar, not behind it: \(t["scrollOffset"])")
            #expect((t["selectedLength"].int ?? 0) < 1_000, "the old selection is gone: \(t["selectedLength"])")
            #expect(try await app.command("preview.text.toggle-markdown"))
            try await app.waitUntil("rendered again") { Self.text($0)["mode"].string == "rendered" && Self.text($0)["findBarShown"].bool == true }
            #expect(Self.text(try await app.state())["scrollOffset"].double == 0)
        }
    }

    @Test("arrowing through text files faster than they load: the ones stepped past are cancelled, only the last one is read, no renderer is left behind")
    func fastArrowing() async throws {
        var tree: [String: Fixture.Node] = [:]
        for index in 0..<40 { tree[String(format: "log-%02d.log", index)] = .file(String(repeating: "line \(index)\n", count: 2_000)) }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        // every load waits 400 ms once it has its slot: far slower than the arrow key
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_PREVIEW_DELAY_MS": "400"]) { app in
            try await Self.show(app, fx, "log-00.log")
            let started = Date()
            for _ in 1..<40 { try await app.key("down") }
            let elapsed = Date().timeIntervalSince(started)
            try await app.waitUntil("the last file is shown") {
                Self.preview($0)["title"].string == "log-39.log" && Self.text($0)["state"].string == "ready" && Self.text($0)["string"].string?.hasPrefix("line 39\n") == true
            }
            try await app.waitUntil("the renderers stepped past are gone") { $0.feature("preview-text")["liveRenderers"].int == 1 }
            try await app.waitUntil("nothing is still loading") { $0.feature("preview-text")["inFlight"].int == 0 }
            let stats = try await app.state().feature("preview-text")
            let loaded = stats["loaded"].int ?? -1, peak = stats["peakInFlight"].int ?? -1
            #expect(loaded >= 2 && loaded <= 4, "the first and the last file, not the 38 in between: \(stats)")
            #expect(peak <= 2, "never more than two loads at once: \(stats)")
            #expect((stats["cancelled"].int ?? 0) + loaded == (stats["requests"].int ?? -1), "every other request was cancelled: \(stats)")
            // the main thread answered every arrow key at once (39 driver round trips), it never waited for a load
            #expect(elapsed < 39 * 0.4, "39 arrow keys took \(elapsed) s")
        }
    }

    // MARK: the keyboard, the menus and split view

    /// A click near the top of the text: it takes the keyboard. (The element's frame is the whole text, taller than the pane.)
    static func focusText(_ app: SuperExplorerApp) async throws {
        let whole = try #require(try await app.element(identifier: "preview.text.view")).frame
        try await app.click(x: whole.minX + 60, y: whole.minY + 16)
        try await app.waitUntil("the text has the keyboard") { text($0)["firstResponder"].bool == true }
    }

    static func selected(_ state: AppState, pane: Int = 0) -> [String] {
        let panes = state.focusedWindow?.activeTab?.panes ?? []
        guard panes.indices.contains(pane) else { return [] }
        return panes[pane].selection.map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    @Test("a file that stops being text while it is being read gives the keyboard back to the list; Find in Preview is in the Edit menu")
    func keyboardAndMenus() async throws {
        let fx = try Fixture.make(["a.md": .file("# one\n"), "b.txt": "two"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.show(app, fx, "a.md")
            let find = try await app.menu(["Edit", "Find in Preview"], perform: false)
            #expect(find.found && find.enabled)
            let source = try await app.menu(["View", "Show Markdown Source"], perform: false)
            #expect(source.found && source.enabled)

            try await Self.focusText(app)
            try fx.write("a.md", "")
            try await app.waitUntil(timeout: 60, "the message") { Self.text($0)["state"].string == "empty" }  // FSEvents lags on a busy Mac
            #expect(try await app.menu(["Edit", "Find in Preview"], perform: false).enabled == false)
            #expect(try await app.menu(["View", "Show Markdown Source"], perform: false).enabled == false)
            try await app.key("down")
            try await app.waitUntil("↓ moves the list's selection") { Self.selected($0) == ["b.txt"] }
        }
    }

    @Test("split view: the pane previews the active pane's file; reading it leaves that pane active; ⌥⌘← and ⇧⌘P give the keyboard back to a list")
    func splitView() async throws {
        let fx = try Fixture.make(["a.txt": "alpha", "b.txt": "beta", "c.txt": "gamma"])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await app.key("ctrl+cmd+2")
            try await SplitViewTests.waitForLayout(app, "right", panes: 2)
            func shows(_ string: String) async throws {
                try await app.waitUntil("the pane shows \(string)") {
                    Self.text($0)["string"].string == string && $0.feature("preview-text")["liveRenderers"].int == 1
                }
            }
            try await SplitViewTests.click(app, fx.path("a.txt"), inPane: 1)
            try await shows("alpha")
            try await SplitViewTests.click(app, fx.path("b.txt"), inPane: 2)
            try await shows("beta")

            // a click into the preview belongs to no pane: the active one stays the active one
            try await Self.focusText(app)
            #expect(try await SplitViewTests.activeNumber(app) == 2)

            try await app.key("cmd+opt+left")
            try await SplitViewTests.waitForActive(app, 1)
            try await shows("alpha")
            #expect(Self.text(try await app.state())["firstResponder"].bool == false, "the keyboard left the text with its file")

            // hiding the pane while the text has the keyboard: the active pane's list gets it, not nobody
            try await Self.focusText(app)
            try await app.key("cmd+shift+p")
            try await app.waitUntil("the pane is hidden") { Self.preview($0)["shown"].bool == false }
            try await app.key("down")
            try await app.waitUntil("↓ moves the selection of pane 1") { Self.selected($0, pane: 0) == ["b.txt"] }
        }
    }

    // MARK: following the file

    @Test("the text follows the file: an edit on disk updates the preview; a folder or a picture is not the text renderer's")
    func following() async throws {
        let fx = try Fixture.make(["a.txt": "one\n", "Folder": .folder, "pic.png": .data(P1_PreviewPaneTests.png(40, 30))])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            var t = try await Self.show(app, fx, "a.txt")
            #expect(t["string"].string == "one")
            try fx.write("a.txt", "one\ntwo\nthree\n")
            try await app.waitUntil(timeout: 60, "the new text is shown") { Self.text($0)["string"].string == "one\ntwo\nthree" }
            t = Self.text(try await app.state())
            #expect(t["lines"].int == 3)
            try await app.waitUntil(timeout: 60, "the Lines row follows") { Self.rows($0)["Lines"] == "3" }

            try await app.click(identifier: Self.entry(fx, "Folder"))
            try await app.waitUntil("a folder card") { Self.preview($0)["title"].string == "Folder" && Self.preview($0)["renderer"].string == nil }
            try await app.click(identifier: Self.entry(fx, "pic.png"))
            try await app.waitUntil("the picture") { Self.preview($0)["renderer"].string == "preview.image" }
            // …and back: a fresh text view
            t = try await Self.show(app, fx, "a.txt")
            #expect(t["lines"].int == 3)
        }
    }
}
