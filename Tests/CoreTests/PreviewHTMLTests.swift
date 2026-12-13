import Foundation
import Testing

@testable import SuperExplorerCore

@Suite("HTML preview — what is shown, what is refused")
struct PreviewHTMLTests {
    // MARK: which files

    @Test func htmlIsClaimedByExtensionOrType() {
        #expect(HTMLPreview.isHTML(ext: "html", contentType: nil))
        #expect(HTMLPreview.isHTML(ext: "HTM", contentType: nil))
        #expect(HTMLPreview.isHTML(ext: "xhtml", contentType: nil))
        #expect(HTMLPreview.isHTML(ext: "", contentType: "public.html"))
        #expect(!HTMLPreview.isHTML(ext: "svg", contentType: "public.svg-image"), "SVG stays with the image preview")
        #expect(!HTMLPreview.isHTML(ext: "txt", contentType: "public.plain-text"))
        #expect(!HTMLPreview.isHTML(ext: "webarchive", contentType: "com.apple.webarchive"), "a web archive can carry scripts and frames of other origins")
    }

    // MARK: addresses

    @Test func aPageIsServedUnderOurOwnSchemeAndItsPathComesBackExactly() throws {
        for path in ["/private/tmp/site/index.html", "/tmp/a b/ü ber#1?x.html", "/tmp/100%/page.html", "/tmp/日本語/ページ.html"] {
            let address = HTMLPreview.documentURL(for: URL(fileURLWithPath: path), version: 42)
            #expect(address.scheme == "se-preview" && address.host == "local", "\(address)")
            #expect(address.query == "v=42")
            #expect(HTMLPreview.path(of: address) == path, "\(address) → \(HTMLPreview.path(of: address) ?? "nil")")
        }
    }

    @Test func aRelativeLinkOfThePageResolvesBelowItsFolder() throws {
        let page = HTMLPreview.documentURL(for: URL(fileURLWithPath: "/tmp/site/index.html"), version: 1)
        let picture = try #require(URL(string: "img/logo.png", relativeTo: page)?.absoluteURL)
        #expect(HTMLPreview.path(of: picture) == "/tmp/site/img/logo.png")
        let up = try #require(URL(string: "../secret.png", relativeTo: page)?.absoluteURL)
        #expect(HTMLPreview.path(of: up) == "/tmp/secret.png", "the resolver, not the address, refuses what lies outside")
    }

    @Test func onlyOurSchemeAndHostNameAPath() throws {
        #expect(HTMLPreview.path(of: try #require(URL(string: "https://local/tmp/x.html"))) == nil)
        #expect(HTMLPreview.path(of: try #require(URL(string: "file:///tmp/x.html"))) == nil)
        #expect(HTMLPreview.path(of: try #require(URL(string: "se-preview://elsewhere/tmp/x.html"))) == nil)
        #expect(HTMLPreview.path(of: try #require(URL(string: "se-preview://local/tmp/a%00b.html"))) == nil, "a NUL would cut the path short in C")
        #expect(HTMLPreview.path(of: try #require(URL(string: "SE-PREVIEW://LOCAL/tmp/x.html"))) == "/tmp/x.html")
    }

    @Test func theAddressBarShowsTheFileURL() {
        #expect(HTMLPreview.addressLine(for: URL(fileURLWithPath: "/tmp/site/index.html")) == "file:///tmp/site/index.html")
    }

    // MARK: the navigation policy

    private let page = HTMLPreview.documentURL(for: URL(fileURLWithPath: "/tmp/site/index.html"), version: 7)

    @Test func theOneLoadOfThePageIsAllowed() {
        #expect(HTMLPreview.navigation(to: page, isMainFrame: true, expecting: page) == .allow)
    }

    @Test func everyNetworkNavigationIsRefusedWhoeverAsks() throws {
        for address in ["http://example.com/", "https://example.com/a", "HTTPS://EXAMPLE.COM/", "ws://example.com/s", "wss://example.com/s", "ftp://example.com/f"] {
            let url = try #require(URL(string: address))
            #expect(HTMLPreview.navigation(to: url, isMainFrame: true, expecting: page) == .block(.network), "\(address)")
            #expect(HTMLPreview.navigation(to: url, isMainFrame: false, expecting: nil) == .block(.network), "a frame: \(address)")
        }
    }

    @Test func otherSchemesAreRefused() throws {
        for address in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,<script>alert(1)</script>", "about:blank", "mailto:a@b.c", "x-apple-reminder://x", "blob:null/1"] {
            let url = try #require(URL(string: address))
            #expect(HTMLPreview.navigation(to: url, isMainFrame: true, expecting: page) == .block(.otherScheme), "\(address)")
        }
        #expect(HTMLPreview.navigation(to: nil, isMainFrame: true, expecting: page) == .block(.otherScheme))
    }

    @Test func aFrameIsRefusedEvenForALocalPage() {
        let other = HTMLPreview.documentURL(for: URL(fileURLWithPath: "/tmp/site/frame.html"), version: 7)
        #expect(HTMLPreview.navigation(to: other, isMainFrame: false, expecting: page) == .block(.subframe))
        #expect(HTMLPreview.navigation(to: page, isMainFrame: false, expecting: page) == .block(.subframe))
    }

    @Test func aLinkToAnotherLocalPageDoesNothing() {
        let other = HTMLPreview.documentURL(for: URL(fileURLWithPath: "/tmp/site/other.html"), version: 7)
        #expect(HTMLPreview.navigation(to: other, isMainFrame: true, expecting: page) == .block(.notTheDocument))
        // once the page is loaded nothing is expected any more: a click on a link to itself, a refresh, a redirect
        #expect(HTMLPreview.navigation(to: other, isMainFrame: true, expecting: nil) == .block(.alreadyLoaded))
        #expect(HTMLPreview.navigation(to: page, isMainFrame: true, expecting: nil) == .block(.alreadyLoaded))
    }

    // MARK: the policy sent with the page

    private var directives: [String: [String]] {
        Dictionary(
            uniqueKeysWithValues: HTMLPreview.contentSecurityPolicy.split(separator: ";").map { part -> (String, [String]) in
                let words = part.split(separator: " ").map(String.init)
                return (words[0], Array(words.dropFirst()))
            })
    }

    @Test func thePolicyRunsThePagesScriptsAndLetsThemReachNothing() {
        #expect(directives["default-src"] == ["'none'"], "whatever is not named falls back to this")
        #expect(directives["script-src"] == ["se-preview:", "'unsafe-inline'", "'unsafe-eval'"], "inline, the folder's own files, eval and wasm")
        for closed in ["connect-src", "worker-src", "frame-src", "object-src", "media-src", "base-uri", "form-action", "frame-ancestors"] {
            #expect(directives[closed] == ["'none'"], "\(closed)")
        }
        #expect(directives["img-src"] == ["se-preview:", "data:", "blob:"])
        #expect(directives["style-src"] == ["se-preview:", "'unsafe-inline'"])
        #expect(directives["font-src"] == ["se-preview:", "data:"])
        #expect(directives["sandbox"] == ["allow-scripts"], "an origin of its own: no forms, pop-ups, dialogs, downloads, top navigation or storage")
        #expect(!HTMLPreview.contentSecurityPolicy.contains("http") && !HTMLPreview.contentSecurityPolicy.contains("*"), "no network source anywhere")
    }

    @Test func theGuardScriptSilencesSpeechAndTakesThePeerConnectionAway() {
        let script = HTMLPreview.guardScript
        for name in ["'speak'", "'speechSynthesis'", "'SpeechSynthesisUtterance'", "'RTCPeerConnection'", "'AudioContext'", "'geolocation'", "'mediaDevices'"] {
            #expect(script.contains(name), "\(name)")
        }
        #expect(!script.contains("http"), "it asks nobody for anything")
    }

    @Test func theRuleListIsValidJSONThatBlocksEveryNetworkAndFileLoad() throws {
        let rules = try #require(try JSONSerialization.jsonObject(with: Data(HTMLPreview.contentRules.utf8)) as? [[String: Any]])
        var filters: [NSRegularExpression] = []
        for rule in rules {
            let trigger = try #require(rule["trigger"] as? [String: Any])
            let action = try #require(rule["action"] as? [String: Any])
            #expect(action["type"] as? String == "block")
            #expect(trigger.keys.sorted() == ["url-filter"], "whatever asks, wherever: no resource type, no domain")
            let pattern = try #require(trigger["url-filter"] as? String)
            // the content blocker's pattern language: no alternation, no groups — a list with one does not compile and is silently absent
            #expect(!pattern.contains("|") && !pattern.contains("(") && !pattern.contains("{"), "\(pattern)")
            filters.append(try NSRegularExpression(pattern: pattern))
        }
        func blocked(_ url: String) -> Bool { filters.contains { $0.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)) != nil } }
        for url in ["http://a/", "https://a/b.png", "ws://a/", "wss://a/", "ftp://a/", "file:///etc/passwd"] { #expect(blocked(url), "\(url)") }
        #expect(!blocked("se-preview://local/tmp/a.png") && !blocked("data:image/png;base64,AA=="))
    }

    // MARK: what a page may read

    private func site() throws -> URL {
        let root = URL(fileURLWithPath: "/private/tmp/se-html-\(UUID().uuidString.prefix(8).lowercased())")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appendingPathComponent("site/img"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appendingPathComponent("outside"), withIntermediateDirectories: true)
        try Data("<p>hi</p>".utf8).write(to: root.appendingPathComponent("site/index.html"))
        try Data("<p>other</p>".utf8).write(to: root.appendingPathComponent("site/other.html"))
        try Data([0x89, 0x50]).write(to: root.appendingPathComponent("site/img/logo.png"))
        try Data("body{}".utf8).write(to: root.appendingPathComponent("site/style.css"))
        try Data("alert(1)".utf8).write(to: root.appendingPathComponent("site/app.js"))
        try Data([0x89, 0x50]).write(to: root.appendingPathComponent("outside/secret.png"))
        try Data([0x89, 0x50]).write(to: root.appendingPathComponent("secret.png"))
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("site/leak.png").path, withDestinationPath: "../outside/secret.png")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("site/inside.png").path, withDestinationPath: "img/logo.png")
        try fm.createSymbolicLink(atPath: root.appendingPathComponent("site/out").path, withDestinationPath: "../outside")
        return root
    }

    @Test func aPageReadsItselfAndThePicturesStylesAndFontsOfItsOwnFolder() throws {
        let root = try site()
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = try #require(HTMLResourceResolver(document: root.appendingPathComponent("site/index.html")))
        let base = root.path + "/site"
        #expect(resolver.resolve(requestPath: base + "/index.html") == .allowed(path: base + "/index.html", mimeType: "text/html", isDocument: true))
        #expect(resolver.resolve(requestPath: base + "/img/logo.png") == .allowed(path: base + "/img/logo.png", mimeType: "image/png", isDocument: false))
        #expect(resolver.resolve(requestPath: base + "/style.css") == .allowed(path: base + "/style.css", mimeType: "text/css", isDocument: false))
        #expect(
            resolver.resolve(requestPath: base + "/inside.png") == .allowed(path: base + "/img/logo.png", mimeType: "image/png", isDocument: false),
            "a link that stays inside the folder is what it points at")
    }

    @Test func nothingOutsideThePagesFolderIsRead() throws {
        let root = try site()
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = try #require(HTMLResourceResolver(document: root.appendingPathComponent("site/index.html")))
        let base = root.path + "/site"
        #expect(resolver.resolve(requestPath: root.path + "/secret.png") == .refused(.outsideTheFolder), "the parent folder")
        #expect(resolver.resolve(requestPath: base + "/../secret.png") == .refused(.outsideTheFolder), "a .. in the path")
        #expect(resolver.resolve(requestPath: base + "/img/../../outside/secret.png") == .refused(.outsideTheFolder))
        #expect(resolver.resolve(requestPath: base + "/leak.png") == .refused(.outsideTheFolder), "a link inside the folder that points out")
        #expect(resolver.resolve(requestPath: base + "/out/secret.png") == .refused(.outsideTheFolder), "through a linked folder")
        #expect(resolver.resolve(requestPath: "/etc/passwd") == .refused(.outsideTheFolder))
        #expect(resolver.resolve(requestPath: "/etc/hosts") == .refused(.outsideTheFolder))
        // a folder whose name only starts like ours is not ours
        let sibling = root.appendingPathComponent("site2")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        try Data([1]).write(to: sibling.appendingPathComponent("x.png"))
        #expect(resolver.resolve(requestPath: sibling.path + "/x.png") == .refused(.outsideTheFolder))
    }

    @Test func theFoldersScriptsAreServedAndOtherPagesFoldersAndMissingFilesAreNot() throws {
        let root = try site()
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = try #require(HTMLResourceResolver(document: root.appendingPathComponent("site/index.html")))
        let base = root.path + "/site"
        #expect(resolver.resolve(requestPath: base + "/app.js") == .allowed(path: base + "/app.js", mimeType: "text/javascript", isDocument: false))
        try Data("x".utf8).write(to: root.appendingPathComponent("site/data.json"))
        #expect(resolver.resolve(requestPath: base + "/data.json") == .refused(.kindNotAllowed), "nothing a script could not load as a script")
        #expect(resolver.resolve(requestPath: root.path + "/outside.js") == .refused(.missing))
        try Data("x".utf8).write(to: root.appendingPathComponent("outside/x.js"))
        try FileManager.default.createSymbolicLink(atPath: base + "/leak.js", withDestinationPath: "../outside/x.js")
        #expect(resolver.resolve(requestPath: base + "/leak.js") == .refused(.outsideTheFolder), "a script linked from outside is outside")
        #expect(resolver.resolve(requestPath: base + "/other.html") == .refused(.kindNotAllowed), "no second document: a frame has nothing to show")
        #expect(resolver.resolve(requestPath: base + "/img") == .refused(.kindNotAllowed))
        #expect(resolver.resolve(requestPath: base + "/nope.png") == .refused(.missing))
        #expect(resolver.resolve(requestPath: "relative.png") == .refused(.malformed))
        #expect(resolver.resolve(requestPath: base + "/a\0.png") == .refused(.malformed))
        #expect(HTMLResourceResolver(document: root.appendingPathComponent("site/gone.html")) == nil)
    }

    @Test func aFileOverTheLimitIsNotRead() throws {
        let root = try site()
        defer { try? FileManager.default.removeItem(at: root) }
        // sparse files: the size is what counts, nothing is written
        let big = root.appendingPathComponent("site/huge.png")
        FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(HTMLPreview.resourceLimit) + 1)
        try handle.close()
        let resolver = try #require(HTMLResourceResolver(document: root.appendingPathComponent("site/index.html")))
        #expect(resolver.resolve(requestPath: big.path) == .refused(.tooBig))

        let page = root.appendingPathComponent("site/giant.html")
        FileManager.default.createFile(atPath: page.path, contents: nil)
        let pageHandle = try FileHandle(forWritingTo: page)
        try pageHandle.truncate(atOffset: UInt64(HTMLPreview.documentLimit) + 1)
        try pageHandle.close()
        let giant = try #require(HTMLResourceResolver(document: page))
        #expect(giant.resolve(requestPath: page.path) == .refused(.tooBig))
    }

    // MARK: layout

    @Test func aPageIsLaidOutWideAndScaledToThePaneButNeverBelowSixtyPercent() {
        // the narrowest pane (240 − margins): laid out at 208 / 0.6 ≈ 347 px, shown at 60 %
        let narrow = HTMLPreview.layout(boxWidth: 208)
        #expect(abs(narrow.scale - 0.6) < 0.0001 && abs(narrow.width - 208 / 0.6) < 0.01)
        // the standard pane: 268 pt → 447 px at 60 %
        let standard = HTMLPreview.layout(boxWidth: 268)
        #expect(abs(standard.scale - 0.6) < 0.0001)
        // a wide pane gets closer to full size; the layout never passes 1280 px
        let wide = HTMLPreview.layout(boxWidth: 1000)
        #expect(wide.width == 1280 && abs(wide.scale - 1000.0 / 1280.0) < 0.0001)
        // a box wider than a desktop page is not scaled up
        let huge = HTMLPreview.layout(boxWidth: 1600)
        #expect(huge.width == 1600 && huge.scale == 1)
        // the box is always filled exactly
        for box in stride(from: 100.0, through: 2000.0, by: 37.0) {
            let layout = HTMLPreview.layout(boxWidth: box)
            #expect(abs(layout.width * layout.scale - box) < 0.001 && layout.scale >= HTMLPreview.minScale - 0.0001 && layout.scale <= 1)
        }
        #expect(HTMLPreview.layout(boxWidth: 0) == HTMLPreview.Layout(width: 1280, scale: 1), "no box yet: no division by zero")
    }

    // MARK: text

    @Test func aPageWithoutACharsetThatIsUTF8IsDeclaredUTF8() {
        #expect(HTMLPreview.documentContentType(for: Data("<p>café</p>".utf8)) == "text/html; charset=utf-8")
        #expect(HTMLPreview.documentContentType(for: Data("<meta charset=\"iso-8859-1\"><p>caf\u{E9}</p>".utf8)) == "text/html", "the page says: WebKit reads it")
        #expect(HTMLPreview.documentContentType(for: Data([0x3C, 0x70, 0x3E, 0xE9])) == "text/html", "not UTF-8: left to WebKit")
        #expect(HTMLPreview.documentContentType(for: Data([0xEF, 0xBB, 0xBF] + Array("<p>x</p>".utf8))) == "text/html", "a byte-order mark speaks for itself")
        #expect(HTMLPreview.documentContentType(for: Data()) == "text/html; charset=utf-8")
    }

    @Test func theNoteSaysScriptsRunOffline() {
        #expect(HTMLPreview.renderedNote == "Scripts run without a network here, and clicks are off. Open in a browser to use the page.")
    }
}
