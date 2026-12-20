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

    public init(gatewayIPv4: String? = nil, gatewayMAC: String? = nil, interface: String? = nil) {
        self.gatewayIPv4 = gatewayIPv4
        self.gatewayMAC = gatewayMAC
        self.interface = interface
    }

    /// From the two dictionaries the system keeps: `State:/Network/Global/IPv4` (`PrimaryService`, `PrimaryInterface`, `Router`) and the primary
    /// service's `State:/Network/Service/<id>/IPv4` (`Router`, `ARPResolvedHardwareAddress`, `ARPResolvedIPAddress`, `InterfaceName`). A hardware address the
    /// system resolved for another address than the router's counts for nothing.
    public init(global: [String: Any], service: [String: Any]) {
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

public enum SuperDropNetworkFingerprint {
    /// The fingerprint text of a network: the first 16 bytes of SHA-256 over `sd-net-1|<router MAC>|<router IPv4>`, as 32 lower-case hex digits - or `nil`
    /// when the network cannot be told from another one (no router, no hardware address, an address that is no address). **The address of the router
    /// alone is never enough** (every home network is `192.168.1.1`): a network with no hardware address for its router counts as a NEW network, every
    /// time. The text is hashed, kept only on this Mac and never shown or sent.
    public static func make(_ inputs: SuperDropNetworkInputs) -> String? {
        guard let ip = inputs.gatewayIPv4, isIPv4(ip), let mac = inputs.gatewayMAC.flatMap({ SuperDropNetworkInputs.normalized(mac: $0) }), isUsable(mac: mac) else { return nil }
        let digest = SHA256.hash(data: Data("sd-net-1|\(mac)|\(ip)".utf8))
        return digest.prefix(16).map { String(format: "%02x", $0) }.joined()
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

/// Reads the main network service from the system's dynamic store (`SCDynamicStore`: no permission, no network traffic). Cheap, but call it off the main
/// thread anyway.
public enum SuperDropNetworkProbe {
    public static func read() -> SuperDropNetworkInputs {
        guard let store = SCDynamicStoreCreate(nil, "app.superexplorer.superdrop.network" as CFString, nil, nil),
            let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any]
        else { return SuperDropNetworkInputs() }
        var service: [String: Any] = [:]
        if let id = global["PrimaryService"] as? String,
            let found = SCDynamicStoreCopyValue(store, "State:/Network/Service/\(id)/IPv4" as CFString) as? [String: Any]
        {
            service = found
        }
        return SuperDropNetworkInputs(global: global, service: service)
    }
}
