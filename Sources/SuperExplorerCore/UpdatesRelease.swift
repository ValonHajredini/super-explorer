import Foundation

/// A release of Super Explorer on GitHub, as far as the updater cares (X19): its version, where it is described, and the one disk image
/// it carries.
public struct UpdateRelease: Equatable, Sendable {
    public struct Asset: Equatable, Sendable {
        public var name: String
        public var url: URL
        public var size: Int64?
        /// The SHA-256 GitHub publishes for the file (lower-case hex), `nil` when it does not say.
        public var sha256: String?
    }

    public var tag: String
    public var version: AppVersion
    public var title: String
    public var notes: String
    /// The release's page (What's New).
    public var pageURL: URL
    public var asset: Asset

    /// `0.9.4` — the number as the user reads it, never the tag's `v`.
    public var versionText: String { version.description }
}

/// Reading GitHub's `releases/latest` answer.
public enum UpdateFeed {
    public enum Parsed: Equatable, Sendable {
        /// A published release with a disk image.
        case release(UpdateRelease)
        /// A draft or a pre-release: not offered to anyone.
        case notForUsers
        /// A release with no `.dmg` among its files (`version` = what it is called).
        case noDiskImage(version: String)
        /// Not a release this app understands.
        case unreadable
    }

    public static func parse(_ data: Data) -> Parsed {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .unreadable }
        if object["draft"] as? Bool == true || object["prerelease"] as? Bool == true { return .notForUsers }
        guard let tag = object["tag_name"] as? String, let version = AppVersion(tag) else { return .unreadable }
        guard let asset = chooseAsset(object["assets"] as? [[String: Any]] ?? []) else { return .noDiskImage(version: version.description) }
        let page = (object["html_url"] as? String).flatMap(URL.init(string:)).flatMap { ["http", "https"].contains($0.scheme?.lowercased() ?? "") ? $0 : nil }
        guard let page else { return .unreadable }
        return .release(
            UpdateRelease(
                tag: tag, version: version, title: (object["name"] as? String) ?? tag, notes: (object["body"] as? String) ?? "",
                pageURL: page, asset: asset))
    }

    /// The disk image: the first file whose name ends in `.dmg`, once uploaded (`state` is `uploaded`, or absent).
    static func chooseAsset(_ assets: [[String: Any]]) -> UpdateRelease.Asset? {
        for asset in assets {
            guard let name = asset["name"] as? String, name.lowercased().hasSuffix(".dmg"),
                (asset["state"] as? String ?? "uploaded") == "uploaded",
                let address = (asset["browser_download_url"] as? String).flatMap(URL.init(string:))
            else { continue }
            return UpdateRelease.Asset(
                name: name, url: address, size: (asset["size"] as? NSNumber)?.int64Value, sha256: sha256(fromDigest: asset["digest"] as? String))
        }
        return nil
    }

    /// `sha256:<64 hex>` → the hex, lower-cased; anything else (another algorithm, a short or odd string) is "no digest".
    public static func sha256(fromDigest digest: String?) -> String? {
        guard let digest, digest.lowercased().hasPrefix("sha256:") else { return nil }
        let hex = digest.dropFirst("sha256:".count).lowercased()
        return hex.count == 64 && hex.allSatisfy({ $0.isHexDigit && $0.isASCII }) ? hex : nil
    }
}

/// What a check found.
public enum UpdateCheckOutcome: Equatable, Sendable {
    case available(UpdateRelease)
    case upToDate
    case failed(UpdateFailure)

    /// Is `feed` (the body of `releases/latest`) an update for the running `current` version? A running version that is no version
    /// (an unbundled `dev` run) counts as 0.
    public static func decide(current: String, feed: Data) -> UpdateCheckOutcome {
        let running = AppVersion(current) ?? AppVersion("0")!
        switch UpdateFeed.parse(feed) {
        case .unreadable: return .failed(.unreadableAnswer)
        case .notForUsers: return .upToDate
        case .noDiskImage(let version):
            // only a release that would be an update is worth a complaint
            guard let found = AppVersion(version), found > running else { return .upToDate }
            return .failed(.noDiskImage(version: version))
        case .release(let release): return release.version > running ? .available(release) : .upToDate
        }
    }
}

/// Which addresses the updater trusts: secure ones. Only a test run (`SE_E2E=1`) may use plain `http` — and only to this machine.
public enum UpdateAddress {
    public static func isAcceptable(_ url: URL, isE2E: Bool) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": return url.host?.isEmpty == false
        case "http":
            guard isE2E, let host = url.host?.lowercased() else { return false }
            return host == "127.0.0.1" || host == "localhost" || host == "::1"
        default: return false
        }
    }

    /// The release feed to ask: the Info.plist's `SEUpdateFeedURL`; under a test run `SE_UPDATE_FEED` instead. `nil` = nowhere acceptable.
    public static func feed(infoValue: String?, override: URL?, isE2E: Bool) -> URL? {
        if isE2E, let override { return isAcceptable(override, isE2E: true) ? override : nil }
        guard let infoValue, let url = URL(string: infoValue), isAcceptable(url, isE2E: isE2E) else { return nil }
        return url
    }
}
