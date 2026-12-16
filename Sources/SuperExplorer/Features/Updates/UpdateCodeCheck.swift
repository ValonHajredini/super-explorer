import Foundation
import Security
import SuperExplorerCore

/// What the Security framework says about an app on disk (X19). Pure reading — the verdict is Core's `UpdateIdentity`.
nonisolated enum UpdateCodeCheck {
    /// Strict, every architecture, every nested bundle: what `codesign --verify --deep --strict` checks.
    private static let strictFlags = SecCSFlags(rawValue: UInt32(kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate))

    private static func staticCode(at url: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        return SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess ? code : nil
    }

    private static func teamID(of code: SecStaticCode) -> String? {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: UInt32(kSecCSSigningInformation)), &info) == errSecSuccess,
            let dictionary = info as? [String: Any]
        else { return nil }
        return dictionary[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// The team identifier of the RUNNING app: `nil` for a development build (signed ad hoc).
    static func runningTeamID() -> String? {
        var running: SecCode?
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running else { return nil }
        var code: SecStaticCode?
        guard SecCodeCopyStaticCode(running, [], &code) == errSecSuccess, let code else { return nil }
        return teamID(of: code)
    }

    /// The facts of the staged copy at `app`. `requirementTeam` is the running app's team: the signature must then also satisfy "Apple's
    /// Developer ID of that team" (the chain of the certificate), not just carry the team's name.
    static func candidate(at app: URL, requirementTeam: String?) -> UpdateIdentity.Candidate {
        let info = Bundle(url: app)?.infoDictionary
        let id = info?["CFBundleIdentifier"] as? String
        let version = info?["CFBundleShortVersionString"] as? String
        guard let code = staticCode(at: app) else {
            return .init(bundleID: id, version: version, signatureValid: false, teamID: nil, satisfiesTeamRequirement: false)
        }
        let valid = SecStaticCodeCheckValidityWithErrors(code, strictFlags, nil, nil) == errSecSuccess
        var meets = false
        if let team = requirementTeam, let text = UpdateIdentity.requirement(teamID: team) {
            var requirement: SecRequirement?
            if SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement {
                meets = SecStaticCodeCheckValidityWithErrors(code, strictFlags, requirement, nil) == errSecSuccess
            }
        }
        return .init(bundleID: id, version: version, signatureValid: valid, teamID: teamID(of: code), satisfiesTeamRequirement: meets)
    }
}
