import SuperExplorerCore
import WebKit

/// The content blocker of the HTML preview: no `http`, `https`, `ws`, `wss`, `ftp` or `file` load, whatever asks for it (a picture, a
/// style sheet, a font, a prefetch). One more wall behind the Content-Security-Policy and the navigation policy; compiled once per
/// launch (WebKit keeps the compiled list on disk, so a later launch only looks it up).
@MainActor
final class HTMLRuleList {
    static let shared = HTMLRuleList()
    private static let identifier = "app.superexplorer.preview-html.no-network.v2"

    enum State: String { case notStarted, compiling, installed, unavailable }
    private(set) var state: State = .notStarted
    private var list: WKContentRuleList?
    private var waiting: [CheckedContinuation<WKContentRuleList?, Never>] = []

    /// The compiled list, or `nil` when WebKit could not make one (the other defences still stand).
    func get() async -> WKContentRuleList? {
        switch state {
        case .installed: return list
        case .unavailable: return nil
        case .compiling: return await withCheckedContinuation { waiting.append($0) }
        case .notStarted:
            state = .compiling
            Task {
                let store = WKContentRuleListStore.default()
                var result: WKContentRuleList?
                if let found = try? await store?.contentRuleList(forIdentifier: Self.identifier) {
                    result = found
                } else {
                    result = try? await store?.compileContentRuleList(forIdentifier: Self.identifier, encodedContentRuleList: HTMLPreview.contentRules)
                }
                finish(result)
            }
            return await withCheckedContinuation { waiting.append($0) }
        }
    }

    private func finish(_ result: WKContentRuleList?) {
        list = result
        state = result == nil ? .unavailable : .installed
        let pending = waiting
        waiting = []
        for continuation in pending { continuation.resume(returning: result) }
    }
}
