import Foundation
import Network

/// NB12 (rule book §19.3, §19.4): an address a person types to reach a computer the network did not show.
public struct SuperDropTypedAddress: Equatable, Hashable, Sendable {
    /// The one port a computer tries first (§19.3). An address typed without a port means this one.
    public static let defaultPort = 45871

    public enum Kind: Equatable, Hashable, Sendable { case ipv4, ipv6, name }

    /// The host as it is connected to: `192.168.1.23`, `fe80::1%en0` (no brackets), `anna-mbp.local`.
    public var host: String
    public var port: Int
    public var kind: Kind

    public init(host: String, port: Int = SuperDropTypedAddress.defaultPort, kind: Kind) {
        self.host = host
        self.port = port
        self.kind = kind
    }

    /// The text shown and stored: the port only when it is not the default; an IPv6 address in brackets.
    public var text: String {
        let shown = kind == .ipv6 ? "[\(host)]" : host
        return port == Self.defaultPort ? shown : "\(shown):\(port)"
    }

    /// The same, always with the port (for a log line).
    public var fullText: String { "\(kind == .ipv6 ? "[\(host)]" : host):\(port)" }

    public var endpoint: NWEndpoint? {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return nil }
        return .hostPort(host: NWEndpoint.Host(host), port: port)
    }

    public static let maxNameBytes = 253
    public static let maxTextBytes = 300

    /// Reads what a person typed. `nil` = "That isn't an address."
    public static func parse(_ typed: String) -> SuperDropTypedAddress? {
        let text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= maxTextBytes else { return nil }
        guard text.unicodeScalars.allSatisfy({ $0.isASCII && $0.value >= 0x21 && $0.value < 0x7F }) else { return nil }
        if text.hasPrefix("[") {
            guard let close = text.firstIndex(of: "]") else { return nil }
            let inside = String(text[text.index(after: text.startIndex)..<close])
            let rest = String(text[text.index(after: close)...])
            guard isIPv6(inside) else { return nil }
            var port = defaultPort
            if !rest.isEmpty {
                guard rest.hasPrefix(":"), let value = parsePort(String(rest.dropFirst())) else { return nil }
                port = value
            }
            return SuperDropTypedAddress(host: inside, port: port, kind: .ipv6)
        }
        // an IPv6 address must be in brackets: with two or more ":" and no bracket a trailing group could be a port
        let colons = text.filter { $0 == ":" }.count
        guard colons <= 1 else { return nil }
        var host = text
        var port = defaultPort
        if colons == 1 {
            let parts = text.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let value = parsePort(String(parts[1])) else { return nil }
            host = String(parts[0])
            port = value
        }
        guard !host.isEmpty else { return nil }
        if let kind = classify(host) { return SuperDropTypedAddress(host: host, port: port, kind: kind) }
        return nil
    }

    private static func parsePort(_ text: String) -> Int? {
        guard !text.isEmpty, text.utf8.count <= 5, text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let value = Int(text), (1...65535).contains(value) else { return nil }
        return value
    }

    private static func isIPv6(_ text: String) -> Bool {
        var address = text
        if let percent = text.firstIndex(of: "%") {
            let zone = text[text.index(after: percent)...]
            guard !zone.isEmpty, zone.utf8.count <= 32, zone.utf8.allSatisfy({ isZoneByte($0) }) else { return false }
            address = String(text[..<percent])
        }
        guard !address.isEmpty else { return false }
        var out = in6_addr()
        return inet_pton(AF_INET6, address, &out) == 1
    }

    private static func isZoneByte(_ b: UInt8) -> Bool {
        (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x2E || b == 0x5F || b == 0x2D
    }

    private static func classify(_ host: String) -> Kind? {
        if host.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2E }) {
            // digits and dots only: it is an IPv4 address or nothing (a name never looks like one)
            var out = in_addr()
            return inet_pton(AF_INET, host, &out) == 1 ? .ipv4 : nil
        }
        guard isHostName(host) else { return nil }
        return .name
    }

    /// ASCII letters, digits, `-` and `.`; labels of 1…63 bytes that neither start nor end with `-`; at most 253 bytes; no leading or trailing dot.
    static func isHostName(_ host: String) -> Bool {
        guard host.utf8.count <= maxNameBytes else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard !labels.isEmpty else { return false }
        for label in labels {
            guard (1...63).contains(label.utf8.count), !label.hasPrefix("-"), !label.hasSuffix("-") else { return false }
            guard label.utf8.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x2D }) else { return false }
        }
        return true
    }
}

/// The words for what can go wrong when an address is typed (rule book §19.4).
public enum SuperDropConnectText {
    public static let notAnAddress = String(localized: "That isn’t an address.")
    public static func nothingAnswered(_ address: String) -> String { String(localized: "Nothing answered at \(address).") }
    public static func notSuperDrop(_ address: String) -> String { String(localized: "\(address) answered, but it isn’t Super Drop.") }
    public static func tlsFailed(_ address: String) -> String { String(localized: "The secure connection to \(address) failed.") }
    public static func notTaken(_ address: String) -> String { String(localized: "The computer at \(address) didn’t take the connection.") }
    public static func incompatible(_ address: String) -> String { String(localized: "The computer at \(address) uses a version of Super Drop that this one can’t talk to.") }
    public static func notNeeded(_ name: String) -> String { String(localized: "\(name) is already on the map.") }
    public static let addedByAddress = String(localized: "Added by address")
}

/// NB12 (rule book §19.4): which of this Mac's own addresses are shown as "Address:" in its block. Pure; the app reads the interfaces and hands them over.
/// Only addresses another computer on the network can use: never loopback (127.x), never link-local (169.254.x, a cable with no router), never a tunnel or a bridge
/// (only `en…` interfaces: Wi-Fi, Ethernet, adapters), never an address that is not IPv4 text. Ordered by interface name, every one listed once.
public enum SuperDropLocalAddresses {
    public static func choose(from interfaces: [(name: String, address: String)]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in interfaces.sorted(by: { ($0.name, $0.address) < ($1.name, $1.address) }) {
            guard item.name.hasPrefix("en"), SuperDropTypedAddress.parse(item.address)?.kind == .ipv4 else { continue }
            let octets = item.address.split(separator: ".").compactMap { Int($0) }
            guard octets.count == 4, octets[0] != 127, octets[0] != 0, octets[0] < 224, !(octets[0] == 169 && octets[1] == 254) else { continue }
            if seen.insert(item.address).inserted { result.append(item.address) }
        }
        return result
    }

    /// The text of the "Address:" line: each address with `:port` only when the port is not the default, several joined by ", ".
    public static func text(addresses: [String], port: Int) -> String? {
        let lines = addresses.map { SuperDropTypedAddress(host: $0, port: port, kind: .ipv4).text }
        return lines.isEmpty ? nil : lines.joined(separator: ", ")
    }
}
