import Foundation

/// A fact the checklist could read, could not read, or read as the other thing (rule book §19.2). "Can't tell" is a state, never an error.
public enum SuperDropFact: String, Equatable, Sendable {
    case yes, no, unknown
}

/// One computer on the map that cannot work with this one (rule book §19.6).
public struct SuperDropIncompatibleComputer: Equatable, Sendable {
    public var name: String
    public var incompatibility: SuperDropIncompatibility
    public init(name: String, incompatibility: SuperDropIncompatibility) {
        self.name = name
        self.incompatibility = incompatibility
    }
}

/// Everything the checklist is made from, read by the app (rule book §19.2). The checks themselves are pure: `SuperDropDiagnosis.checks(for:)`.
public struct SuperDropDiagnosisFacts: Equatable, Sendable {
    /// 1. The service has started and its listener is up. `.no` comes with `notRunningReason` when there is one.
    public var running: SuperDropFact
    public var notRunningReason: String?
    /// 2. macOS lets the app use the local network: `.yes` allowed, `.no` refused (DNS-SD said "policy denied"), `.unknown` not tried yet.
    public var localNetworkAllowed: SuperDropFact
    /// 3. The firewall blocks connections to this app (`.yes` = blocks).
    public var firewallBlocks: SuperDropFact
    /// 4. The Mac is on a network (`.yes` = it is).
    public var onNetwork: SuperDropFact
    /// 5. A VPN takes the Mac's traffic (`.yes` = it does).
    public var vpnOn: SuperDropFact
    /// 6. The mode of this network (§16).
    public var visibility: SuperDropVisibility
    /// 7. Computers on the map now, whether one was ever seen in this run, how long the app has looked, and which computers on the map every connection to failed.
    public var computersOnMap: Int
    public var sawComputer: Bool
    public var secondsLooking: Double
    public var unreachable: [String]
    /// 8. The computers that cannot work with this one.
    public var incompatible: [SuperDropIncompatibleComputer]

    public init(
        running: SuperDropFact = .yes, notRunningReason: String? = nil, localNetworkAllowed: SuperDropFact = .yes, firewallBlocks: SuperDropFact = .no,
        onNetwork: SuperDropFact = .yes, vpnOn: SuperDropFact = .no, visibility: SuperDropVisibility = .everyone, computersOnMap: Int = 0,
        sawComputer: Bool = false, secondsLooking: Double = 0, unreachable: [String] = [], incompatible: [SuperDropIncompatibleComputer] = []
    ) {
        self.running = running
        self.notRunningReason = notRunningReason
        self.localNetworkAllowed = localNetworkAllowed
        self.firewallBlocks = firewallBlocks
        self.onNetwork = onNetwork
        self.vpnOn = vpnOn
        self.visibility = visibility
        self.computersOnMap = computersOnMap
        self.sawComputer = sawComputer
        self.secondsLooking = secondsLooking
        self.unreachable = unreachable
        self.incompatible = incompatible
    }
}

/// The one button a check may offer (rule book §19.1). The app maps each to what it does; none is built from data.
public enum SuperDropFix: String, Equatable, Sendable {
    case openPrivacySettings, openFirewallSettings, changeVisibility, connectByAddress, checkForUpdates

    public var title: String {
        switch self {
        case .openPrivacySettings: String(localized: "Open Privacy Settings")
        case .openFirewallSettings: String(localized: "Open Firewall Settings")
        case .changeVisibility: String(localized: "Change Who Can See This Mac")
        case .connectByAddress: String(localized: "Connect by Address…")
        case .checkForUpdates: String(localized: "Check for Updates")
        }
    }
}

public enum SuperDropCheckStatus: String, Equatable, Sendable {
    /// ✓
    case ok
    /// ✕
    case problem
    /// ? ("can't tell")
    case unknown
}

public enum SuperDropCheckID: String, CaseIterable, Sendable {
    case running, localNetwork, firewall, network, vpn, visibility, found, versions

    /// The check's name in a sentence that points at it ("Fix “Local Network access” first").
    public var name: String {
        switch self {
        case .running: String(localized: "Super Drop is running")
        case .localNetwork: String(localized: "Local Network access")
        case .firewall: String(localized: "The firewall")
        case .network: String(localized: "A network")
        case .vpn: String(localized: "A VPN")
        case .visibility: String(localized: "Who can see this Mac")
        case .found: String(localized: "Computers on this network")
        case .versions: String(localized: "Versions")
        }
    }
}

public struct SuperDropCheck: Equatable, Sendable, Identifiable {
    public var id: SuperDropCheckID
    public var status: SuperDropCheckStatus
    public var sentence: String
    /// More lines under the sentence (the reason Super Drop is not running; one line per computer that needs an update).
    public var details: [String]
    public var fix: SuperDropFix?

    public init(_ id: SuperDropCheckID, _ status: SuperDropCheckStatus, _ sentence: String, details: [String] = [], fix: SuperDropFix? = nil) {
        self.id = id
        self.status = status
        self.sentence = sentence
        self.details = details
        self.fix = fix
    }
}

/// NB12 (rule book §19.1): the checks, in their order, from the facts. Pure.
public enum SuperDropDiagnosis {
    /// How long the app looks before "no other computer has answered" is a problem (§19.1.1).
    public static let lookSeconds = 15.0

    /// The checks "computers are found" cannot be judged without (§19.1.1).
    public static let prerequisites: Set<SuperDropCheckID> = [.running, .localNetwork, .network]

    public static func checks(for facts: SuperDropDiagnosisFacts) -> [SuperDropCheck] {
        let first = [running(facts), localNetwork(facts), firewall(facts), network(facts), vpn(facts), visibility(facts)]
        return first + [found(facts, earlier: first), versions(facts)]
    }

    /// The first check that is a problem (the one the person should look at), or nil.
    public static func firstProblem(_ checks: [SuperDropCheck]) -> SuperDropCheck? { checks.first { $0.status == .problem } }

    static func running(_ f: SuperDropDiagnosisFacts) -> SuperDropCheck {
        switch f.running {
        case .yes: return SuperDropCheck(.running, .ok, String(localized: "Super Drop is running on this Mac."))
        case .no:
            return SuperDropCheck(.running, .problem, String(localized: "Super Drop isn’t running on this Mac."), details: f.notRunningReason.map { [$0] } ?? [])
        case .unknown: return SuperDropCheck(.running, .unknown, String(localized: "Super Drop is starting on this Mac…"))
        }
    }

    static func localNetwork(_ f: SuperDropDiagnosisFacts) -> SuperDropCheck {
        switch f.localNetworkAllowed {
        case .yes: return SuperDropCheck(.localNetwork, .ok, String(localized: "This Mac may use your local network."))
        case .no:
            return SuperDropCheck(
                .localNetwork, .problem, String(localized: "macOS doesn’t allow Super Explorer to find computers on your network."), fix: .openPrivacySettings)
        case .unknown: return SuperDropCheck(.localNetwork, .unknown, String(localized: "Can’t tell whether this Mac may use your local network."))
        }
    }

    static func firewall(_ f: SuperDropDiagnosisFacts) -> SuperDropCheck {
        switch f.firewallBlocks {
        case .no: return SuperDropCheck(.firewall, .ok, String(localized: "The firewall isn’t blocking Super Explorer."))
        case .yes: return SuperDropCheck(.firewall, .problem, String(localized: "The firewall blocks connections to Super Explorer."), fix: .openFirewallSettings)
        case .unknown: return SuperDropCheck(.firewall, .unknown, String(localized: "Can’t tell what the firewall does."))
        }
    }

    static func network(_ f: SuperDropDiagnosisFacts) -> SuperDropCheck {
        switch f.onNetwork {
        case .yes: return SuperDropCheck(.network, .ok, String(localized: "This Mac is on a network."))
        case .no: return SuperDropCheck(.network, .problem, String(localized: "This Mac isn’t on a network."))
        case .unknown: return SuperDropCheck(.network, .unknown, String(localized: "Can’t tell whether this Mac is on a network."))
        }
    }

    static func vpn(_ f: SuperDropDiagnosisFacts) -> SuperDropCheck {
        switch f.vpnOn {
        case .no: return SuperDropCheck(.vpn, .ok, String(localized: "No VPN is taking this Mac’s traffic."))
        case .yes:
            return SuperDropCheck(
                .vpn, .problem,
                String(localized: "A VPN is on and may keep this Mac from seeing computers on your network. Turn it off, or allow local network access in the VPN app."))
        case .unknown: return SuperDropCheck(.vpn, .unknown, String(localized: "Can’t tell whether a VPN is on."))
        }
    }

    static func visibility(_ f: SuperDropDiagnosisFacts) -> SuperDropCheck {
        switch f.visibility {
        case .everyone: return SuperDropCheck(.visibility, .ok, String(localized: "Other computers can see this Mac."))
        case .nobody: return SuperDropCheck(.visibility, .problem, String(localized: "This Mac is hidden on this network."), fix: .changeVisibility)
        case .trusted:
            return SuperDropCheck(
                .visibility, .problem, String(localized: "This Mac only shows itself to computers you trust on this network."), fix: .changeVisibility)
        }
    }

    static func found(_ f: SuperDropDiagnosisFacts, earlier: [SuperDropCheck]) -> SuperDropCheck {
        // §19.1.1: looking for computers needs three things: a running service, the system's leave to use the local network and a network. The firewall, a VPN and
        // who can see this Mac are independent facts about this Mac (they may be the reason nothing is found, and each is judged on its own), so they never hold this check back.
        if let blocking = earlier.first(where: { Self.prerequisites.contains($0.id) && $0.status == .problem }) {
            return SuperDropCheck(
                .found, .unknown,
                String(localized: "\(SuperDropCheckID.found.name): not checked yet. Fix “\(blocking.id.name)” first."))
        }
        let guestHint = String(localized: "Guest networks and some office networks keep computers apart — try another network, or connect by address.")
        if !f.unreachable.isEmpty, f.unreachable.count >= f.computersOnMap {
            let lead: String
            if f.unreachable.count == 1, let name = f.unreachable.first {
                lead = String(localized: "“\(name)” is on the map, but this Mac can’t connect to it.")
            } else {
                lead = String(localized: "\(f.unreachable.count) computers are on the map, but this Mac can’t connect to them.")
            }
            return SuperDropCheck(.found, .problem, lead + " " + guestHint, fix: .connectByAddress)
        }
        if f.sawComputer || f.computersOnMap > 0 {
            return SuperDropCheck(.found, .ok, String(localized: "Another computer has been found on this network."))
        }
        if f.secondsLooking < lookSeconds {
            return SuperDropCheck(.found, .unknown, String(localized: "Still looking for other computers…"))
        }
        return SuperDropCheck(
            .found, .problem, String(localized: "No other computer has answered on this network.") + " " + guestHint, fix: .connectByAddress)
    }

    static func versions(_ f: SuperDropDiagnosisFacts) -> SuperDropCheck {
        guard !f.incompatible.isEmpty else { return SuperDropCheck(.versions, .ok, String(localized: "Every computer found works with this one.")) }
        let lines = f.incompatible.map { $0.incompatibility.reason(name: $0.name) }
        let needsUpdate = f.incompatible.contains { $0.incompatibility.thisNeedsUpdate }
        return SuperDropCheck(.versions, .problem, lines[0], details: Array(lines.dropFirst()), fix: needsUpdate ? .checkForUpdates : nil)
    }
}
