import Foundation
import Security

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
