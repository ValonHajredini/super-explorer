import Foundation

/// One application the right-click menu offers in Open With ▸.
public struct OpenWithApp: Sendable, Hashable {
    /// The bundle's path (`/Applications/Preview.app`).
    public var path: String
    /// The name Finder shows (`Preview`), without `.app`.
    public var name: String

    public init(path: String, name: String) {
        self.path = path
        self.name = name
    }
}

/// What macOS says can open one file (or, combined, a selection): the default app and the others, tidied.
public struct OpenWithList: Sendable, Equatable {
    public var defaultApp: OpenWithApp?
    /// Every other app that can open it, sorted by name, the default not among them.
    public var apps: [OpenWithApp]

    public init(defaultApp: OpenWithApp? = nil, apps: [OpenWithApp] = []) {
        self.defaultApp = defaultApp
        self.apps = apps
    }

    public var isEmpty: Bool { defaultApp == nil && apps.isEmpty }
}

/// The pure side of Open With ▸ (Hap's E16.1): LaunchServices' answer → a tidy, deduplicated list, the list for several files, and
/// the menu wording. Nothing here asks the system.
public enum OpenWithApps {
    /// A menu longer than this is a wall, not a menu.
    public static let maxApps = 40
    /// Most distinct file types looked up for one selection. A selection of more kinds offers no app at all, only "Other…": an app
    /// that opens the kinds looked up might not open the rest (`OpenWithService`).
    public static let maxTypes = 25

    /// Safari and friends live in a cryptex; LaunchServices may report that path, Finder shows `/Applications`.
    private static let cryptexPrefixes = [
        "/System/Volumes/Preboot/Cryptexes/App/System/Applications/",
        "/System/Cryptexes/App/System/Applications/",
    ]

    /// Where an installed app is never meant to be launched from (caches, the Trash, temp folders).
    private static func isJunk(_ path: String) -> Bool {
        let p = path
        return p.contains("/.Trash/") || p.contains("/.Trashes/") || p.contains("/Library/Caches/") || p.contains("/Caches/")
            || p.hasPrefix("/private/var/") || p.hasPrefix("/private/tmp/")
    }

    /// The bundle sits inside another app (Xcode's Instruments, a helper): Finder does not list those.
    private static func isNested(_ path: String) -> Bool {
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        return trimmed.lowercased().contains(".app/")
    }

    /// 0 = a regular Applications folder, 1 = the user's own, 2 = anywhere else.
    private static func rank(_ path: String) -> Int {
        if path.hasPrefix("/Applications/") || path.hasPrefix("/System/Applications/") { return 0 }
        if path.range(of: #"^/Users/[^/]+/Applications/"#, options: .regularExpression) != nil { return 1 }
        return 2
    }

    /// `Preview.app` → `Preview` (a Mac that shows all extensions hands the suffix back); falls back to the bundle's file name.
    public static func appName(_ shown: String?, path: String) -> String {
        func strip(_ s: String) -> String {
            let t = s.trimmingCharacters(in: .whitespaces)
            return t.lowercased().hasSuffix(".app") ? String(t.dropLast(4)).trimmingCharacters(in: .whitespaces) : t
        }
        let name = strip(shown ?? "")
        return name.isEmpty ? strip((path as NSString).lastPathComponent) : name
    }

    /// The path an app is shown under: cryptex paths become `/Applications/…`, a trailing slash goes.
    public static func canonicalPath(_ path: String) -> String {
        var p = path
        while p.count > 1, p.hasSuffix("/") { p.removeLast() }
        for prefix in cryptexPrefixes where p.hasPrefix(prefix) { return "/Applications/" + p.dropFirst(prefix.count) }
        return p
    }

    /// Candidates → what a menu may show: not an `.app`, an app inside another, caches and the Trash are dropped; one entry per path
    /// and per name (the one in the most ordinary place wins — a second "Google Chrome for Testing" in a cache folder is not a choice);
    /// sorted by name the way Finder sorts.
    public static func tidy(_ candidates: [OpenWithApp]) -> [OpenWithApp] {
        var byName: [String: OpenWithApp] = [:]
        var seenPaths = Set<String>()
        for candidate in candidates {
            let path = canonicalPath(candidate.path)
            guard path.lowercased().hasSuffix(".app"), !isNested(path), !isJunk(path) else { continue }
            guard seenPaths.insert(path).inserted else { continue }
            let app = OpenWithApp(path: path, name: candidate.name)
            let key = app.name.lowercased()
            if let kept = byName[key], rank(kept.path) <= rank(app.path) { continue }
            byName[key] = app
        }
        return byName.values.sorted { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            return order != .orderedSame ? order == .orderedAscending : a.path < b.path
        }
    }

    /// One file's answer from LaunchServices: its default (if any) and every candidate, in any order — at most `limit` others. Keep
    /// the whole list (`limit: .max`) for a list that is combined with others later: `combine` cuts after it has intersected, or an
    /// app past the cut would be missing from the apps that open every file.
    public static func list(defaultApp: OpenWithApp?, candidates: [OpenWithApp], limit: Int = maxApps) -> OpenWithList {
        let def = defaultApp.flatMap { app -> OpenWithApp? in
            let path = canonicalPath(app.path)
            return path.lowercased().hasSuffix(".app") ? OpenWithApp(path: path, name: app.name) : nil
        }
        let rest = tidy(candidates)
        return OpenWithList(defaultApp: def, apps: Array((def.map { d in rest.filter { $0.path != d.path } } ?? rest).prefix(limit)))
    }

    /// The apps that can open EVERY file: the intersection of each file's candidates (a PDF viewer is no choice for a PDF plus a
    /// movie). The default is the files' shared default — when they disagree there is none, as in Finder. One file: its own list.
    public static func combine(_ lists: [OpenWithList]) -> OpenWithList {
        guard let first = lists.first else { return OpenWithList() }
        if lists.count == 1 { return OpenWithList(defaultApp: first.defaultApp, apps: Array(first.apps.prefix(maxApps))) }
        let sharedDefault = first.defaultApp.flatMap { d in lists.allSatisfy { $0.defaultApp?.path == d.path } ? d : nil }
        // each file's candidates, its default included (the default can always open it)
        let candidateLists = lists.map { l in (l.defaultApp.map { [$0] } ?? []) + l.apps }
        var common = candidateLists[0]
        for list in candidateLists.dropFirst() {
            let paths = Set(list.map(\.path))
            common = common.filter { paths.contains($0.path) }
        }
        let apps = common.filter { $0.path != sharedDefault?.path }
        return OpenWithList(defaultApp: sharedDefault, apps: Array(apps.prefix(maxApps)))
    }

    /// The lines of the submenu, top to bottom: the default ("Preview (default)"), a divider, the others, a divider, "Other…".
    /// A list with no apps still ends with "Other…".
    public enum Entry: Equatable, Sendable {
        case app(OpenWithApp, isDefault: Bool)
        case separator
        case other
    }

    public static func entries(for list: OpenWithList) -> [Entry] {
        var out: [Entry] = []
        if let d = list.defaultApp {
            out.append(.app(d, isDefault: true))
            out.append(.separator)
        }
        for app in list.apps { out.append(.app(app, isDefault: false)) }
        if !list.apps.isEmpty { out.append(.separator) }
        out.append(.other)
        return out
    }

    public static func title(_ app: OpenWithApp, isDefault: Bool) -> String {
        isDefault ? String(localized: "\(app.name) (default)") : app.name
    }
}
