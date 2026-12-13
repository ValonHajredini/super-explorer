import Foundation
import SuperExplorerCore
import WebKit

/// Serves the page and the pictures, style sheets, scripts and fonts of its own folder under `se-preview://local/…`: the only place
/// the web view can load from. Every request is resolved from the real path (`HTMLResourceResolver`), so nothing outside the HTML
/// file's folder and nothing of another kind is ever read. Reads happen off the main thread, a few at a time, and one page gets only
/// so much (`HTMLPreview.requestLimit`, `servedBytesLimit`): a script can ask for ever. A request the web view gave up on (`stop`)
/// is never answered.
@MainActor
final class HTMLSchemeHandler: NSObject, WKURLSchemeHandler {
    struct Served: Equatable {
        var path: String
        var status: Int
        var reason: String?
        /// Set for the page itself when `HTMLStage` rewrote it.
        var staged: HTMLStage.Info? = nil
    }

    let resolver: HTMLResourceResolver
    private var active: [ObjectIdentifier: Task<Void, Never>] = [:]
    private let gate = LIFOGate(limit: 4)
    private(set) var requests = 0
    private var servedBytes: Int64 = 0
    /// The first answers given, in order (the test driver reads them).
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
        requests += 1
        guard requests <= HTMLPreview.requestLimit, servedBytes < HTMLPreview.servedBytesLimit else {
            record(Served(path: path, status: 429, reason: "tooMany"))
            urlSchemeTask.didFailWithError(URLError(.resourceUnavailable))
            return
        }
        let resolver = self.resolver
        let gate = self.gate
        active[key] = Task { [weak self] in
            do { try await gate.acquire() } catch { return }
            let loaded = Task.isCancelled ? Loaded.unreadable : await Self.load(path, with: resolver)
            if !Task.isCancelled, let self, active.removeValue(forKey: key) != nil { answer(urlSchemeTask, url: url, path: path, loaded) }
            await gate.release()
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
        case file(Data, mimeType: String, contentType: String, staged: HTMLStage.Info?)
        case refused(HTMLResourceResolver.Refusal)
        case unreadable
    }

    @concurrent private static func load(_ path: String, with resolver: HTMLResourceResolver) async -> Loaded {
        switch resolver.resolve(requestPath: path) {
        case .refused(let why): return .refused(why)
        case .allowed(let real, let mimeType, let isDocument):
            guard var data = try? Data(contentsOf: URL(fileURLWithPath: real), options: .uncached) else { return .unreadable }
            var staged: HTMLStage.Info?
            if isDocument, let result = HTMLStage.stage(data, slot: resolver.slot) {
                data = result.html
                staged = result.info
            }
            let contentType = isDocument ? HTMLPreview.documentContentType(for: data) : mimeType
            return .file(data, mimeType: mimeType, contentType: contentType, staged: staged)
        }
    }

    private func answer(_ task: any WKURLSchemeTask, url: URL, path: String, _ loaded: Loaded) {
        var headers = [
            "X-Content-Type-Options": "nosniff",
            "Cache-Control": "no-store",
            // the page has an origin of its own (the sandbox), so its module scripts and fonts are fetched with CORS; its scripts
            // cannot read a file's bytes with `fetch`: the policy allows no connection at all
            "Access-Control-Allow-Origin": "*",
            "X-DNS-Prefetch-Control": "off",
        ]
        if sendsPolicy { headers["Content-Security-Policy"] = HTMLPreview.contentSecurityPolicy }
        let status: Int
        let body: Data
        switch loaded {
        case .file(let data, _, let contentType, let staged):
            status = 200
            body = data
            servedBytes += Int64(data.count)
            headers["Content-Type"] = contentType
            headers["Content-Length"] = String(data.count)
            record(Served(path: path, status: 200, reason: nil, staged: staged))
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
        if self.served.count < 500 { self.served.append(served) }
        onAnswer?(served)
    }
}
