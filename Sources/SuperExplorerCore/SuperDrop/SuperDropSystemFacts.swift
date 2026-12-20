import Foundation

/// NB12 (rule book §19.2): what the Mac's own tools say, read into facts. Pure: the app runs the tools (`BoundedProcess`) and hands the text here.
/// Measured on macOS 27.2.1 with no root: `socketfilterfw --getglobalstate / --getblockall / --getappblocked <path>` answer, `defaults read com.apple.alf` does not.
public enum SuperDropSystemFacts {
    /// "Firewall is enabled. (State = 1)" / "Firewall is disabled. (State = 0)" → on or off; anything else → `nil` (can't tell).
    public static func firewallIsOn(globalState text: String) -> Bool? {
        let lower = text.lowercased()
        if lower.contains("firewall is enabled") { return true }
        if lower.contains("firewall is disabled") { return false }
        if let state = lower.range(of: "state = ") {
            switch lower[state.upperBound...].first { case "0": return false; case "1", "2": return true; default: return nil }
        }
        return nil
    }

    /// "Firewall has block all state set to enabled." → true; "…disabled." → false; else nil.
    public static func blocksAll(_ text: String) -> Bool? {
        let lower = text.lowercased()
        guard lower.contains("block all") else { return nil }
        if lower.contains("set to enabled") { return true }
        if lower.contains("set to disabled") { return false }
        return nil
    }

    /// "Incoming connection to /path is permitted." → false; "…is blocked." → true; else nil.
    public static func appIsBlocked(_ text: String) -> Bool? {
        let lower = text.lowercased()
        guard lower.contains("incoming connection to") else { return nil }
        if lower.contains("is blocked") { return true }
        if lower.contains("is permitted") { return false }
        return nil
    }

    /// The firewall's verdict for this app: `.yes` blocks it. Off = `.no`; on and "block all" or this app blocked = `.yes`; stealth mode alone is fine (a probe is not a connection);
    /// a read that failed or said something unknown for what decides = `.unknown`.
    public static func firewallBlocks(globalState: String?, blockAll: String?, appBlocked: String?) -> SuperDropFact {
        guard let globalState, let on = firewallIsOn(globalState: globalState) else { return .unknown }
        if !on { return .no }
        if let blockAll, blocksAll(blockAll) == true { return .yes }
        if let appBlocked, appIsBlocked(appBlocked) == true { return .yes }
        if blockAll == nil || blocksAll(blockAll ?? "") == nil { return .unknown }
        if appBlocked == nil || appIsBlocked(appBlocked ?? "") == nil { return .unknown }
        return .no
    }

    /// A VPN takes the traffic when the unscoped default route (the one without the `I` flag) leaves over a tunnel interface (`utun`, `ipsec`, `ppp`, `tun`, `tap`) —
    /// the `utun0…5` interfaces always exist on a Mac, so their presence says nothing. `netstat -rn -f inet` lines: "default  10.8.0.1  UGScg  utun7".
    public static func vpnTakesTraffic(routes text: String) -> SuperDropFact {
        var sawDefault = false
        for line in text.split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.first == "default", parts.count >= 4 else { continue }
            let flags = parts[2]
            let interface = parts[parts.count - 1]
            if flags.contains("I") { continue }  // scoped to an interface: not the one the system sends traffic by
            sawDefault = true
            if ["utun", "ipsec", "ppp", "tun", "tap"].contains(where: { interface.hasPrefix($0) }) { return .yes }
        }
        return sawDefault ? .no : .unknown
    }

    /// `scutil --nc list` prints one line per VPN service; a connected one has "(Connected)".
    public static func vpnConnected(ncList text: String) -> Bool { text.contains("(Connected)") }
}
