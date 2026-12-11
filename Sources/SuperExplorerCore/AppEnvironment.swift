import Foundation

/// The environment variables Super Explorer honours (all `SE_*`; documented in CLAUDE.md). Parsed from a plain
/// dictionary so it is unit-testable.
public struct AppEnvironment: Sendable, Equatable {
    public enum Appearance: String, Sendable { case light, dark }

    /// `SE_START_PATH` — the folder the first window opens (default: home).
    public var startPath: URL
    /// `SE_USER_DATA` — settings / session root (default `~/Library/Application Support/Super Explorer`).
    public var userData: URL
    /// `SE_HOME` — the folder Favorites treat as home, so tests never show the developer's real folders.
    public var home: URL
    /// `SE_APPEARANCE` — `light` | `dark` pins the appearance; `nil` follows macOS.
    public var appearance: Appearance?
    /// `SE_E2E=1` — windows show without activating the app, and the test driver starts.
    public var isE2E: Bool
    /// `SE_E2E_SOCKET` — where the test driver listens.
    public var e2eSocketPath: String?
    /// `SE_RESTORE=1` — **only with `SE_E2E=1`**: an e2e app normally neither restores windows nor saves its state (a test must
    /// start from `SE_START_PATH`, and must not touch the developer's saved state); a relaunch test turns it on. A normal app
    /// always restores.
    public var restoresWindows: Bool
    /// `SE_WATCH_START_DELAY_MS` — **only with `SE_E2E=1`**: the FSEvents stream of a newly watched folder starts this long
    /// late, which makes the "blind until live" gap deterministic for tests (`DirectoryVerify`). 0 otherwise.
    public var watchStartDelayMilliseconds: Int

    public init(
        startPath: URL, userData: URL, home: URL, appearance: Appearance? = nil, isE2E: Bool = false,
        e2eSocketPath: String? = nil, restoresWindows: Bool? = nil, watchStartDelayMilliseconds: Int = 0
    ) {
        self.startPath = startPath
        self.userData = userData
        self.home = home
        self.appearance = appearance
        self.isE2E = isE2E
        self.e2eSocketPath = e2eSocketPath
        self.restoresWindows = restoresWindows ?? !isE2E
        self.watchStartDelayMilliseconds = watchStartDelayMilliseconds
    }

    public init(env: [String: String], realHome: URL = FileManager.default.homeDirectoryForCurrentUser) {
        func nonEmpty(_ key: String) -> String? { env[key].flatMap { $0.isEmpty ? nil : $0 } }
        let home = nonEmpty("SE_HOME").map(PathUtil.url) ?? realHome.fileNormalized
        self.home = home
        self.startPath = nonEmpty("SE_START_PATH").map { PathUtil.url(($0 as NSString).expandingTildeInPath) } ?? home
        self.userData =
            nonEmpty("SE_USER_DATA").map { PathUtil.url(($0 as NSString).expandingTildeInPath) }
            ?? realHome.appendingPathComponent("Library/Application Support/Super Explorer", isDirectory: true).fileNormalized
        self.appearance = nonEmpty("SE_APPEARANCE").flatMap { Appearance(rawValue: $0.lowercased()) }
        self.isE2E = env["SE_E2E"] == "1"
        self.e2eSocketPath = nonEmpty("SE_E2E_SOCKET")
        self.restoresWindows = env["SE_E2E"] != "1" || env["SE_RESTORE"] == "1"
        self.watchStartDelayMilliseconds = (env["SE_E2E"] == "1" ? nonEmpty("SE_WATCH_START_DELAY_MS").flatMap { Int($0) } : nil).map { max(0, $0) } ?? 0
    }
}
