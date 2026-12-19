import Foundation

/// What the network layer said went wrong, in the three families `NWError` has (NB1). Core is Foundation-only, so the app turns its
/// `NWError` into this and the sentence is made (and unit-tested) here.
public enum SuperDropNetworkError: Equatable, Sendable {
    /// A DNS-SD error (`kDNSServiceErr_*`).
    case dns(Int32)
    /// A POSIX error number.
    case posix(Int32)
    case other
}

/// What Super Drop was doing when it failed.
public enum SuperDropNetworkActivity: Equatable, Sendable {
    case announcing
    case searching
}

/// Plain words for a network failure (never `"\(error)"`): they go on the empty map and into the test state, and NB12 builds on them.
public enum SuperDropNetworkProblem {
    public static let policyDeniedCode: Int32 = -65570  // kDNSServiceErr_PolicyDenied: Local Network access was refused
    public static let noAuthCode: Int32 = -65555  // kDNSServiceErr_NoAuth
    public static let serviceNotRunningCode: Int32 = -65563  // kDNSServiceErr_ServiceNotRunning

    /// Does this error mean "the person said no to Local Network access" (the system will not let the app on the network until
    /// System Settings says yes)?
    public static func isLocalNetworkRefused(_ error: SuperDropNetworkError) -> Bool {
        guard case .dns(let code) = error else { return false }
        return code == policyDeniedCode || code == noAuthCode
    }

    public static func sentence(_ error: SuperDropNetworkError, activity: SuperDropNetworkActivity) -> String {
        let doing =
            activity == .announcing
            ? String(localized: "announce this Mac") : String(localized: "look for other computers")
        if isLocalNetworkRefused(error) {
            return String(
                localized:
                    "Super Explorer isn’t allowed to use the local network, so Super Drop can’t \(doing). Turn on Super Explorer in System Settings ▸ Privacy & Security ▸ Local Network."
            )
        }
        switch error {
        case .dns(let code) where code == serviceNotRunningCode:
            return String(localized: "The system’s network discovery isn’t running, so Super Drop can’t \(doing). It will try again.")
        case .posix(let code) where code == ENETDOWN || code == ENETUNREACH || code == EHOSTUNREACH:
            return String(localized: "This Mac isn’t connected to a network, so Super Drop can’t \(doing). It will try again.")
        case .posix(let code) where code == EADDRINUSE:
            return String(localized: "The network port Super Drop needs is in use, so it can’t \(doing). It will try again.")
        default:
            return String(localized: "Super Drop can’t \(doing) right now. It will try again.")
        }
    }
}
