import Foundation
import SuperExplorerCore
import WebKit

/// Serves the page and the pictures, style sheets and fonts of its own folder under `se-preview://local/…`: the web view's only
/// origin. Every request is resolved from the real path (`HTMLResourceResolver`), so nothing outside the HTML file's folder and
/// nothing that is not a picture, a style sheet or a font is ever read. Reads happen off the main thread; a request the web view
/// gave up on (`stop`) is never answered.
@MainActor
final class HTMLSchemeHandler: NSObject, WKURLSchemeHandler {
    struct Served: Equatable { var path: String; var status: Int; var reason: String? }

    let resolver: HTMLResourceResolver
    private var active: [ObjectIdentifier: Task<Void, Never>] = [:]
    /// Every answer given, in order (the test driver reads them).
    private(set) var served: [Served] = []
    /// Notified after each answer.
    var onAnswer: (@MainActor (Served) -> Void)?

    /// `false` only in an e2e run that takes this wall away to prove the others hold (`HTMLPreviewWalls`).
    private let sendsPolicy: Bool

    init(resolver: HTMLResourceResolver, sendsPolicy: Bool = true) {
        self.resolver = resolver
        self.sendsPolicy = sendsPolicy
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        let key = ObjectIdentifier(urlSchemeTask as AnyObject)
        guard let url = urlSchemeTask.request.url, let path = HTMLPreview.path(of: url) else {
            record(Served(path: urlSchemeTask.request.url?.absoluteString ?? "", status: 400, reason: "malformed"))
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        let resolver = self.resolver
        active[key] = Task { [weak self] in
            let loaded = await Self.load(path, with: resolver)
            guard !Task.isCancelled, let self, active.removeValue(forKey: key) != nil else { return }
            answer(urlSchemeTask, url: url, path: path, loaded)
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        active.removeValue(forKey: ObjectIdentifier(urlSchemeTask as AnyObject))?.cancel()
    }

    /// Give up on everything in flight (the page was replaced or the pane let go of it).
    func cancelAll() {
        for task in active.values { task.cancel() }
        active.removeAll()
    }

    private enum Loaded: Sendable {
        case file(Data, mimeType: String, contentType: String)
        case refused(HTMLResourceResolver.Refusal)
        case unreadable
    }

    @concurrent private static func load(_ path: String, with resolver: HTMLResourceResolver) async -> Loaded {
        switch resolver.resolve(requestPath: path) {
        case .refused(let why): return .refused(why)
        case .allowed(let real, let mimeType, let isDocument):
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: real), options: .uncached) else { return .unreadable }
            let contentType = isDocument ? HTMLPreview.documentContentType(for: data) : mimeType
            return .file(data, mimeType: mimeType, contentType: contentType)
        }
    }

    private func answer(_ task: any WKURLSchemeTask, url: URL, path: String, _ loaded: Loaded) {
        var headers = [
            "X-Content-Type-Options": "nosniff",
            "Cache-Control": "no-store",
            "Access-Control-Allow-Origin": "*",  // a font is fetched with CORS; nothing here can run a script to read it
        ]
        if sendsPolicy { headers["Content-Security-Policy"] = HTMLPreview.contentSecurityPolicy }
        let status: Int
        let body: Data
        switch loaded {
        case .file(let data, _, let contentType):
            status = 200
            body = data
            headers["Content-Type"] = contentType
            headers["Content-Length"] = String(data.count)
            record(Served(path: path, status: 200, reason: nil))
        case .refused(let why):
            status = why == .missing ? 404 : 403
            body = Data()
            headers["Content-Length"] = "0"
            record(Served(path: path, status: status, reason: why.rawValue))
        case .unreadable:
            status = 404
            body = Data()
            headers["Content-Length"] = "0"
            record(Served(path: path, status: 404, reason: "unreadable"))
        }
        guard let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else {
            task.didFailWithError(URLError(.badServerResponse))
            return
        }
        task.didReceive(response)
        if !body.isEmpty { task.didReceive(body) }
        task.didFinish()
    }

    private func record(_ served: Served) {
        self.served.append(served)
        onAnswer?(served)
    }
}
