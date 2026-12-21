import Foundation

// NB14 (rule book §21.4–§21.6): what travels inside the sealed frames, the shape of a name and a password, and what each kind of network allows.

/// A Wi-Fi password as the program holds it: bytes, never a `String` it keeps, never printed. **Nothing prints, logs, reflects or encodes it**:
/// `description`, `debugDescription` and the mirror say only that there is one (§21.7). `wipe()` overwrites the bytes.
public final class SuperDropWifiSecret: @unchecked Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let lock = NSLock()
    private var storage: [UInt8]

    public init(bytes: [UInt8]) { storage = bytes }
    public convenience init(_ text: String) { self.init(bytes: Array(text.utf8)) }
    deinit { wipe() }

    public static func == (a: SuperDropWifiSecret, b: SuperDropWifiSecret) -> Bool { a === b }

    /// Whether anything is held (not how much).
    public var isEmpty: Bool { lock.withLock { storage.isEmpty } }

    /// The bytes, for the one place that needs them (writing the message, the join call). Do not keep the array.
    public func withBytes<R>(_ body: ([UInt8]) throws -> R) rethrows -> R {
        let copy = lock.withLock { storage }
        return try body(copy)
    }

    /// The password as text for an API that only takes text (CoreWLAN). Do not keep the string.
    public func withText<R>(_ body: (String) throws -> R) rethrows -> R {
        try withBytes { try body(String(decoding: $0, as: UTF8.self)) }
    }

    /// Overwrites and forgets the password.
    public func wipe() {
        lock.withLock {
            storage.withUnsafeMutableBytes { raw in
                if let base = raw.baseAddress { memset(base, 0, raw.count) }
            }
            storage.removeAll(keepingCapacity: false)
        }
    }

    public var description: String { "<Wi-Fi password>" }
    public var debugDescription: String { "<Wi-Fi password>" }
    public var customMirror: Mirror { Mirror(self, children: [], displayStyle: .class) }
}

/// What kind of network a computer is on, as far as sharing goes (§21.5).
public enum SuperDropWifiKind: String, Sendable, Equatable, CaseIterable {
    case open
    /// WPA / WPA2 / WPA3 personal (and a transition mode): one password for everybody.
    case personal
    /// 802.1X / a personal login: it cannot be shared.
    case enterprise
    /// WEP, dynamic WEP: refused, they are not safe and not offered.
    case unsupported
    /// Something this program does not know: the person says which of Open / Personal it is.
    case unknown

    /// From CoreWLAN's `CWSecurity` raw value (`CoreWLANTypes.h`, measured on the macOS 27 SDK).
    public static func classify(cwSecurity raw: Int) -> SuperDropWifiKind {
        switch raw {
        case 0, 14, 15: .open  // none, OWE, OWE transition
        case 2, 3, 4, 5, 11, 13: .personal  // WPA personal (+ mixed), WPA2 personal, personal, WPA3 personal, WPA3 transition
        case 7, 8, 9, 10, 12: .enterprise
        case 1, 6: .unsupported  // WEP, dynamic WEP
        default: .unknown
        }
    }
}

/// What a share is allowed to carry over the wire: only these two (§21.5).
public enum SuperDropWifiSecurity: String, Sendable, Equatable {
    case open
    case personal

    var wireByte: UInt8 { self == .open ? 0 : 1 }
    init?(wireByte: UInt8) {
        switch wireByte {
        case 0: self = .open
        case 1: self = .personal
        default: return nil
        }
    }
}

/// What is offered before any password travels: the name, the kind, and whether a login page follows.
public struct SuperDropWifiOffer: Equatable, Sendable {
    public var ssid: String
    public var security: SuperDropWifiSecurity
    /// A hotel's login page: told to the person who joined, after joining.
    public var portal: Bool

    public init(ssid: String, security: SuperDropWifiSecurity, portal: Bool = false) {
        self.ssid = ssid
        self.security = security
        self.portal = portal
    }
}

/// The one message that holds the password (§21.5): the offer's facts and the secret. Equatable by what was offered and the secret's identity.
public struct SuperDropWifiPayload: Equatable, Sendable {
    public var offer: SuperDropWifiOffer
    public let secret: SuperDropWifiSecret

    public init(offer: SuperDropWifiOffer, secret: SuperDropWifiSecret) {
        self.offer = offer
        self.secret = secret
    }
}

/// Why a join did not work, said by the joiner after the password arrived (§21.6).
public enum SuperDropWifiJoinFailure: String, Sendable, Equatable, CaseIterable {
    case wrongPassword
    case notFound
    case outOfRange
    case failed
    /// The person or the system said no (Location, an admin prompt).
    case refused
}

public enum SuperDropSharePlain: Equatable, Sendable {
    case offer(SuperDropWifiOffer)
    case pair(SuperDropMessage)
    case ack
    case joined(SuperDropWifiJoinFailure?)
    case secret(SuperDropWifiPayload)
}

public enum SuperDropShareMessages {
    public static let version = 1
    public static let secretTag: UInt8 = 0x01

    private static func quoted(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [text], options: [.withoutEscapingSlashes]), var s = String(data: data, encoding: .utf8)
        else { return "\"\"" }
        s.removeFirst()
        s.removeLast()
        return s
    }

    /// The bytes to seal. A secret is the binary form of §21.5 — its bytes are the caller's to wipe once sealed.
    public static func encode(_ message: SuperDropSharePlain) -> [UInt8] {
        switch message {
        case .offer(let offer):
            var text = "{\"t\":\"wifioffer\",\"v\":\(version),\"ssid\":\(quoted(offer.ssid)),\"sec\":\"\(offer.security.rawValue)\""
            if offer.portal { text += ",\"portal\":true" }
            return Array((text + "}").utf8)
        case .pair(let pair):
            return Array(SuperDropMessages.encode(pair))
        case .ack:
            return Array("{\"t\":\"wifiack\"}".utf8)
        case .joined(let failure):
            if let failure { return Array("{\"t\":\"wifijoined\",\"ok\":false,\"why\":\"\(failure.rawValue)\"}".utf8) }
            return Array("{\"t\":\"wifijoined\",\"ok\":true}".utf8)
        case .secret(let payload):
            let ssid = Array(payload.offer.ssid.utf8)
            return payload.secret.withBytes { password in
                [secretTag, payload.offer.security.wireByte, payload.offer.portal ? 1 : 0, UInt8(truncatingIfNeeded: ssid.count)] + ssid
                    + [UInt8(password.count >> 8 & 0xff), UInt8(password.count & 0xff)] + password
            }
        }
    }

    public static func decode(_ bytes: [UInt8]) -> Result<SuperDropSharePlain, SuperDropShareError> {
        guard let first = bytes.first else { return .failure(.badMessage) }
        if first == secretTag { return decodeSecret(bytes) }
        guard first == UInt8(ascii: "{"), let object = (try? JSONSerialization.jsonObject(with: Data(bytes))) as? [String: Any],
            let type = object["t"] as? String
        else { return .failure(.badMessage) }
        switch type {
        case "wifioffer":
            guard let v = object["v"] as? Int, v == version, let ssid = object["ssid"] as? String, let sec = object["sec"] as? String,
                let security = SuperDropWifiSecurity(rawValue: sec)
            else { return .failure(.badMessage) }
            let portal = object["portal"] as? Bool ?? false
            return .success(.offer(SuperDropWifiOffer(ssid: ssid, security: security, portal: portal)))
        case "wifiack":
            return .success(.ack)
        case "wifijoined":
            guard let ok = object["ok"] as? Bool else { return .failure(.badMessage) }
            if ok { return .success(.joined(nil)) }
            let why = (object["why"] as? String).flatMap(SuperDropWifiJoinFailure.init(rawValue:)) ?? .failed
            return .success(.joined(why))
        case "pair", "pairnonce", "pairopen", "pairmatch":
            switch SuperDropMessages.decode(Data(bytes)) {
            case .success(let message): return .success(.pair(message))
            case .failure: return .failure(.badMessage)
            }
        default:
            return .failure(.badMessage)
        }
    }

    private static func decodeSecret(_ bytes: [UInt8]) -> Result<SuperDropSharePlain, SuperDropShareError> {
        guard bytes.count >= 6, let security = SuperDropWifiSecurity(wireByte: bytes[1]), bytes[2] & 0xfe == 0 else { return .failure(.badMessage) }
        let ssidLength = Int(bytes[3])
        guard bytes.count >= 4 + ssidLength + 2 else { return .failure(.badMessage) }
        let ssidBytes = Array(bytes[4..<(4 + ssidLength)])
        guard let ssid = String(validating: ssidBytes, as: UTF8.self) else { return .failure(.badMessage) }
        let passwordLength = Int(bytes[4 + ssidLength]) << 8 | Int(bytes[5 + ssidLength])
        guard bytes.count == 6 + ssidLength + passwordLength else { return .failure(.badMessage) }
        let secret = SuperDropWifiSecret(bytes: Array(bytes[(6 + ssidLength)...]))
        return .success(.secret(SuperDropWifiPayload(offer: SuperDropWifiOffer(ssid: ssid, security: security, portal: bytes[2] & 1 == 1), secret: secret)))
    }
}

/// The shape of a name and a password (§21.5). These say what is wrong, never what the password was.
public enum SuperDropShareRules {
    public enum SSIDProblem: Equatable, Sendable { case empty, tooLong, badCharacters }
    public enum PasswordProblem: Equatable, Sendable { case empty, tooShort, tooLong, badCharacters }

    /// A network name: 1…32 bytes of UTF-8, no NUL or control character.
    public static func ssidProblem(_ ssid: String) -> SSIDProblem? {
        let count = ssid.utf8.count
        if count == 0 { return .empty }
        if count > 32 { return .tooLong }
        if ssid.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) { return .badCharacters }
        return nil
    }

    /// WPA / WPA2 / WPA3 personal: a passphrase of 8…63 bytes of UTF-8 with no control character, or exactly 64 hexadecimal digits (a raw key).
    public static func passwordProblem(_ bytes: [UInt8]) -> PasswordProblem? {
        if bytes.isEmpty { return .empty }
        if bytes.contains(where: { $0 < 0x20 || $0 == 0x7f }) { return .badCharacters }
        if bytes.count == 64 && bytes.allSatisfy({ ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) || ($0 >= 0x41 && $0 <= 0x46) }) { return nil }
        if bytes.count < 8 { return .tooShort }
        if bytes.count > 63 { return .tooLong }
        guard String(validating: bytes, as: UTF8.self) != nil else { return .badCharacters }
        return nil
    }

    public static func passwordProblem(_ text: String) -> PasswordProblem? { passwordProblem(Array(text.utf8)) }

    /// What a kind of network allows the sheet to do.
    public enum Plan: Equatable, Sendable {
        /// Ask for the password (personal), or for nothing (open).
        case share(SuperDropWifiSecurity)
        /// Say why, ask nothing.
        case refuse(SuperDropWifiKind)
        /// The kind could not be told: the person chooses Personal or Open.
        case choose
    }

    public static func plan(for kind: SuperDropWifiKind) -> Plan {
        switch kind {
        case .open: .share(.open)
        case .personal: .share(.personal)
        case .enterprise, .unsupported: .refuse(kind)
        case .unknown: .choose
        }
    }
}

/// The words of Wi-Fi sharing, in one place for the app, the notification and the tests (§21). Names come in already cleaned.
public enum SuperDropShareText {
    public static let notSent = String(localized: "The password was not sent.")
    public static let locationSentence = String(localized: "To fill in your Wi-Fi name, macOS asks for Location access.")
    /// The joiner's reason, shown before macOS's Location question (§21.8): this Mac looks for the network by its name.
    public static let joinerLocationSentence = String(localized: "To look for this Wi-Fi by its name, macOS asks for Location access.")
    /// After a join that failed while Location is off: said in plain words, with where to change it.
    public static let joinerLocationRefused = String(localized: "Location access is off for Super Explorer, so macOS may not let it look for Wi-Fi networks. You can turn it on in System Settings ▸ Privacy & Security ▸ Location Services, then ask to share again.")
    public static let enterprise = String(localized: "This Wi-Fi uses a personal login, so it can’t be shared.")
    public static let unsupported = String(localized: "This Wi-Fi uses an old kind of security (WEP) that isn’t safe to share.")
    public static let openNote = String(localized: "This Wi-Fi has no password. Only its name is shared.")
    public static let portalAfterJoin = String(localized: "Finish the hotel’s login page in your browser.")

    public static func keepWarning(computer: String) -> String {
        String(localized: "\(computer) will keep this password until you change it. For visitors, share a guest Wi-Fi.")
    }

    public static func joinTitle(computer: String, ssid: String) -> String {
        String(localized: "\(computer) wants to share the Wi-Fi “\(ssid)”")
    }

    public static func codeLine(code: String) -> String { String(localized: "Code \(code)") }
    public static func askThem(code: String, computer: String) -> String {
        String(localized: "Code \(code) — check that \(computer) shows the same")
    }

    public static func waitingForThem(computer: String) -> String { String(localized: "Waiting for \(computer) to confirm…") }
    public static func sharedLine(ssid: String, computer: String) -> String { String(localized: "Shared the Wi-Fi “\(ssid)” with \(computer).") }
    public static func joinedLine(ssid: String) -> String { String(localized: "Joined “\(ssid)”.") }

    public static func ssidProblem(_ problem: SuperDropShareRules.SSIDProblem) -> String {
        switch problem {
        case .empty: String(localized: "Type the name of the Wi-Fi.")
        case .tooLong: String(localized: "A Wi-Fi name can be at most 32 bytes long.")
        case .badCharacters: String(localized: "A Wi-Fi name can’t hold control characters.")
        }
    }

    public static func passwordProblem(_ problem: SuperDropShareRules.PasswordProblem) -> String {
        switch problem {
        case .empty: String(localized: "Type the Wi-Fi password.")
        case .tooShort: String(localized: "A Wi-Fi password has at least 8 characters.")
        case .tooLong: String(localized: "A Wi-Fi password has at most 63 characters (or exactly 64 hexadecimal digits).")
        case .badCharacters: String(localized: "A Wi-Fi password can’t hold control characters.")
        }
    }

    /// What the joiner reads when the password arrived and joining did not work.
    public static func joinFailure(_ failure: SuperDropWifiJoinFailure, ssid: String) -> String {
        switch failure {
        case .wrongPassword: String(localized: "The password for “\(ssid)” was not accepted. Ask for the right password and share again.")
        case .notFound: String(localized: "“\(ssid)” was not found. It may be hidden or out of range.")
        case .outOfRange: String(localized: "“\(ssid)” is too far away to join.")
        case .failed: String(localized: "This Mac couldn’t join “\(ssid)”.")
        case .refused: String(localized: "macOS didn’t allow Super Explorer to join “\(ssid)”.")
        }
    }

    /// What the sharer reads when the other side reported a failed join.
    public static func sharerJoinFailure(_ failure: SuperDropWifiJoinFailure, ssid: String, computer: String) -> String {
        String(localized: "\(computer) couldn’t join “\(ssid)”.") + " " + joinFailure(failure, ssid: ssid)
    }
}
