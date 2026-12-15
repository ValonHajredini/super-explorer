import Foundation

/// What the updater is doing (X19).
public enum UpdateState: Equatable, Sendable {
    case idle
    case checking
    case upToDate
    case available(UpdateRelease)
    /// Downloading the disk image, 0...1.
    case downloading(Double)
    /// The download is in; it is being checked and unpacked next to the app.
    case preparing
    /// The new version is next to the running app and waits for the app to quit.
    case readyToRestart
    case failed(UpdateFailure)

    /// An update is on its way: no other check or install starts.
    public var isBusy: Bool {
        switch self {
        case .checking, .downloading, .preparing: true
        default: false
        }
    }
}

/// When the app looks for an update by itself.
public struct UpdateSchedule: Equatable, Sendable {
    /// The first automatic check after the app started (default 10 s).
    public var firstCheck: TimeInterval
    /// Every one after it (default 6 h).
    public var interval: TimeInterval

    public static let standard = UpdateSchedule(firstCheck: 10, interval: 6 * 60 * 60)

    public init(firstCheck: TimeInterval, interval: TimeInterval) {
        self.firstCheck = max(0, firstCheck)
        self.interval = max(0.05, interval)
    }

    /// How long to wait before the next automatic check, after `done` automatic checks.
    public func delay(afterChecks done: Int) -> TimeInterval { done <= 0 ? firstCheck : interval }

    /// A test run (`SE_E2E=1`) may move the clock; nothing else can.
    public init(isE2E: Bool, firstCheckMilliseconds: Int?, intervalMilliseconds: Int?) {
        guard isE2E else {
            self = .standard
            return
        }
        self.init(
            firstCheck: firstCheckMilliseconds.map { Double($0) / 1000 } ?? Self.standard.firstCheck,
            interval: intervalMilliseconds.map { Double($0) / 1000 } ?? Self.standard.interval)
    }

    /// Does the app check by itself at all? Only with the preference on and only in an installed (distribution) build — a development
    /// build checks when asked. A test run checks only when it has pointed the feed at its own server.
    public static func checksAutomatically(preference: Bool, isDistribution: Bool, isE2E: Bool, hasFeedOverride: Bool) -> Bool {
        guard preference else { return false }
        if isE2E { return hasFeedOverride }
        return isDistribution
    }

    /// An automatic check never interrupts something that is already going on.
    public static func mayCheckNow(_ state: UpdateState) -> Bool {
        switch state {
        case .checking, .downloading, .preparing, .readyToRestart: false
        default: true
        }
    }
}

/// The updater's persisted facts (settings namespace `updates`).
public struct UpdateSettings: Codable, Equatable, Sendable {
    public static let namespace = "updates"
    /// "Automatically check for updates" (default on).
    public var automatic = true
    public var lastChecked: Date?
    /// GitHub's `ETag` of the last answer and the answer itself: a later check asks "has it changed?" and a 304 costs no rate limit.
    public var etag: String?
    public var cachedFeed: String?

    public init(automatic: Bool = true, lastChecked: Date? = nil, etag: String? = nil, cachedFeed: String? = nil) {
        self.automatic = automatic
        self.lastChecked = lastChecked
        self.etag = etag
        self.cachedFeed = cachedFeed
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        automatic = try c.decodeIfPresent(Bool.self, forKey: .automatic) ?? true
        lastChecked = try? c.decodeIfPresent(Date.self, forKey: .lastChecked)
        etag = try? c.decodeIfPresent(String.self, forKey: .etag)
        cachedFeed = try? c.decodeIfPresent(String.self, forKey: .cachedFeed)
    }
}

/// Every word the updater shows.
public enum UpdateWords {
    /// "Super Explorer 0.9.3 (369)" — the line on top of Settings ▸ Updates.
    public static func versionLine(_ info: AboutInfo) -> String {
        guard let build = info.build, build != info.version else { return "\(info.name) \(info.version)" }
        return "\(info.name) \(info.version) (\(build))"
    }

    /// The status line of Settings ▸ Updates.
    public static func status(_ state: UpdateState) -> String {
        switch state {
        case .idle: ""
        case .checking: String(localized: "Checking…")
        case .upToDate: String(localized: "Super Explorer is up to date.")
        case .available(let release): String(localized: "Super Explorer \(release.versionText) is available.")
        case .downloading(let progress): String(localized: "Downloading… \(percent(progress))")
        case .preparing: String(localized: "Getting the new version ready…")
        case .readyToRestart: String(localized: "The new version is ready. Restart Super Explorer to use it.")
        case .failed(let failure):
            failure.isAboutChecking
                ? String(localized: "Couldn't check for updates: \(failure.words)") : String(localized: "Couldn't update: \(failure.words)")
        }
    }

    /// "Last checked: Today at 14:05" / "Last checked: never".
    public static func lastChecked(_ date: Date?, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current) -> String {
        guard let date else { return String(localized: "Last checked: never") }
        return String(localized: "Last checked: \(Formatting.formatDate(date, now: now, calendar: calendar, locale: locale))")
    }

    /// "42%" — never above 100 or below 0.
    public static func percent(_ progress: Double) -> String { "\(Int((min(1, max(0, progress.isFinite ? progress : 0)) * 100).rounded(.down)))%" }

    /// The title of the green capsule in the title bar; `nil` = hidden. `known` is the newer release a check found (it stays while a
    /// later check is running or failed, and after an install that did not work: the user may try again).
    public static func capsuleTitle(state: UpdateState, known: UpdateRelease?) -> String? {
        switch state {
        case .available: String(localized: "Update")
        case .downloading(let progress): String(localized: "Updating… \(percent(progress))")
        case .preparing: String(localized: "Updating…")
        case .readyToRestart: String(localized: "Restart to Update")
        case .checking, .failed, .idle: known == nil ? nil : String(localized: "Update")
        case .upToDate: nil
        }
    }

    /// The capsule's tooltip and VoiceOver label.
    public static func capsuleHelp(state: UpdateState, known: UpdateRelease?) -> String {
        let version = known?.versionText ?? ""
        switch state {
        case .downloading, .preparing: return String(localized: "Updating Super Explorer to \(version)…")
        case .readyToRestart: return String(localized: "Super Explorer \(version) is ready — click to restart and use it")
        default: return String(localized: "Super Explorer \(version) is available — click to update")
        }
    }
}
