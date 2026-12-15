import Foundation
import Security

/// Who an app is, for "is this the app that is already there?" (H3): its bundle identifier and who signed it. A file name
/// says neither.
public struct AppIdentity: Equatable, Sendable {
    public var bundleID: String?
    /// The signer's team (`nil` = ad hoc, unsigned, or Apple's own software).
    public var teamID: String?
    /// The signer in words ("Marseco SH.P.K. (GJ5J8Q2235)"), for an alert.
    public var developer: String?
    /// Apple's own software, which carries no team identifier.
    public var isApple: Bool

    public init(bundleID: String?, teamID: String?, developer: String? = nil, isApple: Bool = false) {
        self.bundleID = bundleID
        self.teamID = teamID
        self.developer = developer
        self.isApple = isApple
    }

    /// The same program from the same maker. Anything that cannot be shown to be — no identifier, no signer on either side —
    /// is not.
    public func isSameApp(as other: AppIdentity) -> Bool {
        guard let bundleID, !bundleID.isEmpty, bundleID == other.bundleID else { return false }
        if isApple || other.isApple { return isApple && other.isApple }
        guard let teamID, !teamID.isEmpty else { return false }
        return teamID == other.teamID
    }
}

/// **May an app be installed without a person deciding (H2)?** Only one whose code signature seal is intact **and** which
/// Gatekeeper accepts: notarized Developer ID, the App Store, or Apple. Everything is read through the system (`Security`,
/// `spctl`); nothing here judges a certificate itself.
public enum AppTrust {
    /// The signature seal: the app and everything nested in it is exactly what was signed, on every architecture.
    /// `false` for an unsigned app, and for one changed after signing. An ad-hoc signature has an intact seal too — who made
    /// it is Gatekeeper's question.
    public static func sealIsIntact(_ app: URL) -> Bool {
        guard let code = staticCode(app) else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
    }

    /// Read from `Info.plist` and the signature. A team identifier here is the signature's own claim; for the app being
    /// installed, `gatekeeperAccepts` is what has proven it.
    public static func identity(of app: URL) -> AppIdentity {
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        var identity = AppIdentity(bundleID: info?["CFBundleIdentifier"] as? String, teamID: nil)
        guard let code = staticCode(app) else { return identity }
        var apple: SecRequirement?
        if SecRequirementCreateWithString("anchor apple" as CFString, [], &apple) == errSecSuccess, let apple {
            identity.isApple = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), apple) == errSecSuccess
        }
        var found: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &found) == errSecSuccess,
            let signing = found as? [String: Any]
        else { return identity }
        identity.teamID = signing[kSecCodeInfoTeamIdentifier as String] as? String
        if let leaf = (signing[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first,
            let summary = SecCertificateCopySubjectSummary(leaf) as String?
        {
            identity.developer = summary.replacingOccurrences(of: "Developer ID Application: ", with: "")
        }
        // the App Store signs with a certificate of its own, which names no developer
        if identity.developer?.hasPrefix("Apple Mac OS Application Signing") == true { identity.developer = identity.teamID }
        return identity
    }

    private static let spctl = URL(fileURLWithPath: "/usr/sbin/spctl")

    /// Gatekeeper's own verdict, as if the app were about to be opened. Anything but a clear yes (rejected, no answer in time) is no.
    public static func gatekeeperAccepts(_ app: URL) -> Bool {
        BoundedProcess.run(executable: spctl, arguments: ["--assess", "--type", "execute", app.path], timeout: 120).succeeded
    }

    static func staticCode(_ app: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess else { return nil }
        return code
    }
}
