import CryptoKit
import Foundation
import SystemConfiguration

/// NB9 (rule book §16.4): what tells one network from another **without any permission** - never the Wi-Fi name or BSSID (CoreWLAN wants the
/// Location permission for them on this macOS), nothing sent anywhere. The router the Mac reaches the internet through, and that router's hardware
/// address, are what the system itself keeps in its dynamic store (`State:/Network/Service/<id>/IPv4`: `Router`, `ARPResolvedHardwareAddress`, the
/// `NetworkSignature` it builds from both), readable by every process with no permission.
public struct SuperDropNetworkInputs: Equatable, Sendable {
    /// The IPv4 address of the router (the gateway of the main service), `192.168.86.1`.
    public var gatewayIPv4: String?
    /// The router's hardware address as the system resolved it, lower case, colon separated: `b0:e4:d5:20:66:d4`.
    public var gatewayMAC: String?
    /// The interface the main service is on (`en0`) - for the test state, never part of the fingerprint (the same router over Wi-Fi and over a cable
    /// is the same network).
    public var interface: String?
    /// The service is on a wired adapter (the system's hardware type "Ethernet": a built-in port, a USB or Thunderbolt adapter, the Thunderbolt Bridge). Wi-Fi is not.
    public var isWired: Bool
    /// The IPv4 addresses of this Mac on the service (`192.168.86.179`, or `169.254.12.7` when no one gave it one). Only their class matters (§16.5), never the number.
    public var addresses: [String]

    public init(gatewayIPv4: String? = nil, gatewayMAC: String? = nil, interface: String? = nil, isWired: Bool = false, addresses: [String] = []) {
        self.gatewayIPv4 = gatewayIPv4
        self.gatewayMAC = gatewayMAC
        self.interface = interface
        self.isWired = isWired
        self.addresses = addresses
    }

    /// From the two dictionaries the system keeps: `State:/Network/Global/IPv4` (`PrimaryService`, `PrimaryInterface`, `Router`) and the primary
    /// service's `State:/Network/Service/<id>/IPv4` (`Router`, `ARPResolvedHardwareAddress`, `ARPResolvedIPAddress`, `InterfaceName`). A hardware address the
    /// system resolved for another address than the router's counts for nothing.
    public init(global: [String: Any], service: [String: Any], setup: [String: Any] = [:]) {
        self.isWired = (setup["Hardware"] as? String) == "Ethernet"
        self.addresses = (service["Addresses"] as? [String]) ?? []
        let router = (service["Router"] as? String) ?? (global["Router"] as? String)
        self.gatewayIPv4 = router
        let resolvedFor = service["ARPResolvedIPAddress"] as? String
        if let mac = service["ARPResolvedHardwareAddress"] as? String, resolvedFor == nil || resolvedFor == router {
            self.gatewayMAC = Self.normalized(mac: mac)
        } else {
            self.gatewayMAC = nil
        }
        self.interface = (service["InterfaceName"] as? String) ?? (global["PrimaryInterface"] as? String)
    }

    /// `6:44:97:ef:48:58` -> `06:44:97:ef:48:58`, upper case -> lower; nil for anything that is not six hex pairs.
    static func normalized(mac: String) -> String? {
        let parts = mac.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6, parts.allSatisfy({ (1...2).contains($0.count) && $0.allSatisfy(\.isHexDigit) }) else { return nil }
        return parts.map { $0.count == 1 ? "0" + $0.lowercased() : $0.lowercased() }.joined(separator: ":")
    }
}

/// What one network service of this Mac comes to (§16.5): a network it can tell from the others, one it cannot **yet** (the router is there but its hardware address
/// was not resolved: just after waking up, just after a lease), or one it cannot tell at all.
public struct SuperDropNetworkLink: Equatable, Sendable {
    public var fingerprint: String?
    /// The router is there and its hardware address is not known yet: look again in a moment (§16.5), do not ask.
    public var isPending: Bool

    public init(fingerprint: String?, isPending: Bool = false) {
        self.fingerprint = fingerprint
        self.isPending = isPending
    }

    public static let unknown = SuperDropNetworkLink(fingerprint: nil)
    public static let pending = SuperDropNetworkLink(fingerprint: nil, isPending: true)
}

/// How long a "not known yet" reading may stay quiet before it counts as unknown (and asks): a router that never answers ARP must not hide the question for ever.
public struct SuperDropPendingTracker: Equatable, Sendable {
    public static let limitSeconds: TimeInterval = 30
    public static let retrySeconds: TimeInterval = 2
    public private(set) var since: Date?

    public init() {}

    public func expired(now: Date) -> Bool { since.map { now.timeIntervalSince($0) >= Self.limitSeconds } ?? false }

    /// Tell it what the last reading was: a reading that is not pending starts the count again.
    public mutating func note(pending: Bool, now: Date) {
        if pending { if since == nil { since = now } } else { since = nil }
    }
}

public enum SuperDropNetworkFingerprint {
    /// The link of one service (§16.5). A router with a resolved hardware address is a network like any other; a router whose address is not resolved **yet** is pending;
    /// a **wired** service with no router at all (a cable between two Macs, a Thunderbolt Bridge, a switch with no DHCP) is one stable "cable with no router" network per
    /// kind of address (self-assigned `169.254/16`, or any other), so the person is asked once and not at every plug-in. A wireless service with no router, a service
    /// with an address that is no address, and a service with no address at all cannot be told: unknown, which asks every time.
    public static func link(_ inputs: SuperDropNetworkInputs) -> SuperDropNetworkLink {
        if let ip = inputs.gatewayIPv4 {
            if let fingerprint = make(inputs) { return SuperDropNetworkLink(fingerprint: fingerprint) }
            return isIPv4(ip) && inputs.gatewayMAC == nil ? .pending : .unknown
        }
        guard inputs.isWired, !inputs.addresses.isEmpty, inputs.addresses.allSatisfy(isIPv4) else { return .unknown }
        let kind = inputs.addresses.allSatisfy { $0.hasPrefix("169.254.") } ? "selfassigned" : "local"
        return SuperDropNetworkLink(fingerprint: hash("sd-net-1|link|wired|\(kind)"))
    }

    private static func hash(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The fingerprint text of a network: the first 16 bytes of SHA-256 over `sd-net-1|<router MAC>|<router IPv4>`, as 32 lower-case hex digits - or `nil`
    /// when the network cannot be told from another one (no router, no hardware address, an address that is no address). **The address of the router
    /// alone is never enough** (every home network is `192.168.1.1`): a network with no hardware address for its router counts as a NEW network, every
    /// time. The text is hashed, kept only on this Mac and never shown or sent.
    public static func make(_ inputs: SuperDropNetworkInputs) -> String? {
        guard let ip = inputs.gatewayIPv4, isIPv4(ip), let mac = inputs.gatewayMAC.flatMap({ SuperDropNetworkInputs.normalized(mac: $0) }), isUsable(mac: mac) else { return nil }
        return hash("sd-net-1|\(mac)|\(ip)")
    }

    static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            !part.isEmpty && part.count <= 3 && part.allSatisfy { $0 >= "0" && $0 <= "9" } && (Int(part) ?? 256) <= 255
        } && text != "0.0.0.0"
    }

    /// Six pairs of hex digits that are neither all zero nor all ones.
    static func isUsable(mac: String) -> Bool {
        let parts = mac.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6, parts.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isHexDigit) }) else { return false }
        return Set(parts) != ["00"] && Set(parts) != ["ff"]
    }

    /// Whether a fingerprint text is one this version makes (32 lower-case hex digits) - what a settings file is allowed to hold.
    public static func isFingerprint(_ text: String) -> Bool {
        text.utf8.count == 32 && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }
}

/// Reads the network services that reach a local network from the system's dynamic store (`SCDynamicStore`: no permission, no network traffic). Cheap, but call it off the
/// main thread anyway. **Every active wired or Wi-Fi service counts** (the primary one first): the Mac is visible on all of them. VPNs, tunnels and the virtual bridges of
/// virtual machines are no network of the person's and are left out (§16.5).
public enum SuperDropNetworkProbe {
    public static func readAll() -> [SuperDropNetworkInputs] {
        guard let store = SCDynamicStoreCreate(nil, "app.superexplorer.superdrop.network" as CFString, nil, nil) else { return [] }
        let global = (SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]) ?? [:]
        let primary = global["PrimaryService"] as? String
        var ids: [String] = primary.map { [$0] } ?? []
        let prefix = "State:/Network/Service/"
        let keys = (SCDynamicStoreCopyKeyList(store, "State:/Network/Service/.*/IPv4" as CFString) as? [String]) ?? []
        for key in keys.sorted() where key.hasPrefix(prefix) && key.hasSuffix("/IPv4") {
            let id = String(key.dropFirst(prefix.count).dropLast("/IPv4".count))
            if !ids.contains(id) { ids.append(id) }
        }
        var result: [SuperDropNetworkInputs] = []
        for id in ids {
            guard let service = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(id)/IPv4" as CFString) as? [String: Any],
                let setup = SCDynamicStoreCopyValue(store, "Setup:/Network/Service/\(id)/Interface" as CFString) as? [String: Any],
                let hardware = setup["Hardware"] as? String, hardware == "Ethernet" || hardware == "AirPort"
            else { continue }
            result.append(SuperDropNetworkInputs(global: id == primary ? global : [:], service: service, setup: setup))
        }
        return result
    }
}
