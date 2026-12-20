import Foundation

/// The system a Super Drop computer runs (the hello's `os`).
public enum SuperDropOS: Equatable, Hashable, Sendable {
    case mac
    case windows
    /// A token this version does not know (a later app on Linux, say): the computer is shown as "Computer", never rejected.
    case other(String)

    public init(token: String) {
        switch token {
        case "mac": self = .mac
        case "win": self = .windows
        default: self = .other(token)
        }
    }

    public var token: String {
        switch self {
        case .mac: "mac"
        case .windows: "win"
        case .other(let token): token
        }
    }
}

/// Why a TXT record is not a Super Drop computer.
public enum SuperDropHelloRejection: Error, Equatable, Sendable {
    /// The bytes are not a TXT record (an entry runs past the end), or it is far too big.
    case malformed
    /// No `v` or `id` key: some other service, or something that only looks like ours.
    case notSuperDrop
    /// `v` is not a whole number from 1 to 65535.
    case badVersion
    /// `id` is not the canonical ID text.
    case badID
}

/// The hello a computer announces in its Bonjour TXT record (NB1, rule book §2): `v` (protocol version), `id`, `n` (name), `os` and,
/// optionally, `md` (a model hint). **It is not proof of anything**: anyone can announce any ID. The TLS handshake of NB2 proves the key.
public struct SuperDropHello: Equatable, Sendable {
    /// The protocol version this app speaks (what rule book "Super Drop protocol 1" is).
    public static var protocolVersion: Int { SuperDropVersions.newest }
    public static let maxNameBytes = 63
    public static let maxModelBytes = 31
    public static let maxRecordBytes = 1300
    public static let serviceType = "_sxnearby._tcp"
    public static let domain = "local."

    public var version: Int
    public var id: SuperDropID
    public var name: String
    public var os: SuperDropOS
    public var model: String?
    /// NB9 (rule book §16.2): who the computer shows itself to. `.trustedOnly` carries **no name** on the wire (`n` is left out) and the key `vis=trusted`.
    public var visibility: SuperDropWireVisibility
    /// NB10 (rule book §17.6): the colour the person chose for this computer's picture, one of `SuperDropIdenticon.hueNames`; `nil` = the colour of the ID (§4).
    /// Never written with `vis=trusted` (that record says nothing a stranger could use, §16.2).
    public var colour: String?
    public static let colourKey = "c"
    /// NB12 (rule book §19.4): the app's version (`av`), for the words "ANNA-MBP has Super Explorer 0.9.12…". `nil` = none said. Never written with `vis=trusted`.
    public var appVersion: String?
    /// NB12: the oldest protocol number the computer still speaks (`vmin`; 1 = not written).
    public var oldestVersion: Int
    public static let appVersionKey = "av"
    public static let oldestKey = "vmin"

    public init(
        version: Int = SuperDropHello.protocolVersion, id: SuperDropID, name: String, os: SuperDropOS, model: String? = nil,
        visibility: SuperDropWireVisibility = .everyone, colour: String? = nil, appVersion: String? = nil, oldestVersion: Int = 1
    ) {
        self.appVersion = appVersion.flatMap { SuperDropAppVersion.valid($0) }
        self.oldestVersion = SuperDropAppVersion.oldest(oldestVersion, newest: version)
        self.colour = colour.flatMap { SuperDropIdenticon.hueName(chosen: $0) }
        self.version = version
        self.id = id
        self.name = name
        self.os = os
        self.model = model
        self.visibility = visibility
    }

    // MARK: encoding

    /// The `key=value` entries in the order the rule book writes them: `v`, `id`, `n`, `os`, `md` (only when there is a model), `vis` (only when
    /// not everybody may see the name). A computer that shows itself to trusted computers only writes **no `n`** (§16.2).
    public var entries: [(key: String, value: Data)] {
        var result: [(String, Data)] = [("v", Data(String(version).utf8)), ("id", Data(id.string.utf8))]
        if visibility == .everyone { result.append(("n", Data(SuperDropName.forWire(name).utf8))) }
        result.append(("os", Data(os.token.utf8)))
        if let model = SuperDropName.model(model) { result.append(("md", Data(model.utf8))) }
        if visibility == .everyone, let appVersion { result.append((Self.appVersionKey, Data(appVersion.utf8))) }
        if oldestVersion > 1 { result.append((Self.oldestKey, Data(String(oldestVersion).utf8))) }
        if visibility == .everyone, let colour { result.append((Self.colourKey, Data(colour.utf8))) }
        if visibility == .trustedOnly { result.append((SuperDropWireVisibility.key, Data(SuperDropWireVisibility.trustedValue.utf8))) }
        return result
    }

    /// The TXT record's wire form (RFC 6763 §6): each entry is one length byte and then `key=value`.
    public func txtData() -> Data {
        var data = Data()
        for (key, value) in entries {
            let entry = Data(key.utf8) + Data("=".utf8) + value
            data.append(UInt8(entry.count))
            data.append(entry)
        }
        return data
    }

    // MARK: decoding

    /// Parse a TXT record's wire form into its entries: keys lower-cased, the **first** occurrence of a key wins (RFC 6763 §6.4), an
    /// entry without `=` is a key with no value, empty entries and entries whose key is empty or has a byte outside 0x20…0x7E (or
    /// is `=`) are skipped. `nil` when an entry's length runs past the end of the record.
    public static func parseTXT(_ data: Data) -> [String: Data]? {
        let bytes = [UInt8](data)
        var result: [String: Data] = [:]
        var at = 0
        while at < bytes.count {
            let length = Int(bytes[at])
            at += 1
            guard at + length <= bytes.count else { return nil }
            let entry = Array(bytes[at..<(at + length)])
            at += length
            guard !entry.isEmpty else { continue }
            let split = entry.firstIndex(of: 0x3D)
            let keyBytes = split.map { Array(entry[..<$0]) } ?? entry
            guard !keyBytes.isEmpty, keyBytes.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) else { continue }
            let key = asciiLowercased(String(decoding: keyBytes, as: UTF8.self))
            if result[key] == nil { result[key] = split.map { Data(entry[($0 + 1)...]) } ?? Data() }
        }
        return result
    }

    /// Read a hello from a TXT record. Unknown keys are ignored; see `SuperDropHelloRejection` for what is not a Super Drop computer.
    /// A name that is empty, not UTF-8 or only control characters does not reject the record: the computer is shown as
    /// "Computer 7K3QM2XA". A name over 63 bytes is cut at a scalar boundary. `md` that is not valid, printable text is left out.
    public static func decode(txt: Data) -> Result<SuperDropHello, SuperDropHelloRejection> {
        guard txt.count <= maxRecordBytes, let entries = parseTXT(txt) else { return .failure(.malformed) }
        guard let versionBytes = entries["v"], let idBytes = entries["id"] else { return .failure(.notSuperDrop) }
        // 1…5 ASCII digits (leading zeros allowed: "01" is 1), worth 1…65535
        guard !versionBytes.isEmpty, versionBytes.count <= 5, versionBytes.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
            let version = Int(String(decoding: versionBytes, as: UTF8.self)), (1...65535).contains(version)
        else { return .failure(.badVersion) }
        guard let idText = strictUTF8(idBytes), let id = SuperDropID.parse(idText) else { return .failure(.badID) }
        let name = entries["n"].flatMap { SuperDropName.fromWire($0) } ?? SuperDropName.fallback(for: id)
        let os = SuperDropOS(token: entries["os"].flatMap { strictUTF8($0) }.map { asciiLowercased($0) } ?? "")
        let model = entries["md"].flatMap { SuperDropName.model(strictUTF8($0)) }
        let visibility = SuperDropWireVisibility(txt: entries[SuperDropWireVisibility.key])
        // "only computers I trust" says nothing but the ID and the system (§16.2): a colour next to it is not read either (§17.6)
        let colour = visibility == .everyone ? entries[colourKey].flatMap { strictUTF8($0) }.flatMap { SuperDropIdenticon.hueName(chosen: $0) } : nil
        let appVersion = visibility == .everyone ? entries[appVersionKey].flatMap { strictUTF8($0) }.flatMap { SuperDropAppVersion.valid($0) } : nil
        let oldest = SuperDropAppVersion.oldest(entries[oldestKey].flatMap { versionNumber($0) }, newest: version)
        return .success(
            SuperDropHello(
                version: version, id: id, name: name, os: os, model: model, visibility: visibility, colour: colour, appVersion: appVersion, oldestVersion: oldest))
    }
}

/// `v` / `vmin` text: 1 to 5 ASCII digits worth 1…65535, else `nil`.
private func versionNumber(_ bytes: Data) -> Int? {
    guard !bytes.isEmpty, bytes.count <= 5, bytes.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let value = Int(String(decoding: bytes, as: UTF8.self)), (1...65535).contains(value) else { return nil }
    return value
}

/// NB9 (rule book §16.2): what the hello says about who may see the computer. Only two states exist on the wire: a computer that shows itself to nobody
/// announces nothing at all.
public enum SuperDropWireVisibility: Equatable, Sendable {
    case everyone
    /// "Only computers I trust": no name in the hello, `vis=trusted`.
    case trustedOnly

    public static let key = "vis"
    public static let trustedValue = "trusted"

    /// From the value of the `vis` key (nil = the key is not there). **Only the exact text `trusted` (ASCII, case-insensitive) restricts**; any other value is read as
    /// everyone — a later version's word for a state this one does not know shows the computer as an ordinary one (with the fallback name, since it carries no `n`).
    public init(txt value: Data?) {
        if let value, let text = strictUTF8(value), asciiLowercased(text) == Self.trustedValue { self = .trustedOnly } else { self = .everyone }
    }
}

/// Strict UTF-8 (rule book §2.3): no overlong forms, no surrogates, nothing above U+10FFFF — and a byte order mark is the character
/// U+FEFF, never swallowed (Foundation's `String(data:encoding:)` drops one, which would let `id=<BOM>…` through).
func strictUTF8(_ data: Data) -> String? { String(validating: data, as: UTF8.self) }

/// Lower case for ASCII letters only: the keys and `os` of a record are ASCII, and `lowercased()` would also fold e.g. the Kelvin sign.
func asciiLowercased(_ text: String) -> String {
    String(decoding: text.utf8.map { $0 >= 0x41 && $0 <= 0x5A ? $0 + 0x20 : $0 }, as: UTF8.self)
}

/// Names on the wire (rule book §2.2).
public enum SuperDropName {
    /// What a name of nothing is shown as on the receiving side.
    public static func fallback(for id: SuperDropID) -> String { "Computer " + id.shortString }

    /// Control characters (general category Cc) and the bidirectional overrides and isolates (U+202A…U+202E, U+2066…U+2069) are removed —
    /// a name will stand in an alert one day and must not be able to reorder the text around it — and white space (Unicode White_Space)
    /// is trimmed from both ends.
    public static func clean(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where !isDropped(scalar) { scalars.append(scalar) }
        return trim(String(scalars))
    }

    private static func isDropped(_ scalar: Unicode.Scalar) -> Bool {
        scalar.properties.generalCategory == .control || (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
    }

    private static func trim(_ text: String) -> String {
        var scalars = Array(text.unicodeScalars)
        while let first = scalars.first, first.properties.isWhitespace { scalars.removeFirst() }
        while let last = scalars.last, last.properties.isWhitespace { scalars.removeLast() }
        var view = String.UnicodeScalarView()
        view.append(contentsOf: scalars)
        return String(view)
    }

    /// What a computer announces as `n`: cleaned, cut to 63 UTF-8 bytes at a scalar boundary, trailing white space trimmed again; "Computer" when nothing is left.
    public static func forWire(_ name: String) -> String {
        let cleaned = clean(name)
        var scalars = String.UnicodeScalarView()
        var bytes = 0
        for scalar in cleaned.unicodeScalars {
            let size = String(scalar).utf8.count
            if bytes + size > SuperDropHello.maxNameBytes { break }
            scalars.append(scalar)
            bytes += size
        }
        let result = trim(String(scalars))
        return result.isEmpty ? "Computer" : result
    }

    /// What a receiver shows for the bytes of `n`: not UTF-8 → `nil` (the caller uses the fallback), else cleaned and cut like a sender would.
    /// An empty result is `nil` as well.
    public static func fromWire(_ data: Data) -> String? {
        guard let text = strictUTF8(data) else { return nil }
        return forWireOrNil(text)
    }

    private static func forWireOrNil(_ text: String) -> String? {
        let cleaned = clean(text)
        return cleaned.isEmpty ? nil : forWire(cleaned)
    }

    /// `md`: printable ASCII only (0x20…0x7E), spaces (0x20) trimmed from both ends, at most 31 bytes after that; empty, a tab or any
    /// other byte is no model.
    public static func model(_ text: String?) -> String? {
        guard let text else { return nil }
        var bytes = Array(text.utf8)
        while bytes.first == 0x20 { bytes.removeFirst() }
        while bytes.last == 0x20 { bytes.removeLast() }
        let trimmed = String(decoding: bytes, as: UTF8.self)
        guard !trimmed.isEmpty, trimmed.utf8.count <= SuperDropHello.maxModelBytes, trimmed.utf8.allSatisfy({ $0 >= 0x20 && $0 <= 0x7E }) else { return nil }
        return trimmed
    }
}

/// How a computer is drawn: a laptop or a desktop. From `os` and the model hint `md` — "MacBook…", "Laptop" → a laptop.
public enum SuperDropDeviceKind: Equatable, Sendable {
    case laptop
    case desktop

    public init(model: String?) {
        let lower = model?.lowercased() ?? ""
        self = lower.hasPrefix("macbook") || lower.hasPrefix("laptop") || lower.hasPrefix("notebook") ? .laptop : .desktop
    }
}
