import Foundation

/// What an `offer` says about the file (NB2, rule book §9.3). Fields NB4 (several files, folders) and NB6 (resume) will use are NOT here: they
/// are reserved names that a reader ignores (§9.5).
public struct SuperDropOffer: Equatable, Sendable {
    /// The transfer's id: 32 lowercase hex digits, chosen by the sender, random.
    public var id: String
    /// The file's name as the sender calls it (not yet safe to write: `SuperDropReceiveName.safe`).
    public var name: String
    public var size: Int64
    /// SHA-256 of the whole file, 64 lowercase hex digits.
    public var sha256: String
    /// A type identifier (a UTI such as `com.adobe.pdf`, or a file extension) for the card's picture and words; may be empty.
    public var kind: String

    public init(id: String, name: String, size: Int64, sha256: String, kind: String = "") {
        self.id = id
        self.name = name
        self.size = size
        self.sha256 = sha256
        self.kind = kind
    }

    public static let maxNameBytes = 1024
    public static let maxKindBytes = 255
    /// JSON numbers are doubles on some platforms: a size is exact up to 2^53 − 1.
    public static let maxSize: Int64 = 9_007_199_254_740_991

    /// A fresh transfer id.
    public static func makeID() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        return SuperDropHex.encode(bytes)
    }
}

/// Why the receiver said no (the `reason` of a `decline`; absent = the person pressed Decline).
public enum SuperDropDeclineReason: String, Equatable, Sendable {
    /// Not enough room on the receiving computer.
    case space
    /// The receiving computer is busy with another question (one at a time per sender) or has too many connections.
    case busy
}

/// One message of a Super Drop connection: the JSON object of a control frame. `t` names the message; unknown fields are ignored.
public enum SuperDropMessage: Equatable, Sendable {
    case hello(versions: [Int], name: String, os: String)
    case offer(SuperDropOffer)
    case accept(id: String)
    case decline(id: String, reason: SuperDropDeclineReason?)
    /// Either side stops the transfer (NB4 gives it more words).
    case cancel(id: String)
    /// The sender has sent every piece.
    case done(id: String)
    /// The receiver has the whole file, checked and in place.
    case saved(id: String)
    /// A failure. `code`: `version` · `checksum` · `size` · `protocol` · `busy` · `space` · `disk` · `internal`; the connection is closed after it.
    case error(code: String, id: String?)
}

/// Why a control frame is not a message the reader understands: the connection is closed with no answer (§9.2).
public enum SuperDropMessageError: Error, Equatable, Sendable {
    case notJSON
    case missing(String)
    case invalid(String)
    case unknownType(String)
}

public enum SuperDropMessages {
    // MARK: reading

    public static func decode(_ json: Data) -> Result<SuperDropMessage, SuperDropMessageError> {
        guard json.count <= SuperDropFrame.maxControlBytes,
            let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any]
        else { return .failure(.notJSON) }
        // readers disagree about a member that appears twice (first wins, last wins): so it is refused (rule book §9.1)
        if SuperDropJSON.hasDuplicateMember(json) { return .failure(.invalid("duplicate member")) }
        guard let type = object["t"] as? String else { return .failure(.missing("t")) }

        func string(_ key: String, maxBytes: Int = 4096) -> Result<String, SuperDropMessageError> {
            guard let value = object[key] else { return .failure(.missing(key)) }
            guard let text = value as? String, !(value is NSNumber), text.utf8.count <= maxBytes else { return .failure(.invalid(key)) }
            return .success(text)
        }
        func transferID() -> Result<String, SuperDropMessageError> {
            switch string("id", maxBytes: 64) {
            case .success(let id): return SuperDropHex.isLower(id, length: 32) ? .success(id) : .failure(.invalid("id"))
            case .failure(let error): return .failure(error)
            }
        }

        switch type {
        case "hello":
            guard let raw = object["v"] else { return .failure(.missing("v")) }
            guard let list = raw as? [Any], !list.isEmpty, list.count <= 16 else { return .failure(.invalid("v")) }
            var versions: [Int] = []
            for item in list {
                guard let number = SuperDropJSON.integer(item), (1...65535).contains(number) else { return .failure(.invalid("v")) }
                versions.append(Int(number))
            }
            // the name and the system are the computer's own words (§2.2): cleaned and cut like the hello of the announcement
            let name = (object["name"] as? String).flatMap { SuperDropName.fromWire(Data($0.utf8)) } ?? ""
            let os = ((object["os"] as? String) ?? "").utf8.count <= 16 ? asciiLowercased((object["os"] as? String) ?? "") : ""
            return .success(.hello(versions: versions, name: name, os: os))
        case "offer":
            guard case .success(let id) = transferID() else { return .failure(failure(transferID())) }
            switch string("name", maxBytes: SuperDropOffer.maxNameBytes) {
            case .failure(let error): return .failure(error)
            case .success(let name):
                guard !name.isEmpty else { return .failure(.invalid("name")) }
                guard let rawSize = object["size"] else { return .failure(.missing("size")) }
                guard let size = SuperDropJSON.integer(rawSize), (0...SuperDropOffer.maxSize).contains(size) else { return .failure(.invalid("size")) }
                guard let hash = object["sha256"] else { return .failure(.missing("sha256")) }
                guard let digest = hash as? String, !(hash is NSNumber), SuperDropHex.isLower(digest, length: 64) else { return .failure(.invalid("sha256")) }
                var kind = ""
                if let rawKind = object["kind"] {
                    guard let text = rawKind as? String, !(rawKind is NSNumber), text.utf8.count <= SuperDropOffer.maxKindBytes else { return .failure(.invalid("kind")) }
                    kind = text
                }
                return .success(.offer(SuperDropOffer(id: id, name: name, size: size, sha256: digest, kind: kind)))
            }
        case "accept", "cancel", "done", "saved":
            switch transferID() {
            case .failure(let error): return .failure(error)
            case .success(let id):
                switch type {
                case "accept": return .success(.accept(id: id))
                case "cancel": return .success(.cancel(id: id))
                case "done": return .success(.done(id: id))
                default: return .success(.saved(id: id))
                }
            }
        case "decline":
            switch transferID() {
            case .failure(let error): return .failure(error)
            case .success(let id):
                // an unknown reason is read as no reason: a later app may have more of them
                let reason = (object["reason"] as? String).flatMap { SuperDropDeclineReason(rawValue: $0) }
                return .success(.decline(id: id, reason: reason))
            }
        case "error":
            switch string("code", maxBytes: 32) {
            case .failure(let error): return .failure(error)
            case .success(let code):
                let id = (object["id"] as? String).flatMap { SuperDropHex.isLower($0, length: 32) ? $0 : nil }
                return .success(.error(code: code, id: id))
            }
        default:
            return .failure(.unknownType(String(type.prefix(32))))
        }
    }

    private static func failure<T>(_ result: Result<T, SuperDropMessageError>) -> SuperDropMessageError {
        if case .failure(let error) = result { return error }
        return .notJSON
    }

    // MARK: writing

    /// The JSON text of a message, keys in the order the rule book shows them (a reader must not depend on it; the sample file does).
    public static func encode(_ message: SuperDropMessage) -> Data {
        var fields: [(String, String)] = []
        func text(_ value: String) -> String { SuperDropJSON.quote(value) }
        switch message {
        case .hello(let versions, let name, let os):
            fields = [("t", text("hello")), ("v", "[" + versions.map(String.init).joined(separator: ",") + "]"), ("name", text(name)), ("os", text(os))]
        case .offer(let offer):
            fields = [
                ("t", text("offer")), ("id", text(offer.id)), ("name", text(offer.name)), ("size", String(offer.size)),
                ("sha256", text(offer.sha256)),
            ]
            if !offer.kind.isEmpty { fields.append(("kind", text(offer.kind))) }
        case .accept(let id): fields = [("t", text("accept")), ("id", text(id))]
        case .decline(let id, let reason):
            fields = [("t", text("decline")), ("id", text(id))]
            if let reason { fields.append(("reason", text(reason.rawValue))) }
        case .cancel(let id): fields = [("t", text("cancel")), ("id", text(id))]
        case .done(let id): fields = [("t", text("done")), ("id", text(id))]
        case .saved(let id): fields = [("t", text("saved")), ("id", text(id))]
        case .error(let code, let id):
            fields = [("t", text("error")), ("code", text(code))]
            if let id { fields.append(("id", text(id))) }
        }
        return Data(("{" + fields.map { "\(SuperDropJSON.quote($0.0)):\($0.1)" }.joined(separator: ",") + "}").utf8)
    }

    public static func frame(_ message: SuperDropMessage) -> Data { SuperDropFrame.control(encode(message)).encoded() }
}

public enum SuperDropJSON {
    /// Does the object (already known to be valid JSON) have the same member name twice at its top level? Names are compared after
    /// their escapes are read (`"\u0074"` is `t`). Only the top level matters: nothing nested is read by name.
    public static func hasDuplicateMember(_ json: Data) -> Bool {
        let bytes = [UInt8](json)
        var seen = Set<String>()
        var depth = 0
        var i = 0
        while i < bytes.count {
            let byte = bytes[i]
            switch byte {
            case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"): depth -= 1
            case UInt8(ascii: "\""):
                var j = i + 1
                while j < bytes.count, bytes[j] != UInt8(ascii: "\"") { j += bytes[j] == UInt8(ascii: "\\") ? 2 : 1 }
                guard j < bytes.count else { return false }
                if depth == 1 {
                    var k = j + 1
                    while k < bytes.count, [0x20, 0x09, 0x0A, 0x0D].contains(bytes[k]) { k += 1 }
                    if k < bytes.count, bytes[k] == UInt8(ascii: ":") {
                        let literal = Data(bytes[i...j])
                        guard let wrapped = try? JSONSerialization.jsonObject(with: Data("[".utf8) + literal + Data("]".utf8)) as? [String],
                            let name = wrapped.first
                        else { return false }
                        if !seen.insert(name).inserted { return true }
                    }
                }
                i = j
            default: break
            }
            i += 1
        }
        return false
    }

    /// A JSON string literal: `"` and `\` and the control characters escaped, everything else as UTF-8.
    public static func quote(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if scalar.value < 0x20 { out += String(format: "\\u%04x", scalar.value) } else { out.unicodeScalars.append(scalar) }
            }
        }
        return out + "\""
    }

    /// A JSON number that is a whole number, as an `Int64` (not a boolean, not 1.5; 3.0 is read as 3 as every JSON reader does).
    static func integer(_ value: Any) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double == double.rounded(), abs(double) <= 9_007_199_254_740_992 else { return nil }
        return number.int64Value
    }
}

public enum SuperDropHex {
    public static func encode(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }

    public static func decode(_ text: String) -> [UInt8]? {
        guard text.utf8.count % 2 == 0 else { return nil }
        var out: [UInt8] = []
        var iterator = text.utf8.makeIterator()
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 0x30...0x39: c - 0x30
            case 0x61...0x66: c - 0x61 + 10
            case 0x41...0x46: c - 0x41 + 10
            default: nil
            }
        }
        while let high = iterator.next(), let low = iterator.next() {
            guard let h = nibble(high), let l = nibble(low) else { return nil }
            out.append(h << 4 | l)
        }
        return out
    }

    /// Exactly `length` digits of `0-9a-f` (lower case only: every app writes and compares the same text).
    public static func isLower(_ text: String, length: Int) -> Bool {
        text.utf8.count == length && text.utf8.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) }
    }
}
