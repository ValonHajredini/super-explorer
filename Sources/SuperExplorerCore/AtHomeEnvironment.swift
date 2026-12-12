import Foundation

/// The `SE_*` test seams of R1 (Feels at home), parsed here — beside the rules they steer — instead of in `AppEnvironment`, which
/// every story edits. **All of them only work with `SE_E2E=1`** (an installed app drops every `SE_*` variable anyway, R2), so a real
/// Mac never lists a folder as forbidden or waits for anything because of one.
public struct AtHomeEnvironment: Sendable, Equatable {
    /// `SE_FAKE_EPERM` — folders (`:`-separated) that fail to list with `EPERM`, themselves and everything inside them: the error
    /// macOS gives an app the user has not allowed into Documents / Desktop… A test cannot make the real privacy prompt say no.
    public var fakePermissionDenied: [URL] = []
    /// `SE_VANISHED_SETTLE_MS` — how long a vanished folder is left alone before its panes move (default 600): a test makes it long
    /// to look at the "no longer exists" state, or short to wait less.
    public var vanishedSettleMilliseconds: Int?
    /// `SE_E2E_OPEN_ON_LAUNCH` — a JSON array of paths handed to the app the way `application(_:open:)` does, while it is still
    /// launching: the delivery-during-launch test.
    public var openOnLaunch: [URL] = []

    public init() {}

    public init(env: [String: String]) {
        guard env["SE_E2E"] == "1" else { return }
        func nonEmpty(_ key: String) -> String? { env[key].flatMap { $0.isEmpty ? nil : $0 } }
        fakePermissionDenied = (nonEmpty("SE_FAKE_EPERM") ?? "").split(separator: ":").map {
            PathUtil.url(($0 as NSString).expandingTildeInPath)
        }
        vanishedSettleMilliseconds = nonEmpty("SE_VANISHED_SETTLE_MS").flatMap { Int($0) }.map { max(0, $0) }
        if let json = nonEmpty("SE_E2E_OPEN_ON_LAUNCH"), let data = json.data(using: .utf8),
            let paths = try? JSONDecoder().decode([String].self, from: data)
        {
            openOnLaunch = paths.map { URL(fileURLWithPath: $0) }
        }
    }

    /// Does listing `folder` fail with `EPERM` (it is one of the fake folders, or inside one)?
    public func failsWithPermissionDenied(_ folder: URL) -> Bool {
        let folder = folder.fileNormalized
        return fakePermissionDenied.contains { $0 == folder || PathUtil.isInside(folder, of: $0) }
    }

    /// The error such a listing throws: shaped like the real one (a Cocoa "no permission" whose underlying error is POSIX `EPERM`),
    /// so the code that reads it is the code that reads a real one.
    public static func permissionDeniedError(for folder: URL) -> NSError {
        NSError(
            domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError,
            userInfo: [
                NSFilePathErrorKey: folder.path,
                NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM)),
                NSLocalizedDescriptionKey:
                    "The folder “\(folder.lastPathComponent)” couldn’t be opened because you don’t have permission to view it.",
            ])
    }

    /// The settle time for a vanished folder.
    public var settleMilliseconds: Int { vanishedSettleMilliseconds ?? VanishedFolder.settleMilliseconds }
}
