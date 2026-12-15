import Foundation

/// Is the app in a downloaded disk image the app the user would want in place of the running one? (X19)
///
/// The rules are pure: the facts about the downloaded copy (read from the STAGED copy, after it was copied out of the image, so there
/// is no gap between checking and using it) and about the running app are plain values.
public enum UpdateIdentity {
    /// What was read from the staged copy.
    public struct Candidate: Equatable, Sendable {
        public var bundleID: String?
        public var version: String?
        /// `SecStaticCodeCheckValidity` (strict, every architecture, nested code) passed.
        public var signatureValid: Bool
        /// The signer's team identifier (`nil` = signed ad hoc, or not at all).
        public var teamID: String?
        /// The signature also satisfies "Apple's Developer ID of THIS team" (`requirement(teamID:)`): the chain ends at Apple's root. A team
        /// identifier alone is only text in the signature; the chain is what proves it.
        public var satisfiesTeamRequirement: Bool

        public init(bundleID: String?, version: String?, signatureValid: Bool, teamID: String?, satisfiesTeamRequirement: Bool) {
            self.bundleID = bundleID
            self.version = version
            self.signatureValid = signatureValid
            self.teamID = teamID
            self.satisfiesTeamRequirement = satisfiesTeamRequirement
        }
    }

    /// The running app.
    public struct Running: Equatable, Sendable {
        public var bundleID: String?
        public var version: String
        /// `nil` = a development build (ad-hoc signed).
        public var teamID: String?

        public init(bundleID: String?, version: String, teamID: String?) {
            self.bundleID = bundleID
            self.version = version
            self.teamID = teamID
        }
    }

    /// `nil` = accept. `release` is the version the release says it carries; `allowAdHoc` is the test run's licence: an ad-hoc app may be
    /// replaced by an ad-hoc app of the same bundle identifier, so the swap itself can be proven without a developer certificate.
    public static func refusal(candidate: Candidate, running: Running, release: AppVersion, allowAdHoc: Bool) -> UpdateFailure? {
        guard let id = candidate.bundleID, !id.isEmpty, id == running.bundleID else { return .wrongApp }
        guard let text = candidate.version, let found = AppVersion(text), found == release else {
            return .wrongVersion(found: candidate.version ?? "?", expected: release.description)
        }
        if let current = AppVersion(running.version), found <= current { return .notNewer(found: found.description, running: running.version) }
        guard candidate.signatureValid else { return .signatureInvalid }
        guard let team = running.teamID else {
            // a development build: only a test run may update one, and only with an ad-hoc app
            guard allowAdHoc else { return .cannotReplace(.developmentBuild) }
            return candidate.teamID == nil ? nil : .wrongDeveloper
        }
        guard let theirs = candidate.teamID else { return .unsigned }
        guard theirs == team, candidate.satisfiesTeamRequirement else { return .wrongDeveloper }
        return nil
    }

    /// The code requirement "Apple's Developer ID, of this team" (what `codesign -d -r-` prints for a Developer ID app). `nil` when `teamID`
    /// is not ten letters and digits — it is put into a requirement, so it must not be anything else.
    public static func requirement(teamID: String) -> String? {
        guard teamID.count == 10, teamID.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else { return nil }
        return "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"\(teamID)\""
    }
}

/// Where the app is, and whether it can take a new version's place there.
public enum UpdatePlacement {
    public struct Facts: Equatable, Sendable {
        public var bundlePath: String
        /// The app's folder and the app itself can be changed by this user.
        public var parentWritable: Bool
        public var bundleWritable: Bool
        /// The volume the app is on cannot be written to (a mounted disk image, a DVD…).
        public var volumeReadOnly: Bool
        /// A development build (no team identifier).
        public var isDevelopmentBuild: Bool
        public var isE2E: Bool

        public init(bundlePath: String, parentWritable: Bool, bundleWritable: Bool, volumeReadOnly: Bool, isDevelopmentBuild: Bool, isE2E: Bool) {
            self.bundlePath = bundlePath
            self.parentWritable = parentWritable
            self.bundleWritable = bundleWritable
            self.volumeReadOnly = volumeReadOnly
            self.isDevelopmentBuild = isDevelopmentBuild
            self.isE2E = isE2E
        }
    }

    /// `nil` = the app can replace itself where it is.
    public static func obstacle(_ facts: Facts) -> UpdateFailure.CannotReplace? {
        if facts.isDevelopmentBuild && !facts.isE2E { return .developmentBuild }
        if facts.bundlePath.contains("/AppTranslocation/") { return .translocated }
        if facts.volumeReadOnly { return .readOnlyVolume }
        if !facts.parentWritable || !facts.bundleWritable {
            let parent = (facts.bundlePath as NSString).deletingLastPathComponent
            return .folderNotWritable((parent as NSString).lastPathComponent.isEmpty ? parent : (parent as NSString).lastPathComponent)
        }
        return nil
    }
}

/// The hidden copy of the new version next to the running app, until the swap (same folder = same volume, so the final rename is atomic).
public enum UpdateStaging {
    static let prefix = ".Super Explorer.updating-"

    public static func name(pid: Int32) -> String { "\(prefix)\(pid).app" }

    /// Is `name` a staging copy of ours that a run which is over left behind? Another running copy's own staging is never one.
    public static func isLeftover(_ name: String, ownPID: Int32, isAlive: (Int32) -> Bool) -> Bool {
        guard name.hasPrefix(prefix), name.hasSuffix(".app") else { return false }
        let number = name.dropFirst(prefix.count).dropLast(".app".count)
        guard let pid = Int32(number) else { return true }  // no readable owner: nobody's
        return pid == ownPID || !isAlive(pid)
    }
}

/// Reopening after the swap, from outside the app (it has quit by then).
public enum UpdateRelaunch {
    /// The arguments of `/bin/sh`: a constant script that waits for the old process to end and opens the app PATH. The pid and the path are
    /// POSITIONAL parameters (`$1`, `$2`) — never put into the script's text, so no path can ever be read as a command.
    public static func shellArguments(pid: Int32, path: String) -> [String] {
        ["-c", script, "relaunch", String(pid), path]
    }

    static let script = "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; exec /usr/bin/open \"$2\""

    /// What a test run writes instead of relaunching (`<SE_USER_DATA>/e2e-relaunch.json`).
    public static func record(path: String, pid: Int32) -> Data {
        let object: [String: Any] = ["path": path, "pid": Int(pid)]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }
}
