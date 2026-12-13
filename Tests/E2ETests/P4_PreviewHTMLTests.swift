import AppKit
import E2EKit
import Foundation
import Testing

/// P4 — HTML in the preview pane. Every test launches the real `dist/Super Explorer.app` on a fixture, selects a page with a real
/// click and reads what the renderer says about itself (`features.preview.rendererState`: what was served, what the navigation
/// delegate allowed and refused) next to what the outside world saw: a listener on the loopback interface that the fixture pages try
/// to reach in every way a page can. Nothing in these tests leaves this Mac.
@Suite("P4 · Preview HTML: scripts and the network are off")
struct P4_PreviewHTMLTests {
    // MARK: fixtures

    static let png = P1_PreviewPaneTests.png(48, 32)

    /// An ordinary page: a title, text with accents and no `charset`, a style sheet and a picture from its own folder.
    static let page = """
        <!doctype html>
        <html><head><title>Quarterly report</title><link rel="stylesheet" href="style.css"></head>
        <body><h1>Quarterly report</h1><p>Café revenue is up 12 % — très bien.</p><img src="img/chart.png" alt="chart"></body></html>
        """

    static func site() -> [String: Fixture.Node] {
        [
            "report.html": .file(page), "style.css": "body{font:16px -apple-system;margin:24px} h1{color:#0a5}",
            "img/chart.png": .data(png), "old.htm": "<title>Old page</title><p>An .htm file</p>", "notes.txt": "plain text",
            "drawing.svg": #"<svg xmlns="http://www.w3.org/2000/svg" width="40" height="40"><rect width="40" height="40" fill="teal"/></svg>"#,
        ]
    }

    /// Everything a page can try. `remote` is the loopback listener; `hints` adds the `preconnect` / `prefetch` links (the content
    /// rule list is the wall that stops those, so the run without the rule list leaves them out).
    static func hostilePage(remote: String, hints: Bool = true) -> String {
        """
        <!doctype html>
        <html><head><title>Security fixture</title>
        \(hints ? "<link rel=\"preconnect\" href=\"\(remote)\"><link rel=\"dns-prefetch\" href=\"\(remote)\"><link rel=\"prefetch\" href=\"\(remote)/prefetch\"><link rel=\"preload\" as=\"image\" href=\"\(remote)/preload.png\">" : "")
        <meta http-equiv="refresh" content="0;url=\(remote)/refresh">
        <link rel="stylesheet" href="\(remote)/remote.css">
        <script src="\(remote)/remote.js"></script>
        <script src="local.js"></script>
        <script>
          document.title = "SCRIPT RAN";
          fetch("\(remote)/fetch");
          new Image().src = "\(remote)/script-image.png";
          navigator.sendBeacon && navigator.sendBeacon("\(remote)/beacon");
          window.open("\(remote)/popup");
          location.href = "\(remote)/location";
        </script>
        <style>@import url("\(remote)/import.css"); body { background-image: url("\(remote)/background.png") } @font-face { font-family: x; src: url("\(remote)/font.woff") }</style>
        </head><body onload="document.title = 'ONLOAD RAN'">
        <a href="other.html" ping="\(remote)/ping" style="display:block;height:260px;background:#dfe8ff">a link to another page</a>
        <a href="\(remote)/link" style="display:block;height:260px;background:#ffe9d6">a link to the network</a>
        <h1>Security fixture</h1>
        <img src="\(remote)/pixel.png" onerror="document.title = 'ONERROR RAN'">
        <img srcset="\(remote)/srcset.png 2x">
        <picture><source srcset="\(remote)/picture.png"><img alt=""></picture>
        <iframe src="\(remote)/frame.html"></iframe>
        <iframe src="other.html"></iframe>
        <iframe srcdoc="<img src='\(remote)/srcdoc.png'>"></iframe>
        <object data="\(remote)/object"></object>
        <embed src="\(remote)/embed">
        <video src="\(remote)/video.mp4" autoplay muted></video>
        <audio src="\(remote)/audio.mp3" autoplay></audio>
        <form action="\(remote)/form" method="post"><input name="q"><button>send</button></form>
        <svg width="10" height="10"><image href="\(remote)/svg-image.png" width="10" height="10"/></svg>
        <img src="../outside.png">
        <img src="/etc/hosts">
        <img src="file:///etc/hosts">
        <img src="local.png">
        </body></html>
        """
    }

    static func hostileSite(remote: String, hints: Bool = true) -> [String: Fixture.Node] {
        [
            "site/index.html": .file(hostilePage(remote: remote, hints: hints)), "site/other.html": "<title>Other</title><p>other page</p>",
            "site/local.js": "document.title = 'LOCAL SCRIPT RAN'", "site/local.png": .data(png), "outside.png": .data(png),
        ]
    }

    // MARK: helpers

    static func select(_ app: SuperExplorerApp, _ fx: Fixture, _ name: String, expecting state: String = "loaded") async throws {
        try await app.click(identifier: P4.entry(fx, name))
        let title = (name as NSString).lastPathComponent
        try await app.waitUntil(timeout: 20, "\(name) is \(state) in the preview") {
            P4.preview($0)["title"].string == title && P4.preview($0)["renderer"].string == "preview.html" && P4.renderer($0)["state"].string == state
        }
    }

    /// What the scheme handler answered, as "status name" ("200 index.html", "403 outside.png").
    static func served(_ state: AppState) -> [String] {
        P4.renderer(state)["served"].array.map { "\($0["status"].int ?? 0) \((($0["path"].string ?? "") as NSString).lastPathComponent)" }
    }

    static func blocked(_ state: AppState) -> [String] {
        P4.renderer(state)["blocked"].array.map { "\($0["reason"].string ?? "") \(URL(string: $0["url"].string ?? "")?.lastPathComponent ?? "")" }
    }

    /// Give a page that has finished loading a moment to do what it should not: `didFinish` has fired and the last picture of the
    /// page (a local one) was served, so anything the page was going to ask for has been asked for. A negative can only be waited out.
    static func settle() async throws { try await Task.sleep(for: .milliseconds(700)) }

    /// A file of `bytes` that takes no room on disk: `head` and then a hole.
    static func sparse(_ path: String, head: String, bytes: UInt64) throws {
        FileManager.default.createFile(atPath: path, contents: Data(head.utf8))
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: path))
        try handle.truncate(atOffset: bytes)
        try handle.close()
    }

    // MARK: the page and its source

    @Test("an HTML file is drawn in the pane with its own style sheet and pictures; Rendered / Source switches to its source and back")
    func renderedAndSource() async throws {
        let fx = try Fixture.make(Self.site())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "report.html")
            try await app.waitUntil("the page's files were served") { Self.served($0).count == 3 }
            var state = try await app.state()
            var r = P4.renderer(state)
            #expect(r["title"].string == "Quarterly report", "the page's own <title>: it was parsed by the web view")
            #expect(Self.served(state) == ["200 report.html", "200 style.css", "200 chart.png"], "the page, its style sheet and its picture — \(Self.served(state))")
            #expect(r["mode"].string == "rendered" && r["pageShown"].bool == true && r["sourceShown"].bool == false)
            #expect(r["address"].string == "file://\(fx.path("report.html"))", "the file's address, for reading only")
            #expect(r["note"].string == "Scripts and network requests are off in the preview. Open in a browser to run it.")
            #expect(r["url"].string?.hasPrefix("se-preview://local\(fx.path("report.html"))?v=") == true, "\(r["url"])")
            // a small page is laid out wide and scaled to the pane, never below 60 % (Hap's Q2.9)
            #expect(r["boxWidth"].double == 268, "the pane's 300 pt minus its margins — \(r["boxWidth"])")
            #expect(abs((r["scale"].double ?? 0) - 0.6) < 0.001, "\(r["scale"])")
            // the card under it is still the file's: name, kind and size, the rows, the buttons
            #expect(P4.preview(state)["subtitle"].string?.hasPrefix("HTML") == true, "\(P4.preview(state)["subtitle"])")
            #expect(P4.preview(state)["width"].double == 300, "the renderer never resizes the pane")

            // on screen: the switch, the address, the note
            var els = try await app.elements()
            let switchButtons = els.filter { $0.role == "AXRadioButton" && ["Rendered", "Source"].contains($0.label) }
            #expect(switchButtons.map(\.label) == ["Rendered", "Source"], "the Rendered / Source switch — \(switchButtons)")
            #expect(switchButtons.first?.value == "1", "Rendered is the selected one")
            #expect(els.text(identifier: "preview.html.address") == "file://\(fx.path("report.html"))")
            #expect(els.text(identifier: "preview.html.note")?.hasPrefix("Scripts and network requests are off") == true)
            let pageFrame = try #require(els.with(identifier: "preview.html.page")).frame
            let pane = try #require(els.with(identifier: "preview.pane")).frame
            #expect(pageFrame.minX >= pane.minX && pageFrame.maxX <= pane.maxX, "the page stays inside the pane: \(pageFrame) in \(pane)")

            // Source: a real click on the switch
            try await app.click(label: "Source", role: "AXRadioButton")
            try await app.waitUntil("the source is shown") { P4.renderer($0)["mode"].string == "source" && P4.renderer($0)["sourceState"].string == "loaded" }
            state = try await app.state()
            r = P4.renderer(state)
            #expect(r["source"].string == Self.page, "the file's text, as it is")
            #expect(r["sourceShown"].bool == true && r["pageShown"].bool == false)
            #expect(r["note"].string == "", "the note about scripts belongs to the rendered page; a short file has no 'Showing the first…' line")
            els = try await app.elements()
            #expect(els.first { $0.role == "AXRadioButton" && $0.label == "Source" }?.value == "1")
            #expect(els.with(identifier: "preview.html.source")?.value.hasPrefix("<!doctype html>") == true, "the text view holds it")

            // and back: the page was kept, not loaded again
            try await app.click(label: "Rendered", role: "AXRadioButton")
            try await app.waitUntil("the page is back") { P4.renderer($0)["mode"].string == "rendered" && P4.renderer($0)["pageShown"].bool == true }
            #expect(P4.renderer(try await app.state())["allowed"].int == 1, "one load: switching back shows the page that was there")
            #expect(try await app.command("preview.html.source"), "the switch is a command too")
            try await app.waitUntil("source again") { P4.renderer($0)["mode"].string == "source" }

            // another page starts on Rendered again; .htm is HTML too
            try await Self.select(app, fx, "old.htm")
            state = try await app.state()
            #expect(P4.renderer(state)["mode"].string == "rendered" && P4.renderer(state)["title"].string == "Old page")
            // what is not HTML keeps its own preview
            try await app.click(identifier: P4.entry(fx, "drawing.svg"))
            try await app.waitUntil("an SVG is a picture") { P4.preview($0)["title"].string == "drawing.svg" && P4.preview($0)["renderer"].string == "preview.image" }
            try await app.click(identifier: P4.entry(fx, "notes.txt"))
            try await app.waitUntil("a text file is not HTML") { P4.preview($0)["title"].string == "notes.txt" && P4.preview($0)["renderer"].string != "preview.html" }
            #expect(try await app.command("preview.html.source") == false, "no HTML in the pane: the command does nothing")
            try await app.waitUntil("the web view went with its page") { $0.feature("preview-html")["liveWebViews"].int == 0 && $0.feature("preview-html")["liveRenderers"].int == 0 }
        }
    }

    @Test("a page that is edited on disk is drawn again, in the mode the user chose")
    func editedPage() async throws {
        let fx = try Fixture.make(Self.site())
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            try await Self.select(app, fx, "report.html")
            try await app.command("preview.html.source")
            try await app.waitUntil("source") { P4.renderer($0)["sourceState"].string == "loaded" }
            let made = try await app.state().feature("preview-html")["webViewsMade"].int
            // a later modification date, as an editor's save gives
            try fx.write("report.html", "<title>Second draft</title><p>changed</p>")
            let later = Date().addingTimeInterval(5)
            try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: fx.path("report.html"))
            try fx.write("touch.txt", "the folder changed")
            try await app.waitUntil(timeout: 15, "the new source") { P4.renderer($0)["source"].string == "<title>Second draft</title><p>changed</p>" }
            #expect(P4.renderer(try await app.state())["mode"].string == "source", "the mode is kept")
            try await app.command("preview.html.rendered")
            try await app.waitUntil(timeout: 15, "the new page") { P4.renderer($0)["title"].string == "Second draft" }
            #expect(try await app.state().feature("preview-html")["webViewsMade"].int == made, "the same web view drew it")
        }
    }

    // MARK: security

    @Test("the security fixture: a script, a remote picture, a remote frame, fetch — and every other way out — reach nothing")
    func securityFixture() async throws {
        let listener = try LoopbackListener()
        defer { listener.stop() }
        try await listener.knock()
        #expect(listener.requests == ["GET /knock HTTP/1.1"], "the listener hears what reaches it")
        let fx = try Fixture.make(Self.hostileSite(remote: "http://127.0.0.1:\(listener.port)"))
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("site")) { app in
            try await Self.select(app, fx, "site/index.html")
            try await app.waitUntil("the page was read to its end") { Self.served($0).contains("200 local.png") }
            try await Self.settle()
            var state = try await app.state()
            var r = P4.renderer(state)

            // how the web view is set up
            #expect(r["javaScript"].bool == false, "JavaScript is off")
            #expect(r["persistentStore"].bool == false, "a non-persistent data store")
            #expect(r["ruleList"].bool == true, "the content rule list is installed")
            #expect(r["policy"].bool == true && r["proxied"].bool == true)
            #expect(state.feature("preview-html")["ruleList"].string == "installed")

            // no script ran: the page's title is the one in its markup
            #expect(r["title"].string == "Security fixture", "a script, onload or onerror changed the title: \(r["title"])")
            // the navigation delegate: ONE navigation was allowed — the page itself — and nothing else got as far as asking
            #expect(r["allowed"].int == 1, "exactly the page's own load")
            // (a frame the policy emptied asks to show `about:blank`, which is refused like everything else: that is all the delegate saw)
            #expect(r["popupsBlocked"].int == 0 && Self.blocked(state).allSatisfy { $0 == "otherScheme blank" || $0 == "otherScheme srcdoc" },
                "the frames, the refresh and the pop-up never got as far as a navigation to anywhere: \(Self.blocked(state))")
            let refusedAtLoad = Self.blocked(state)
            #expect(r["url"].string?.contains("/site/index.html") == true, "still the page it was asked to show: \(r["url"])")
            // what was read from disk: the page and the picture of its own folder; the picture OUTSIDE the folder was refused
            let served = Self.served(state)
            #expect(served.filter { $0.hasPrefix("200") }.sorted() == ["200 index.html", "200 local.png"], "\(served)")
            #expect(served.contains("403 outside.png"), "../outside.png is outside the page's folder — \(served)")
            #expect(served.contains("403 hosts"), "/etc/hosts is not in the page's folder either — \(served)")
            #expect(!served.contains { $0.contains("local.js") || $0.contains("other.html") }, "no script and no frame was even asked for — \(served)")
            // and the network heard nothing
            #expect(listener.requests == ["GET /knock HTTP/1.1"], "the page reached the listener: \(listener.requests)")

            // a click on a link does nothing: neither the local one nor the remote one
            let web = try #require(try await app.element(identifier: "preview.html.page")).frame
            for y in [40.0, 200.0] {
                try await app.click(x: Double(web.midX), y: Double(web.minY) + y)
            }
            try await Self.settle()
            state = try await app.state()
            r = P4.renderer(state)
            #expect(r["allowed"].int == 1 && Self.blocked(state) == refusedAtLoad, "a click never reaches the page: \(Self.blocked(state))")
            #expect(r["title"].string == "Security fixture" && r["url"].string?.contains("/site/index.html") == true)
            #expect(listener.requests == ["GET /knock HTTP/1.1"], "a click reached the listener: \(listener.requests)")
            #expect(state.pane.selectedNames == ["index.html"], "and the list still has the file selected")
        }
    }

    /// The walls are independent: take some away (an e2e-only switch) and the ones left still hold.
    @Test(
        "each wall holds alone",
        arguments: [
            // (walls off, preconnect / prefetch hints in the page, what the delegate must have refused)
            ("csp", true, ["network frame.html", "network refresh"]),  // the rule list + the delegate, no Content-Security-Policy
            ("rules", false, []),  // the Content-Security-Policy alone, no rule list
            ("proxy", true, []),  // everything but the black-hole proxy
        ])
    func eachWall(off: String, hints: Bool, refused: [String]) async throws {
        let listener = try LoopbackListener()
        defer { listener.stop() }
        let fx = try Fixture.make(Self.hostileSite(remote: "http://127.0.0.1:\(listener.port)", hints: hints))
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("site"), env: ["SE_HTML_WALLS_OFF": off]) { app in
            try await Self.select(app, fx, "site/index.html")
            try await app.waitUntil("the page was read to its end") { Self.served($0).contains("200 local.png") }
            try await Self.settle()
            let state = try await app.state()
            let r = P4.renderer(state)
            #expect(r["policy"].bool == (off != "csp") && r["ruleList"].bool == (off != "rules") && r["proxied"].bool == (off != "proxy"), "the switch took: \(r)")
            #expect(listener.requests.isEmpty, "without \(off) the page reached the listener: \(listener.requests)")
            #expect(r["title"].string == "Security fixture", "JavaScript is off whatever else is: \(r["title"])")
            #expect(r["allowed"].int == 1)
            for item in refused { #expect(Self.blocked(state).contains(item), "the delegate refused \(item) — \(Self.blocked(state))") }
            #expect(Self.served(state).filter { $0.hasPrefix("200") }.sorted() == ["200 index.html", "200 local.png"], "\(Self.served(state))")
        }
    }

    @Test("the navigation delegate alone: with the policy and the rule list gone and clicks let through, every navigation is still refused and counted — and the listener can tell")
    func theDelegateAlone() async throws {
        let listener = try LoopbackListener()
        defer { listener.stop() }
        let fx = try Fixture.make(Self.hostileSite(remote: "http://127.0.0.1:\(listener.port)", hints: false))
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path("site"), env: ["SE_HTML_WALLS_OFF": "csp,rules,proxy,input"]) { app in
            try await Self.select(app, fx, "site/index.html")
            try await app.waitUntil("the page was read to its end") { Self.served($0).contains("200 local.png") }
            try await app.waitUntil("the frames and the refresh were refused") {
                let b = Self.blocked($0)
                return b.contains("network frame.html") && b.contains("network refresh") && b.contains("subframe other.html")
            }
            var state = try await app.state()
            var r = P4.renderer(state)
            #expect(r["allowed"].int == 1, "one navigation: the page")
            #expect(r["javaScript"].bool == false && r["title"].string == "Security fixture", "still no script: \(r["title"])")
            #expect(Self.blocked(state).contains("network object") && Self.blocked(state).contains("network embed"), "\(Self.blocked(state))")
            #expect(!Self.served(state).contains { $0.hasPrefix("200") && ($0.contains("other.html") || $0.contains("local.js") || $0.contains("outside")) }, "\(Self.served(state))")
            // this is what the two walls that were taken away are for — and the proof that the listener would have told:
            try await app.waitUntil("without them a remote picture does load") { _ in listener.requests.contains("GET /pixel.png HTTP/1.1") }
            #expect(!listener.requests.contains { $0.contains("frame.html") || $0.contains("refresh") || $0.contains("fetch") || $0.contains(".js") || $0.contains("/form") },
                "nothing the delegate refused, and nothing a script would do, was fetched: \(listener.requests)")

            // clicks reach the page in this run: a link is a navigation, and it is refused
            let web = try #require(try await app.element(identifier: "preview.html.page")).frame
            try await app.click(x: Double(web.midX), y: Double(web.minY) + 40)
            try await app.waitUntil("the local link was refused") { Self.blocked($0).contains("alreadyLoaded other.html") }
            try await app.click(x: Double(web.midX), y: Double(web.minY) + 200)
            try await app.waitUntil("the remote link was refused") { Self.blocked($0).contains("network link") }
            state = try await app.state()
            r = P4.renderer(state)
            #expect(r["allowed"].int == 1 && r["title"].string == "Security fixture" && r["url"].string?.contains("/site/index.html") == true, "the page is still the page")
            #expect(!listener.requests.contains { $0.contains("/link") }, "the link was never fetched: \(listener.requests)")
        }
    }

    @Test("the black hole: with the policy and the rule list gone, a remote load is sent to the port nothing answers on, not to its host")
    func theBlackHole() async throws {
        // the test listens where the app's "proxy" is, so it hears the web view try it; `.invalid` never resolves, and is never asked for
        let listener = try LoopbackListener()
        defer { listener.stop() }
        let fx = try Fixture.make([
            "index.html": #"<title>Black hole</title><img src="http://remote.invalid/pixel.png"><link rel="stylesheet" href="https://remote.invalid/a.css"><img src="local.png">"#,
            "local.png": .data(Self.png),
        ])
        defer { fx.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_HTML_WALLS_OFF": "csp,rules", "SE_HTML_PROXY_PORT": "\(listener.port)"]) { app in
            try await Self.select(app, fx, "index.html")
            try await app.waitUntil(timeout: 20, "the load was sent to the proxy") { _ in listener.requests.contains("(socks5)") }
            #expect(listener.requests.allSatisfy { $0 == "(socks5)" || $0 == "(connection)" }, "only the proxy handshake, never a request: \(listener.requests)")
            #expect(P4.renderer(try await app.state())["proxied"].bool == true)
        }
    }

    // MARK: dark mode

    @Test("dark mode: a plain page stays dark on light — readable — and a page that knows dark mode is dark")
    func darkMode() async throws {
        let fx = try Fixture.make([
            "plain.html": "<title>Plain</title><h1>No colours set</h1><p>Black text needs a light page.</p>",
            "aware.html": #"<title>Aware</title><meta name="color-scheme" content="light dark"><h1>Follows the system</h1>"#,
        ])
        defer { fx.delete() }
        func luminance(_ hex: String?) -> Double? {
            guard let hex, hex.count == 7, let value = Int(hex.dropFirst(), radix: 16) else { return nil }
            return (0.2126 * Double(value >> 16 & 0xFF) + 0.7152 * Double(value >> 8 & 0xFF) + 0.0722 * Double(value & 0xFF)) / 255
        }
        try await SuperExplorerApp.withApp(startPath: fx.path, appearance: .dark) { app in
            #expect(try await app.state().windows.first?.appearance.lowercased().contains("dark") == true)
            try await Self.select(app, fx, "plain.html")
            try await app.waitUntil("the page is drawn") { !P4.renderer($0)["pageBackground"].isNull }
            let plain = P4.renderer(try await app.state())["pageBackground"].string
            #expect((luminance(plain) ?? 0) > 0.9, "a page that sets no colours is drawn on white, so its black text reads: \(plain ?? "nil")")
            try await Self.select(app, fx, "aware.html")
            try await app.waitUntil("the page is drawn") { !P4.renderer($0)["pageBackground"].isNull }
            let aware = P4.renderer(try await app.state())["pageBackground"].string
            #expect((luminance(aware) ?? 1) < 0.25, "a page that says it supports dark is dark: \(aware ?? "nil")")
        }
        try await SuperExplorerApp.withApp(startPath: fx.path, appearance: .light) { app in
            try await Self.select(app, fx, "aware.html")
            try await app.waitUntil("the page is drawn") { !P4.renderer($0)["pageBackground"].isNull }
            let aware = P4.renderer(try await app.state())["pageBackground"].string
            #expect((luminance(aware) ?? 0) > 0.9, "and light in light mode: \(aware ?? "nil")")
        }
    }

    // MARK: broken and huge files

    @Test("a file that can't be read, a file of noise and a 3 GB page: a plain message or a page, never a crash or a hang")
    func brokenAndHuge() async throws {
        var noise = [UInt8](repeating: 0, count: 4096)
        for i in noise.indices { noise[i] = UInt8(truncatingIfNeeded: i &* 131 &+ 7) }
        let fx = try Fixture.make(["noise.html": .data(Data(noise)), "locked.html": "<p>secret</p>", "empty.html": "", "ok.html": "<title>Fine</title><p>ok</p>"])
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fx.path("locked.html"))
            fx.delete()
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: fx.path("locked.html"))
        // 3 GB that take no room on disk: a real start, then a hole
        try Self.sparse(fx.path("huge.html"), head: "<!doctype html><title>Huge</title><p>start of a very long page</p>\n", bytes: 3 * 1024 * 1024 * 1024)

        try await SuperExplorerApp.withApp(startPath: fx.path) { app in
            // unreadable: one plain sentence, in both modes
            try await Self.select(app, fx, "locked.html", expecting: "failed")
            #expect(P4.renderer(try await app.state())["message"].string == "This file can’t be read.")
            #expect(try await app.elements().text(identifier: "preview.message") == "This file can’t be read.")
            try await app.command("preview.html.source")
            try await app.waitUntil("the source can't be read either") { P4.renderer($0)["sourceState"].string == "failed" }
            #expect(P4.renderer(try await app.state())["message"].string == "This file can’t be read.")

            // noise: WebKit shows what it can; nothing runs, nothing hangs
            try await Self.select(app, fx, "noise.html")
            try await Self.select(app, fx, "empty.html")
            #expect(P4.renderer(try await app.state())["message"].string == "")

            // huge: the page is not handed to the web view at all; its source is the first megabyte
            let start = Date()
            try await Self.select(app, fx, "huge.html", expecting: "tooBig")
            var r = P4.renderer(try await app.state())
            #expect(r["message"].string?.hasPrefix("This page is too big to preview here (3") == true, "\(r["message"])")
            #expect(r["hasWebView"].bool == false, "no web view was made for it")
            try await app.command("preview.html.source")
            try await app.waitUntil("the first megabyte") { P4.renderer($0)["sourceState"].string == "loaded" }
            r = P4.renderer(try await app.state())
            #expect(r["source"].string?.hasPrefix("<!doctype html><title>Huge</title>") == true)
            #expect(r["sourceLength"].int == 1024 * 1024, "1 MiB of it, not 3 GB: \(r["sourceLength"])")
            #expect(r["note"].string?.hasPrefix("Showing the first 1 MB of 3") == true, "\(r["note"])")
            #expect(Date().timeIntervalSince(start) < 10, "a 3 GB file costs a megabyte")

            // and the pane goes on working
            try await Self.select(app, fx, "ok.html")
            #expect(P4.renderer(try await app.state())["title"].string == "Fine")
        }
    }

    @Test("arrowing through a folder of pages: no web view is made for a page that was stepped past, and none is left behind")
    func fastArrowing() async throws {
        var tree: [String: Fixture.Node] = [:]
        for i in 1...12 { tree[String(format: "page-%02d.html", i)] = .file("<title>Page \(i)</title><h1>Page \(i)</h1>") }
        let fx = try Fixture.make(tree)
        defer { fx.delete() }
        // every page rests 120 ms + 1.5 s before its web view is made: the steps below are faster than that
        try await SuperExplorerApp.withApp(startPath: fx.path, env: ["SE_PREVIEW_DELAY_MS": "1500"]) { app in
            try await app.click(identifier: P4.entry(fx, "page-01.html"))
            for _ in 1..<12 { try await app.key("down") }
            try await app.waitUntil(timeout: 20, "the last page is drawn") {
                P4.preview($0)["title"].string == "page-12.html" && P4.renderer($0)["state"].string == "loaded" && P4.renderer($0)["title"].string == "Page 12"
            }
            let stats = try await app.state().feature("preview-html")
            #expect(stats["webViewsMade"].int == 1, "one web view, for the page the selection rested on — \(stats)")
            #expect(stats["liveRenderers"].int == 1 && stats["liveWebViews"].int == 1, "the renderers that were stepped past are gone — \(stats)")
        }
    }

    // MARK: screenshots

    @Test("light mode: a page in the pane, and its source")
    func lightScreenshot() async throws { try await screenshotRun(.light, suffix: "") }

    @Test("dark mode: the same, dark")
    func darkScreenshot() async throws { try await screenshotRun(.dark, suffix: "-dark") }

    private func screenshotRun(_ appearance: Appearance, suffix: String) async throws {
        var tree = Self.site()
        tree["Archive"] = .folder
        let fx = try Fixture.make(tree)
        let home = try Fixture.makeHome(["Projects": .folder])
        defer { fx.delete(); home.delete() }
        try await SuperExplorerApp.withApp(startPath: fx.path, home: home.path, appearance: appearance) { app in
            try await Self.select(app, fx, "report.html")
            try await app.waitUntil("the page is drawn") { !P4.renderer($0)["pageBackground"].isNull && Self.served($0).count == 3 }
            try await Task.sleep(for: .milliseconds(400))
            let file = try await P4.shoot(app, "P4-preview-html\(suffix)")
            let method = await app.lastScreenshotMethod
            #expect(method == .compositor || Display.flatScreenshotsAllowed, "the screenshot has no Liquid Glass in it")
            let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? 0
            #expect(size > 20_000, "the screenshot at \(file.path) looks empty (\(size) bytes)")

            try await app.click(label: "Source", role: "AXRadioButton")
            try await app.waitUntil("source") { P4.renderer($0)["sourceState"].string == "loaded" && P4.renderer($0)["sourceShown"].bool == true }
            try await Task.sleep(for: .milliseconds(300))
            _ = try await P4.shoot(app, "P4-preview-html-source\(suffix)")
        }
    }
}
