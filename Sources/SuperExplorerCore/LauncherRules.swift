import Foundation

// The launcher's rules (LB1; Hap's E6.1 – E6.3, ported): which set applies to a folder, which items fit a folder, what the
// default set is, what the bar says about where its set comes from. Pure and unit-tested; the app only draws the answers.

// MARK: simple globs

/// Hap's "Show when the folder has …" patterns: `*` = any run of characters, `?` = any one character, everything else literal;
/// anchored (the whole name) and case-insensitive (macOS volumes are, by default: `Package.json` is `package.json`).
public enum LauncherGlob {
    public static func matches(pattern: String, name: String) -> Bool {
        let p = Array(pattern.trimmingCharacters(in: .whitespaces).lowercased())
        guard !p.isEmpty else { return false }  // a blank pattern matches nothing
        return match(p, Array(name.lowercased()))
    }

    /// Both sides already lowercased. Iterative wildcard match with one backtrack point (no regex: a hostile pattern cannot blow up).
    private static func match(_ p: [Character], _ n: [Character]) -> Bool {
        var pi = 0, ni = 0, star = -1, mark = 0
        while ni < n.count {
            if pi < p.count, p[pi] == "*" {
                star = pi
                mark = ni
                pi += 1
            } else if pi < p.count, p[pi] == "?" || p[pi] == n[ni] {
                pi += 1
                ni += 1
            } else if star >= 0 {
                pi = star + 1
                mark += 1
                ni = mark
            } else {
                return false
            }
        }
        while pi < p.count, p[pi] == "*" { pi += 1 }
        return pi == p.count
    }

    /// Does any name match any (non-blank) pattern?
    public static func anyMatch(patterns: [String], names: [String]) -> Bool {
        !matched(patterns: patterns, names: names).isEmpty
    }

    /// The patterns (as written) that match at least one of `names` — one pass over the names, each lowercased once, and the common
    /// shapes (`Package.swift`, `*.xcodeproj`, `build.gradle*`) answered without a character-by-character match: a 100,000-file
    /// folder costs a few milliseconds off the main thread. Same answers as `matches(pattern:name:)` for every pattern.
    public static func matched(patterns: [String], names: [String]) -> Set<String> {
        enum Shape {
            case literal(String)
            case suffix(String)  // *tail
            case prefix(String)  // head*
            case general([Character])
        }
        var shapes: [(original: String, shape: Shape)] = []
        for original in Set(patterns) {
            let trimmed = original.trimmingCharacters(in: .whitespaces).lowercased()
            guard !trimmed.isEmpty else { continue }
            let wild: (Character) -> Bool = { $0 == "*" || $0 == "?" }
            if !trimmed.contains(where: wild) {
                shapes.append((original, .literal(trimmed)))
            } else if trimmed.first == "*", !trimmed.dropFirst().contains(where: wild) {
                shapes.append((original, .suffix(String(trimmed.dropFirst()))))
            } else if trimmed.last == "*", !trimmed.dropLast().contains(where: wild) {
                shapes.append((original, .prefix(String(trimmed.dropLast()))))
            } else {
                shapes.append((original, .general(Array(trimmed))))
            }
        }
        var found = Set<String>()
        guard !shapes.isEmpty else { return found }
        for name in names {
            let lower = name.lowercased()
            var chars: [Character]?
            shapes.removeAll { entry in
                let hit: Bool
                switch entry.shape {
                case .literal(let text): hit = lower == text
                case .suffix(let tail): hit = lower.hasSuffix(tail)
                case .prefix(let head): hit = lower.hasPrefix(head)
                case .general(let p):
                    if chars == nil { chars = Array(lower) }
                    hit = match(p, chars!)
                }
                if hit { found.insert(entry.original) }
                return hit
            }
            if shapes.isEmpty { break }
        }
        return found
    }
}

// MARK: show when

/// A ready-made condition the setup sheet offers (the "Show when" pop-up), besides "Always" and "Custom pattern…".
public struct LauncherWhenPreset: Sendable, Equatable, Identifiable {
    public let id: String
    public let patterns: [String]
    public let title: String

    /// Xcode opens a folder that holds a project, a workspace or a Swift package.
    public static let xcodeProject = LauncherWhenPreset(
        id: "xcode", patterns: ["*.xcodeproj", "*.xcworkspace", "Package.swift"], title: String(localized: "Has an Xcode project or Package.swift"))
    public static let packageJSON = LauncherWhenPreset(id: "package-json", patterns: ["package.json"], title: String(localized: "Has package.json"))
    public static let gradle = LauncherWhenPreset(id: "gradle", patterns: ["build.gradle*"], title: String(localized: "Has build.gradle"))

    public static let all: [LauncherWhenPreset] = [.xcodeProject, .packageJSON, .gradle]
}

extension LauncherShowWhen {
    /// The "Show when" pop-up's choice for this condition.
    public enum Choice: Sendable, Equatable {
        case always
        case preset(LauncherWhenPreset)
        case custom
    }

    public var choice: Choice {
        guard case .has(let patterns) = self else { return .always }
        // the plain `build.gradle` an older sheet wrote is the preset too
        let normalized = patterns.map { $0 == "build.gradle" ? "build.gradle*" : $0 }
        if let preset = LauncherWhenPreset.all.first(where: { $0.patterns == normalized }) { return .preset(preset) }
        return .custom
    }

    /// The condition a pop-up choice stands for. "Custom pattern…" keeps what the item already had (switching presets and back
    /// loses nothing).
    public static func from(choice: Choice, previous: LauncherShowWhen) -> LauncherShowWhen {
        switch choice {
        case .always: return .always
        case .preset(let preset): return .has(preset.patterns)
        case .custom:
            if case .has(let patterns) = previous, LauncherShowWhen.has(patterns).choice == .custom { return previous }
            return .has([""])
        }
    }

    /// Does the condition hold for a folder holding `names`?
    public func holds(for names: [String]) -> Bool {
        switch self {
        case .always: true
        case .has(let patterns): LauncherGlob.anyMatch(patterns: patterns, names: names)
        }
    }

    /// Does the condition hold when `matched` are the patterns (as written) a folder's names matched (`LauncherGlob.matched`)?
    public func holds(matched: Set<String>) -> Bool {
        switch self {
        case .always: true
        case .has(let patterns): patterns.contains { matched.contains($0) }
        }
    }

    /// The custom pattern field's text: alternatives separated by commas.
    public var patternText: String {
        guard case .has(let patterns) = self else { return "" }
        return patterns.joined(separator: ", ")
    }

    /// A custom pattern field's text as a condition: `*.csproj, *.sln` = either.
    public static func custom(text: String) -> LauncherShowWhen {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        return .has(parts.filter { !$0.isEmpty }.isEmpty ? [""] : parts.filter { !$0.isEmpty })
    }

    /// Words for a tooltip / VoiceOver: "Always", "Has package.json".
    public var summary: String {
        switch choice {
        case .always: String(localized: "Always")
        case .preset(let preset): preset.title
        case .custom: String(localized: "Has \(patternText.isEmpty ? "…" : patternText)")
        }
    }

    /// A custom condition with nothing typed matches nothing — the sheet refuses to save it.
    public var isBlankPattern: Bool {
        guard case .has(let patterns) = self else { return false }
        return patterns.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }
}

// MARK: default apps and where they fit

/// An app the launcher knows how to find (by bundle identifier — never by path) and where it is worth offering.
public struct LauncherAppCandidate: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    /// Bundle identifiers, tried in order (a release and its preview, an edition).
    public let bundleIDs: [String]
    /// Where it fits: Xcode only where there is something for it to open; an editor or a terminal anywhere.
    public let fit: LauncherShowWhen
    /// Part of the default set, in this position (nil = known, but only offered when picked).
    public let defaultRank: Int?

    public init(id: String, name: String, bundleIDs: [String], fit: LauncherShowWhen = .always, defaultRank: Int? = nil) {
        self.id = id
        self.name = name
        self.bundleIDs = bundleIDs
        self.fit = fit
        self.defaultRank = defaultRank
    }
}

public enum LauncherDefaults {
    public static let terminalID = "com.apple.Terminal"

    /// Known apps. The default set is the ranked ones that are installed: Terminal, then whichever of Xcode, Visual Studio Code,
    /// Fork or Tower exist (Hap's list, with Tower; nothing else is offered unless the user adds it).
    public static let candidates: [LauncherAppCandidate] = [
        LauncherAppCandidate(id: "terminal", name: "Terminal", bundleIDs: [terminalID], defaultRank: 1),
        LauncherAppCandidate(
            id: "xcode", name: "Xcode", bundleIDs: ["com.apple.dt.Xcode"], fit: .has(LauncherWhenPreset.xcodeProject.patterns), defaultRank: 2),
        LauncherAppCandidate(id: "vscode", name: "Visual Studio Code", bundleIDs: ["com.microsoft.VSCode"], defaultRank: 3),
        LauncherAppCandidate(id: "fork", name: "Fork", bundleIDs: ["com.DanPristupov.Fork"], defaultRank: 4),
        LauncherAppCandidate(id: "tower", name: "Tower", bundleIDs: ["com.fournova.Tower3", "com.fournova.Tower2", "com.fournova.Tower"], defaultRank: 5),
        LauncherAppCandidate(id: "iterm", name: "iTerm", bundleIDs: ["com.googlecode.iterm2"]),
        LauncherAppCandidate(id: "warp", name: "Warp", bundleIDs: ["dev.warp.Warp-Stable"]),
        LauncherAppCandidate(id: "ghostty", name: "Ghostty", bundleIDs: ["com.mitchellh.ghostty"]),
        LauncherAppCandidate(id: "cursor", name: "Cursor", bundleIDs: ["com.todesktop.230313mzl4w4u92"]),
        LauncherAppCandidate(id: "zed", name: "Zed", bundleIDs: ["dev.zed.Zed", "dev.zed.Zed-Preview"]),
        LauncherAppCandidate(id: "sublime", name: "Sublime Text", bundleIDs: ["com.sublimetext.4", "com.sublimetext.3"]),
        LauncherAppCandidate(
            id: "android-studio", name: "Android Studio", bundleIDs: ["com.google.android.studio"], fit: .has(LauncherWhenPreset.gradle.patterns)),
        LauncherAppCandidate(id: "intellij", name: "IntelliJ IDEA", bundleIDs: ["com.jetbrains.intellij", "com.jetbrains.intellij.ce"]),
        LauncherAppCandidate(id: "webstorm", name: "WebStorm", bundleIDs: ["com.jetbrains.WebStorm"]),
        LauncherAppCandidate(id: "pycharm", name: "PyCharm", bundleIDs: ["com.jetbrains.pycharm", "com.jetbrains.pycharm.ce"]),
        LauncherAppCandidate(id: "goland", name: "GoLand", bundleIDs: ["com.jetbrains.goland"]),
        LauncherAppCandidate(id: "nova", name: "Nova", bundleIDs: ["com.panic.Nova"]),
        LauncherAppCandidate(id: "github-desktop", name: "GitHub Desktop", bundleIDs: ["com.github.GitHubClient"]),
    ]

    /// The candidate an app (by bundle identifier) is.
    public static func candidate(forBundleID bundleID: String?) -> LauncherAppCandidate? {
        guard let bundleID else { return nil }
        return candidates.first { $0.bundleIDs.contains(bundleID) }
    }

    /// Where a newly added app fits: Xcode where there is a project, Android Studio where there is a Gradle build, anything else
    /// anywhere. The user changes it in the sheet.
    public static func suggestedFit(forBundleID bundleID: String?) -> LauncherShowWhen { candidate(forBundleID: bundleID)?.fit ?? .always }

    /// The default set: the ranked candidates for which `installedPath` finds an app, in rank order. (`installedPath` asks
    /// the system — `urlForApplication(withBundleIdentifier:)` — so nothing here knows a path.)
    public static func items(installedPath: (_ candidate: LauncherAppCandidate) -> (path: String, bundleID: String)?) -> [LauncherItem] {
        candidates.filter { $0.defaultRank != nil }
            .sorted { ($0.defaultRank ?? 0) < ($1.defaultRank ?? 0) }
            .compactMap { candidate in
                guard let found = installedPath(candidate) else { return nil }
                // a stable id, so the bar's buttons survive a re-resolve
                return LauncherItem(id: "default:\(candidate.id)", kind: .app(path: found.path, bundleID: found.bundleID), showWhen: candidate.fit)
            }
    }
}

// MARK: which set applies

/// The set the bar shows for a folder.
public struct LauncherResolved: Sendable, Equatable {
    /// The folder the set is stored on (the home folder for the default set).
    public var folder: String
    public var items: [LauncherItem]
    /// The set also covers subfolders.
    public var inherit: Bool
    /// Nothing the user saved covers the folder: this is the built-in default.
    public var isDefault: Bool

    public init(folder: String, items: [LauncherItem], inherit: Bool, isDefault: Bool) {
        self.folder = folder
        self.items = items
        self.inherit = inherit
        self.isDefault = isDefault
    }
}

public enum LauncherRules {
    /// The set that applies to `path`: the folder's own set (whatever its `inherit` flag), else the nearest ancestor whose set is
    /// shared with subfolders (`inherit`) — a set with `inherit == false` serves its own folder only. `nil` when nothing applies.
    public static func resolveSet(for path: String, in sets: [String: LauncherSet]) -> (folder: String, set: LauncherSet)? {
        let start = LauncherKey.normalize(path)
        if let own = sets[start] { return (start, own) }
        var current = start
        while current != "/" {
            current = LauncherKey.normalize((current as NSString).deletingLastPathComponent)
            if let set = sets[current], set.inherit { return (current, set) }
        }
        return nil
    }

    /// What the bar shows for `path`: the nearest saved set wins; with none, the default set, which lives on the home folder (and,
    /// being the app-wide default, also serves folders outside home that no saved set covers). `defaultItems` = `LauncherDefaults.items`.
    public static func resolve(for path: String, saved: [String: LauncherSet], defaultItems: [LauncherItem], home: String) -> LauncherResolved {
        let homeKey = LauncherKey.normalize(home)
        var sets = saved
        let homeIsSaved = saved[homeKey] != nil
        if !homeIsSaved { sets[homeKey] = LauncherSet(items: defaultItems, inherit: true) }
        let resolved = resolveSet(for: path, in: sets)
        // nothing covers `path` (outside home, or below a "this folder only" home set): the home set when it is shared with
        // subfolders, else the built-in default — never a "this folder only" set
        let homeSet = sets[homeKey] ?? LauncherSet(items: defaultItems, inherit: true)
        if let resolved {
            let fromDefault = !homeIsSaved && resolved.folder == homeKey
            return LauncherResolved(folder: resolved.folder, items: resolved.set.items, inherit: resolved.set.inherit, isDefault: fromDefault)
        }
        return LauncherResolved(
            folder: homeKey, items: homeSet.inherit ? homeSet.items : defaultItems, inherit: true, isDefault: !homeIsSaved || !homeSet.inherit)
    }

    /// What `folder` would use if it had no set of its own (the sheet's "Same as …"): the nearest ancestor set shared with
    /// subfolders, else the default.
    public static func inherited(for folder: String, saved: [String: LauncherSet], defaultItems: [LauncherItem], home: String) -> LauncherResolved {
        var rest = saved
        rest[LauncherKey.normalize(folder)] = nil
        return resolve(for: folder, saved: rest, defaultItems: defaultItems, home: home)
    }

    /// The items that fit a folder holding `names` (an item with no condition always does), in order.
    public static func visible(_ items: [LauncherItem], names: [String]) -> [LauncherItem] {
        visible(items, matched: LauncherGlob.matched(patterns: Array(patterns(of: items)), names: names))
    }

    /// The same, from what a folder's names already matched: a bar that updates on every selection change must not run globs over
    /// a 100,000-name listing each time — the folder is read and matched once, off the main thread (`LauncherStore.refreshFit`).
    public static func visible(_ items: [LauncherItem], matched: Set<String>) -> [LauncherItem] {
        items.filter { $0.showWhen.holds(matched: matched) }
    }

    /// Every distinct pattern the items' conditions ask about (none when no item is conditional).
    public static func patterns(of items: [LauncherItem]) -> Set<String> {
        var out = Set<String>()
        for item in items { if case .has(let patterns) = item.showWhen { out.formUnion(patterns) } }
        return out
    }

    /// Every distinct glob the items need answered (so the folder is read only when some item is conditional).
    public static func needsNames(_ items: [LauncherItem]) -> Bool {
        items.contains { if case .has = $0.showWhen { true } else { false } }
    }

    /// The folder an "Open here" acts on: the one selected folder (a package is a file), else the pane's own folder.
    public static func launchTarget(folder: URL, selection: [FileEntry]) -> URL {
        if selection.count == 1, let one = selection.first, one.isDirectory, !one.isPackage { return one.url }
        return folder
    }

    /// Only the first nine items have ⌥1 … ⌥9.
    public static let shortcutCount = 9
}

// MARK: what the bar says about where its set comes from

public struct LauncherOrigin: Sendable, Equatable {
    /// The whole sentence ("Set on Projects · used by all subfolders").
    public var text: String
    /// The folder name inside it (drawn bold).
    public var name: String

    /// - own set shared with subfolders: "Set on Projects · used by all subfolders"
    /// - own set for this folder only: "Set on this folder"
    /// - the set of an ancestor: "Set on Projects · used by api-server › src › auth"
    public static func label(for path: String, resolved: LauncherResolved, rootName: String = "Macintosh HD") -> LauncherOrigin {
        let here = LauncherKey.normalize(path)
        let from = LauncherKey.normalize(resolved.folder)
        let name = from == "/" ? rootName : (from as NSString).lastPathComponent
        if here == from {
            if resolved.inherit { return LauncherOrigin(text: String(localized: "Set on \(name) · used by all subfolders"), name: name) }
            let this = String(localized: "this folder")
            return LauncherOrigin(text: String(localized: "Set on \(this)"), name: this)
        }
        let prefix = from == "/" ? "/" : from + "/"
        if here.hasPrefix(prefix) {
            let chain = here.dropFirst(prefix.count).split(separator: "/").joined(separator: " › ")
            return LauncherOrigin(text: String(localized: "Set on \(name) · used by \(chain)"), name: name)
        }
        // not below the set's folder (outside home): the home set or the default that lives on home serves it
        return LauncherOrigin(text: String(localized: "Set on \(name) · used by all subfolders"), name: name)
    }
}
