import Foundation

/// The five steps of the Welcome window (ON1), in order.
public enum WelcomeStep: Int, CaseIterable, Sendable {
    case welcome, goStraightToIt, seeAFile, doMore, makeItYours

    public var number: Int { rawValue + 1 }
    public static var count: Int { allCases.count }
    public var next: WelcomeStep? { WelcomeStep(rawValue: rawValue + 1) }
    public var previous: WelcomeStep? { WelcomeStep(rawValue: rawValue - 1) }
    public var isFirst: Bool { self == .welcome }
    public var isLast: Bool { self == .makeItYours }
}

/// What the app remembers about onboarding (settings namespace `welcome`): that the first-run window was shown, and the checklist.
/// Written when the window **shows**, not when it is finished: a quit or a crash half-way never brings it back.
public struct WelcomeRecord: Codable, Equatable, Sendable {
    public static let namespace = "welcome"

    public enum Origin: String, Codable, Sendable {
        /// Welcome was shown the first time this user data was used.
        case firstRun = "first-run"
        /// The app was already in use when onboarding arrived (an update): nothing was shown, and nothing ever is by itself.
        case existingUser = "existing-user"
    }

    public var origin: Origin
    public var gettingStarted = GettingStartedState()

    public init(origin: Origin) { self.origin = origin }

    private enum CodingKeys: String, CodingKey { case origin, gettingStarted }

    /// A file from another version or edited by hand: a record that exists at all means "this has been decided", so an origin that
    /// cannot be read is `existingUser` (it shows nothing) and a checklist that cannot be read starts over.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        origin = (try? c.decodeIfPresent(Origin.self, forKey: .origin)) ?? .existingUser
        gettingStarted = (try? c.decodeIfPresent(GettingStartedState.self, forKey: .gettingStarted)) ?? GettingStartedState()
    }
}

/// What the app does about Welcome at launch.
public enum FirstRunDecision: Equatable, Sendable {
    /// Show the window, and write the record when it shows.
    case show
    /// Somebody who already uses the app: write the record at once and show nothing.
    case recordExistingUser
    /// Already decided (or a test run that does not ask for it).
    case nothing
}

public enum FirstRun {
    /// **First run** = no welcome record AND no saved session AND no preferences: nobody has used the app with this user data. Decided before
    /// the session recorder writes its first file (afterwards every user has a session).
    ///
    /// - Parameter rulesApply: `false` under `SE_E2E=1` unless `SE_FIRST_RUN=1` — every other end-to-end test starts with fresh user data
    ///   and must not meet a window in front of its folder.
    public static func decide(record: WelcomeRecord?, hasSession: Bool, hasPreferences: Bool, rulesApply: Bool = true) -> FirstRunDecision {
        guard rulesApply, record == nil else { return .nothing }
        return hasSession || hasPreferences ? .recordExistingUser : .show
    }
}

/// What "Allow Access…" in step 5 can say about one folder.
public enum FolderAccessAnswer: String, Sendable, Equatable {
    case allowed
    case refused
    /// The folder is not there (a Mac without a Downloads folder) or could not be read for another reason: nothing was allowed or
    /// refused, so step 5 says nothing about it rather than claim access.
    case unknown

    /// `EPERM` / `EACCES` while reading the folder is "not allowed"; reading it without an error is "allowed"; anything else (`ENOENT`,
    /// `ENOTDIR`, a busy volume) is neither, and no line is claimed for it.
    public static func from(posixError code: Int32?) -> FolderAccessAnswer {
        guard let code else { return .allowed }
        return code == EPERM || code == EACCES ? .refused : .unknown
    }

    /// Step 5 shows a line for this answer.
    public var isShown: Bool { self != .unknown }
}

/// The folders step 5 asks for, in the order macOS is asked.
public enum WelcomeFolders {
    public static let names = ["Desktop", "Documents", "Downloads"]

    public static func urls(home: URL) -> [URL] { names.map { home.appendingPathComponent($0, isDirectory: true) } }

    /// "Desktop — Allowed" / "Desktop — Not allowed".
    public static func line(name: String, answer: FolderAccessAnswer) -> String {
        switch answer {
        case .allowed: String(localized: "\(name) — Allowed")
        case .refused: String(localized: "\(name) — Not allowed")
        case .unknown: String(localized: "\(name) — Not available")
        }
    }
}
