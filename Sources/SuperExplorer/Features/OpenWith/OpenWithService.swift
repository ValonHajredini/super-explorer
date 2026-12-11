import AppKit
import SuperExplorerCore

/// Asks LaunchServices which apps can open a file (`NSWorkspace.urlForApplication(toOpen:)` for the default,
/// `urlsForApplications(toOpen:)` for the rest) and hands the answer to `OpenWithApps` (Core) to tidy. A lookup is cached by the
/// file's extension for 30 s — a folder of 500 PNGs costs one question — so right-clicking, and the test driver's `state`, stay fast.
final class OpenWithService {
    static let shared = OpenWithService()

    private struct Cached {
        var list: OpenWithList
        var at: Date
    }
    private var cache: [String: Cached] = [:]
    private var names: [String: String] = [:]
    private let lifetime: TimeInterval = 30

    /// The apps that can open ALL of `urls` (one file: its own list), default first. A selection of more than
    /// `OpenWithApps.maxTypes` kinds offers none, only "Other…": an app looked up for some of the kinds might not open the others.
    func list(for urls: [URL]) -> OpenWithList {
        var kinds: [(key: String, url: URL)] = []
        var seen = Set<String>()
        for url in urls {
            let key = cacheKey(for: url)
            guard seen.insert(key).inserted else { continue }
            kinds.append((key, url))
            if kinds.count > OpenWithApps.maxTypes { return OpenWithList() }
        }
        return OpenWithApps.combine(kinds.map { lookup($0.url, key: $0.key) })
    }

    /// Forget what was learnt (a test that installs nothing never needs it; the Get Info "change all" of a later story might).
    func invalidate() { cache.removeAll() }

    private func cacheKey(for url: URL) -> String {
        let ext = Kinds.ext(of: url.lastPathComponent)
        // a file with no extension is typed by its content: asked per file, never shared
        return ext.isEmpty ? "path:\(url.path)" : "ext:\(ext)"
    }

    private func lookup(_ url: URL, key: String) -> OpenWithList {
        if let hit = cache[key], Date().timeIntervalSince(hit.at) < lifetime { return hit.list }
        let workspace = NSWorkspace.shared
        let defaultApp = workspace.urlForApplication(toOpen: url).map(app(at:))
        let candidates = workspace.urlsForApplications(toOpen: url).map(app(at:))
        // the whole list: `combine` intersects first and cuts after (a cut list would lose apps that open every file)
        let list = OpenWithApps.list(defaultApp: defaultApp, candidates: candidates, limit: .max)
        if cache.count > 500 { cache.removeAll() }
        cache[key] = Cached(list: list, at: Date())
        return list
    }

    private func app(at url: URL) -> OpenWithApp {
        let path = url.path
        if names[path] == nil { names[path] = OpenWithApps.appName(FileManager.default.displayName(atPath: path), path: path) }
        return OpenWithApp(path: path, name: names[path] ?? "")
    }
}
