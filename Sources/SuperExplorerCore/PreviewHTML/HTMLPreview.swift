import Foundation
import UniformTypeIdentifiers

/// The pure parts of the HTML preview (P4): what counts as an HTML file, the address a page is shown at, which of its resources may
/// be read, which navigations are allowed, the page's layout in a narrow pane, the Content-Security-Policy and how the source is
/// decoded. The web view itself (`WKWebView`, the scheme handler) is the app's; every decision it makes comes from here, so each one is
/// unit-tested.
public enum HTMLPreview {
    /// HTML by extension (SVG stays with the image preview).
    public static let extensions: Set<String> = ["html", "htm", "xhtml"]

    public static func isHTML(ext: String, contentType: String?) -> Bool {
        if extensions.contains(ext.lowercased()) { return true }
        if let id = contentType, let type = UTType(id), type == .html { return true }
        return false
    }

    // MARK: limits

    /// The page itself is read up to this size; a bigger document shows the message instead of a web view that would stall the pane.
    public static let documentLimit: Int64 = 8 * 1024 * 1024
    /// One local resource (a picture, a style sheet, a font) is served up to this size.
    public static let resourceLimit: Int64 = 16 * 1024 * 1024
    /// The Source view reads this much of the file (1 MiB).
    public static let sourceLimit = 1024 * 1024

    // MARK: addresses

    /// The scheme the page is served under, and its one host. The web view has no other origin: every `http`, `https`, `ws`, `ftp`
    /// and `file` request is refused three times over (policy, rule list, Content-Security-Policy).
    public static let scheme = "se-preview"
    public static let host = "local"

    /// `se-preview://local/<absolute path>?v=<modification time>` — the version in the query makes an edited file load again.
    public static func documentURL(for file: URL, version: Int = 0) -> URL {
        var components = URLComponents()
        components.scheme = scheme
        components.host = host
        components.percentEncodedPath = file.path.addingPercentEncoding(withAllowedCharacters: pathAllowed) ?? "/"
        components.queryItems = [URLQueryItem(name: "v", value: String(version))]
        return components.url ?? URL(fileURLWithPath: file.path)
    }

    private static let pathAllowed: CharacterSet = {
        var set = CharacterSet.urlPathAllowed
        set.remove(charactersIn: "?#")
        return set
    }()

    /// The absolute path a request of ours names, or nil when it is not one of ours (another scheme or host, or a path with a NUL).
    public static func path(of url: URL) -> String? {
        guard url.scheme?.lowercased() == scheme, url.host?.lowercased() == host else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let path = components.path  // percent-decoded
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        return path
    }

    /// What the little browser bar over the page shows: the file's address (display only, never loaded).
    public static func addressLine(for file: URL) -> String { "file://" + file.path }

    // MARK: layout

    /// A page is laid out up to this wide (a desktop window), then scaled down to the pane…
    public static let pageWidth: Double = 1280
    /// …but never below this: at 0.6, 16 px body text still reads as ~9.6 px. A narrow pane lays the page out at about 480 px — a
    /// narrower, more mobile-like layout — and a page that insists on more width scrolls sideways instead of shrinking to 4 px text.
    public static let minScale: Double = 0.6

    public struct Layout: Equatable, Sendable {
        /// The width the page is laid out at, in CSS pixels, and the zoom (`WKWebView.pageZoom`) that brings it back to the pane.
        public var width: Double
        public var scale: Double
    }

    /// Lay a page out at up to `pageWidth` and scale it to fill a box `boxWidth` wide.
    public static func layout(boxWidth: Double) -> Layout {
        guard boxWidth > 0 else { return Layout(width: pageWidth, scale: 1) }
        let width = max(boxWidth, min(pageWidth, boxWidth / minScale))
        return Layout(width: width, scale: boxWidth / width)
    }

    // MARK: security

    /// Sent with the page. Nothing runs (`script-src` falls back to `default-src 'none'`, and `sandbox` forbids scripts, forms,
    /// popups, plugins, top navigation and same-origin access), nothing is fetched except from the page's own folder and inline
    /// data, no frames, no forms, no `<base>`.
    public static let contentSecurityPolicy =
        "default-src 'none'; img-src \(scheme): data:; style-src \(scheme): 'unsafe-inline'; font-src \(scheme): data:; "
        + "base-uri 'none'; form-action 'none'; frame-ancestors 'none'; sandbox"

    /// Content blocker rules: no `http`, `https`, `ws`, `wss`, `ftp` or `file` load, whatever asks for it. One rule per scheme: the
    /// content blocker's pattern language has no alternation (`a|b` does not compile — the list would silently be missing).
    public static let contentRules: String = {
        let schemes = ["https?", "wss?", "ftp", "file"]
        let rules = schemes.map { #"{"trigger":{"url-filter":"^\#($0)://"},"action":{"type":"block"}}"# }
        return "[" + rules.joined(separator: ",") + "]"
    }()

    public enum BlockReason: String, Sendable, Equatable {
        /// `http`, `https`, `ws`, `wss`, `ftp`.
        case network
        /// `file`, `data` navigations, `javascript:`, `about:` and any other scheme.
        case otherScheme
        /// A frame inside the page (an `<iframe>`).
        case subframe
        /// Our scheme, but not the page we were asked to show (a link to another document, a redirect, a meta refresh).
        case notTheDocument
        /// The page was loaded already: a second main-frame navigation is a link click, a reload by the page or a redirect.
        case alreadyLoaded
    }

    public enum Decision: Equatable, Sendable {
        case allow
        case block(BlockReason)
        public var isAllowed: Bool { self == .allow }
    }

    /// The navigation delegate's whole policy: the one main-frame load of the document we started is allowed; every other navigation —
    /// a link, a frame, a redirect, a form, a refresh — is cancelled.
    public static func navigation(to url: URL?, isMainFrame: Bool, expecting document: URL?) -> Decision {
        guard let url else { return .block(.otherScheme) }
        let scheme = url.scheme?.lowercased() ?? ""
        if ["http", "https", "ws", "wss", "ftp"].contains(scheme) { return .block(.network) }
        guard scheme == Self.scheme else { return .block(.otherScheme) }
        guard isMainFrame else { return .block(.subframe) }
        guard let document else { return .block(.alreadyLoaded) }
        guard let wanted = path(of: document), let asked = path(of: url), wanted == asked else { return .block(.notTheDocument) }
        return .allow
    }

    /// The `Content-Type` of the page itself. A page without a byte-order mark and without a `charset` in its first 2 KB that is valid
    /// UTF-8 is declared UTF-8 (what nearly every file written today is); WebKit would read it as Windows-1252 and show `Ã©` for `é`.
    /// Anything else is left to WebKit's own sniffing.
    public static func documentContentType(for data: Data) -> String {
        let head = data.prefix(2048)
        let hasBOM = data.starts(with: [0xEF, 0xBB, 0xBF]) || data.starts(with: [0xFE, 0xFF]) || data.starts(with: [0xFF, 0xFE])
        let declares = String(decoding: head, as: UTF8.self).lowercased().contains("charset")
        if !hasBOM, !declares, String(data: data, encoding: .utf8) != nil { return "text/html; charset=utf-8" }
        return "text/html"
    }

    // MARK: the source

    /// The first `sourceLimit` bytes as text: UTF-8 (a character cut in half by the limit is dropped, not shown as `�`), else
    /// Windows-1252 (what an old page with `é` as one byte is), else Latin-1. A byte-order mark is not shown.
    public static func decodeSource(_ data: Data, wasCut: Bool) -> String {
        var bytes = data
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) { bytes = bytes.dropFirst(3) }
        if let text = String(data: bytes, encoding: .utf8) { return text }
        if wasCut {
            // at most 3 bytes of a 4-byte character are left over at the cut
            for drop in 1...3 where bytes.count > drop {
                if let text = String(data: bytes.dropLast(drop), encoding: .utf8) { return text }
            }
        }
        if let text = String(data: bytes, encoding: .windowsCP1252) { return text }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// The note under the source when the file is longer than what is shown: "Showing the first 1 MB of 3.4 MB."
    public static func cutNote(shown: Int, of total: Int64) -> String? {
        guard total > Int64(shown) else { return nil }
        return String(localized: "Showing the first \(Formatting.formatSize(Int64(shown))) of \(Formatting.formatSize(total)).")
    }

    /// The note under the rendered page.
    public static var renderedNote: String { String(localized: "Scripts and network requests are off in the preview. Open in a browser to run it.") }
}

/// Which files a page may pull in, and from where: its own folder and below, pictures, style sheets and fonts only. Everything is
/// decided from the real path (`realpath`), so a link inside the folder that points out, a `..` and a different spelling of the same
/// path all end up in the same place.
public struct HTMLResourceResolver: Sendable, Equatable {
    /// The real path of the HTML file and of its folder.
    public let documentPath: String
    public let root: String

    public enum Refusal: String, Sendable, Equatable {
        case malformed, missing, outsideTheFolder, notAFile, tooBig, kindNotAllowed
    }

    public enum Outcome: Sendable, Equatable {
        case allowed(path: String, mimeType: String, isDocument: Bool)
        case refused(Refusal)
    }

    /// `nil` when the file itself cannot be resolved.
    public init?(document: URL) {
        guard let real = Self.realPath(document.path) else { return nil }
        documentPath = real
        root = (real as NSString).deletingLastPathComponent
    }

    /// Resolve what a request names (an absolute path from `HTMLPreview.path(of:)`). Blocking: it asks the file system.
    public func resolve(requestPath: String) -> Outcome {
        guard requestPath.hasPrefix("/"), !requestPath.utf8.contains(0) else { return .refused(.malformed) }
        guard let real = Self.realPath(requestPath) else { return .refused(.missing) }
        if real == documentPath { return check(real, mimeType: "text/html", isDocument: true) }
        guard real.hasPrefix(root == "/" ? "/" : root + "/") else { return .refused(.outsideTheFolder) }
        guard let mime = Self.mimeTypes[(real as NSString).pathExtension.lowercased()] else { return .refused(.kindNotAllowed) }
        return check(real, mimeType: mime, isDocument: false)
    }

    private func check(_ path: String, mimeType: String, isDocument: Bool) -> Outcome {
        var info = stat()
        guard stat(path, &info) == 0 else { return .refused(.missing) }
        guard info.st_mode & S_IFMT == S_IFREG else { return .refused(.notAFile) }
        let limit = isDocument ? HTMLPreview.documentLimit : HTMLPreview.resourceLimit
        guard Int64(info.st_size) <= limit else { return .refused(.tooBig) }
        return .allowed(path: path, mimeType: mimeType, isDocument: isDocument)
    }

    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// What a page may load besides itself. No script, no HTML, no media, no data of unknown kind.
    static let mimeTypes: [String: String] = [
        "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg", "gif": "image/gif", "webp": "image/webp", "svg": "image/svg+xml",
        "bmp": "image/bmp", "ico": "image/x-icon", "avif": "image/avif", "css": "text/css",
        "woff": "font/woff", "woff2": "font/woff2", "ttf": "font/ttf", "otf": "font/otf",
    ]
}
