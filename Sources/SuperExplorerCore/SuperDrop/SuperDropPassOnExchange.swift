import CryptoKit
import Foundation

// NB16 (rule book §23.8): the small rules of asking through others that both apps share and a test can pin without a window.

extension SuperDropPassOnAddress {
    /// An IPv4 address as the person reads it ("192.168.1.7"); IPv6 is written in colon-separated groups. Nothing is resolved.
    public var hostText: String {
        if bytes.count == 4 { return bytes.map { String($0) }.joined(separator: ".") }
        var groups: [String] = []
        for i in stride(from: 0, to: 16, by: 2) { groups.append(String(format: "%x", Int(bytes[i]) << 8 | Int(bytes[i + 1]))) }
        return groups.joined(separator: ":")
    }

    /// Parse a dotted IPv4 address; anything else is `nil` (an IPv6 address is only ever carried, never typed here).
    public init?(ipv4 text: String) {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var out: [UInt8] = []
        for part in parts {
            guard let value = UInt8(part), String(value) == part else { return nil }
            out.append(value)
        }
        self.init(bytes: out)
    }
}

extension SuperDropPassOnTickets {
    /// What a ticket is bound to: the number of items and the total bytes the question named (the TLS offer says the same two numbers, so a ticket opens that offer and no other).
    public static func digest(items: UInt32, bytes: UInt64) -> [UInt8] {
        var data = Data("superdrop-ticket-1".utf8)
        withUnsafeBytes(of: items.bigEndian) { data.append(contentsOf: $0) }
        withUnsafeBytes(of: bytes.bigEndian) { data.append(contentsOf: $0) }
        return Array(SHA256.hash(data: data))
    }
}

/// The sentences the two sides read when there is no network between them (§23.8). Words only; nothing here decides.
public enum SuperDropPassOnText {
    public static func senderNoNetwork(this: String, other: String) -> String { "There’s no network between this \(this) and \(other), so nothing was sent." }
    public static func receiverNoNetwork(this: String, other: String) -> String { "There’s no network between this \(this) and \(other), so nothing was sent." }
    public static func cannotReach(_ name: String) -> String { "“\(name)” can’t be reached right now." }

    /// The map's line under a far computer: the relay's name when it is trusted or visible, else "another computer" (`relay` empty). Never a name this Mac does not know.
    public static func reachedThrough(_ relay: String) -> String {
        relay.isEmpty ? "Reached through another computer" : "Reached through \(relay)"
    }
}

/// §23.5: what a computer does with a passed-on question it has opened. **The same admitter as a direct question** (§14.7, §14.8, §16.4) decides before any card, notification, badge or
/// sound exists: a blocked computer, a stranger over the limit and anybody at all while this Mac is Nobody here are refused without a word. Pure, so a test can drive the real admitter.
public enum SuperDropPassOnReceiving {
    public enum Verdict: Equatable, Sendable {
        /// The inner message is not a question, or its key is not the key the envelope was signed with.
        case malformed
        case refusedBlocked
        case refusedLimited(waitSeconds: Int)
        /// Show it (a card, as for a direct question).
        case show(SuperDropPassOnQuestion)
    }

    public static func judge(_ opened: SuperDropPassOnMessage.Opened, admitter: SuperDropAdmitter) -> Verdict {
        guard let question = SuperDropPassOnQuestion.parse(unsigned: opened.unsigned), question.identityKey == opened.senderKey else { return .malformed }
        switch admitter.admit(opened.sender) {
        case .blocked: return .refusedBlocked
        case .limited(let wait): return .refusedLimited(waitSeconds: wait)
        case .show: return .show(question)
        }
    }
}
