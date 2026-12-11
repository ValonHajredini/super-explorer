import Foundation

/// What the About panel says (App menu ▸ About Super Explorer), read from the bundle's Info.plist: the name, the version with its
/// build number ("Version 0.1.0 (212)"), one line of credits and the copyright line. The panel itself is the system's
/// `orderFrontStandardAboutPanel(options:)`; this is only the words, so they can be unit-tested without AppKit.
public struct AboutInfo: Equatable, Sendable {
    public var name: String
    /// `CFBundleShortVersionString` — `0.1.0`. "dev" when the app runs outside a bundle (`swift run`).
    public var version: String
    /// `CFBundleVersion` — the commit count `make app` / `make dmg` stamp. nil outside a bundle.
    public var build: String?
    public var credits: String
    public var copyright: String

    /// The credits line (also the tagline of the README).
    public static let creditsLine = "A file explorer for macOS — Finder's calm, Explorer's power."

    public init(name: String, version: String, build: String?, credits: String = AboutInfo.creditsLine, copyright: String) {
        self.name = name
        self.version = version
        self.build = build
        self.credits = credits
        self.copyright = copyright
    }

    /// Read what the bundle says; every key has a fallback so an unbundled run (no Info.plist) still has an About panel.
    public init(info: [String: Any]?) {
        func text(_ key: String) -> String? {
            (info?[key] as? String).map { $0.trimmingCharacters(in: .whitespaces) }.flatMap { $0.isEmpty ? nil : $0 }
        }
        self.name = text("CFBundleDisplayName") ?? text("CFBundleName") ?? "Super Explorer"
        self.version = text("CFBundleShortVersionString") ?? "dev"
        self.build = text("CFBundleVersion")
        self.credits = AboutInfo.creditsLine
        self.copyright = text("NSHumanReadableCopyright") ?? "Copyright © 2026 Super Explorer"
    }

    /// "Version 0.1.0 (212)" — the line the system panel draws under the name (it prints the same two values this way).
    public var versionLine: String {
        guard let build, build != version else { return "Version \(version)" }
        return "Version \(version) (\(build))"
    }
}
