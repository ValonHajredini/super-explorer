import CryptoKit
import Foundation

// NB16 (rule book §23): a question and its answer, passed on from computer to computer over short Bluetooth connections, each sealed so that
// only the one computer it is meant for can read it. Pure and Foundation + CryptoKit only. A radio carries the bytes; everything about them is decided here.

/// Why an envelope was refused. **No case carries text from the envelope**: these are counted, logged and shown in test state.
public enum SuperDropPassOnError: Error, Equatable, Sendable {
    case badVersion
    case badType
    case tooLarge
    case malformed
    case badKey
    case badSignature
    case decryptFailed
    case notForMe
    case expired
    case fromTheFuture
    case replay
    case wrongSender
}

/// The numbers of §23 in one place; `passon.json` pins them.
public enum SuperDropPassOn {
    public static let version: UInt8 = 1
    public static let typeQuestion: UInt8 = 1
    public static let typeAnswer: UInt8 = 2
    /// An envelope never holds more than this many bytes (outer header and sealed part).
    public static let maxEnvelopeBytes = 2048
    /// The outer header: version, type, number (16), hops, expiry (4), recipient token (12), sealed length (2).
    public static let headerBytes = 37
    public static let numberBytes = 16
    public static let tokenBytes = SuperDropSignal.advertisedTokenBytes
    /// The sealed part: an ephemeral key (65), the ciphertext, the tag (16).
    public static let sealOverhead = 65 + 16
    /// The most the inner message may hold: 2048 − 37 − 81.
    public static let maxInnerBytes = maxEnvelopeBytes - headerBytes - sealOverhead
    /// §23.3: a message is passed on at most 3 times (transmissions, the sender's own included): the number in the clear says how many remain.
    public static let maxSteps = 3
    public static let initialHops = UInt8(maxSteps - 1)
    /// §23.3: seconds an envelope lives, counted from the sent time.
    public static let lifetime = 30
    /// §23.3: how far ahead of a clock a time may be (clocks differ).
    public static let skew = 5

    static let sealDomain = Array("superdrop-passon-v1 salt".utf8)
    static let keyInfo = Array("superdrop-passon-v1 key".utf8)
    static let signDomain = Array("superdrop-passon-v1 sig".utf8)
}

/// The part of an envelope a relay reads. The recipient token is the 12 bytes a computer advertises (§20.2.1 after the magic).
public struct SuperDropPassOnHeader: Equatable, Sendable {
    public var type: UInt8
    public var number: [UInt8]
    public var hops: UInt8
    public var expiry: UInt32
    public var recipient: [UInt8]
    public var sealedLength: Int

    public init(type: UInt8, number: [UInt8], hops: UInt8, expiry: UInt32, recipient: [UInt8], sealedLength: Int) {
        self.type = type
        self.number = number
        self.hops = hops
        self.expiry = expiry
        self.recipient = recipient
        self.sealedLength = sealedLength
    }

    public var number16: String { SuperDropSignal.hex(number) }

    /// What the seal authenticates: everything the relays leave alone (version, type, number, expiry, recipient) — **not** the hops, which each relay lowers.
    var authenticated: [UInt8] {
        [SuperDropPassOn.version, type] + number + SuperDropPassOnBytes.u32(expiry) + recipient
    }

    var bytes: [UInt8] {
        [SuperDropPassOn.version, type] + number + [hops] + SuperDropPassOnBytes.u32(expiry) + recipient + SuperDropPassOnBytes.u16(UInt16(sealedLength))
    }
}

public enum SuperDropPassOnBytes {
    public static func u16(_ value: UInt16) -> [UInt8] { [UInt8(value >> 8), UInt8(value & 0xff)] }
    public static func u32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(value >> UInt32(24 - 8 * $0) & 0xff) } }
    public static func u64(_ value: UInt64) -> [UInt8] { (0..<8).map { UInt8(value >> UInt64(56 - 8 * $0) & 0xff) } }

    /// A reader over bytes: every read checks the length, so a short message is `nil`, never a trap.
    public struct Reader {
        public let bytes: [UInt8]
        public private(set) var offset = 0
        public init(_ bytes: [UInt8]) { self.bytes = bytes }
        public var remaining: Int { bytes.count - offset }
        public mutating func take(_ n: Int) -> [UInt8]? {
            guard n >= 0, remaining >= n else { return nil }
            defer { offset += n }
            return Array(bytes[offset..<(offset + n)])
        }
        public mutating func u8() -> UInt8? { take(1)?.first }
        public mutating func u16() -> UInt16? { take(2).map { UInt16($0[0]) << 8 | UInt16($0[1]) } }
        public mutating func u32() -> UInt32? { take(4).map { $0.reduce(UInt32(0)) { $0 << 8 | UInt32($1) } } }
        public mutating func u64() -> UInt64? { take(8).map { $0.reduce(UInt64(0)) { $0 << 8 | UInt64($1) } } }
    }
}

/// The outer envelope: header ‖ sealed. A relay parses only this and never the sealed part.
public struct SuperDropPassOnEnvelope: Equatable, Sendable {
    public var header: SuperDropPassOnHeader
    public var sealed: [UInt8]

    public init(header: SuperDropPassOnHeader, sealed: [UInt8]) {
        self.header = header
        self.sealed = sealed
    }

    public var bytes: [UInt8] { header.bytes + sealed }

    /// §23.2: the header and the sealed part must fill the bytes exactly; the sealed part holds at least the ephemeral key and the tag; the whole is ≤ 2048 bytes.
    public static func parse(_ data: [UInt8]) -> Result<SuperDropPassOnEnvelope, SuperDropPassOnError> {
        guard data.count <= SuperDropPassOn.maxEnvelopeBytes else { return .failure(.tooLarge) }
        var reader = SuperDropPassOnBytes.Reader(data)
        guard let version = reader.u8(), let type = reader.u8(), let number = reader.take(SuperDropPassOn.numberBytes), let hops = reader.u8(),
            let expiry = reader.u32(), let recipient = reader.take(SuperDropPassOn.tokenBytes), let length = reader.u16()
        else { return .failure(.malformed) }
        guard version == SuperDropPassOn.version else { return .failure(.badVersion) }
        guard type == SuperDropPassOn.typeQuestion || type == SuperDropPassOn.typeAnswer else { return .failure(.badType) }
        guard hops <= SuperDropPassOn.initialHops else { return .failure(.malformed) }
        guard Int(length) >= SuperDropPassOn.sealOverhead, Int(length) == reader.remaining, let sealed = reader.take(Int(length)) else { return .failure(.malformed) }
        return .success(
            SuperDropPassOnEnvelope(
                header: SuperDropPassOnHeader(type: type, number: number, hops: hops, expiry: expiry, recipient: recipient, sealedLength: Int(length)), sealed: sealed))
    }

    /// The same envelope with one fewer hop, for the next transmission. `nil` when none is left.
    public func passed() -> SuperDropPassOnEnvelope? {
        guard header.hops >= 1 else { return nil }
        var next = self
        next.header.hops -= 1
        return next
    }
}

// MARK: sealing

/// §23.4: ephemeral P-256 ECDH to the recipient's identity key → HKDF-SHA256 → AES-256-GCM. The sealed part is `epk (65) ‖ ciphertext ‖ tag (16)`.
public enum SuperDropPassOnSeal {
    /// The 44 bytes the key schedule gives: a 256-bit key and a 96-bit nonce. The ephemeral key is new for every message, so the key (and with it the nonce) is used once.
    static func material(secret: SharedSecret, ephemeral: [UInt8], recipientKey: [UInt8]) -> (key: SymmetricKey, nonce: AES.GCM.Nonce)? {
        let salt = Array(SHA256.hash(data: SuperDropPassOn.sealDomain + ephemeral + recipientKey))
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret.withUnsafeBytes { Array($0) }), salt: salt, info: SuperDropPassOn.keyInfo, outputByteCount: 44)
        let all = derived.withUnsafeBytes { Array($0) }
        guard let nonce = try? AES.GCM.Nonce(data: all[32..<44]) else { return nil }
        return (SymmetricKey(data: all[0..<32]), nonce)
    }

    /// Seal `inner` to `recipientKey` (X9.63). The header's `sealedLength` is set here.
    public static func seal(
        inner: [UInt8], to recipientKey: [UInt8], header: SuperDropPassOnHeader, ephemeral: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey()
    ) -> Result<SuperDropPassOnEnvelope, SuperDropPassOnError> {
        guard inner.count <= SuperDropPassOn.maxInnerBytes else { return .failure(.tooLarge) }
        guard let theirs = try? P256.KeyAgreement.PublicKey(x963Representation: Data(recipientKey)), recipientKey.count == 65,
            let secret = try? ephemeral.sharedSecretFromKeyAgreement(with: theirs)
        else { return .failure(.badKey) }
        let epk = Array(ephemeral.publicKey.x963Representation)
        guard let (key, nonce) = material(secret: secret, ephemeral: epk, recipientKey: recipientKey) else { return .failure(.badKey) }
        var header = header
        header.sealedLength = epk.count + inner.count + 16
        guard let box = try? AES.GCM.seal(Data(inner), using: key, nonce: nonce, authenticating: Data(header.authenticated)) else { return .failure(.decryptFailed) }
        return .success(SuperDropPassOnEnvelope(header: header, sealed: epk + Array(box.ciphertext) + Array(box.tag)))
    }

    /// Open with the recipient's identity key. Any failure is `decryptFailed` (tampered, another computer's, another number) — the reason is never told apart.
    public static func open(_ envelope: SuperDropPassOnEnvelope, with identity: P256.Signing.PrivateKey) -> Result<[UInt8], SuperDropPassOnError> {
        let sealed = envelope.sealed
        guard sealed.count >= SuperDropPassOn.sealOverhead,
            let mine = try? P256.KeyAgreement.PrivateKey(rawRepresentation: identity.rawRepresentation),
            let theirs = try? P256.KeyAgreement.PublicKey(x963Representation: Data(sealed.prefix(65))),
            let secret = try? mine.sharedSecretFromKeyAgreement(with: theirs)
        else { return .failure(.decryptFailed) }
        let epk = Array(sealed.prefix(65))
        guard let (key, nonce) = material(secret: secret, ephemeral: epk, recipientKey: Array(identity.publicKey.x963Representation)),
            let box = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: Data(sealed[65..<(sealed.count - 16)]), tag: Data(sealed.suffix(16))),
            let plain = try? AES.GCM.open(box, using: key, authenticating: Data(envelope.header.authenticated))
        else { return .failure(.decryptFailed) }
        return .success(Array(plain))
    }
}

// MARK: the inner messages

/// How a computer can be reached over a network (§23.5): given inside the seal so a relay never sees it.
public struct SuperDropPassOnAddress: Equatable, Sendable {
    public var bytes: [UInt8]   // 4 or 16
    public init?(bytes: [UInt8]) {
        guard bytes.count == 4 || bytes.count == 16 else { return nil }
        self.bytes = bytes
    }
    public var kind: UInt8 { bytes.count == 4 ? 4 : 6 }
}

/// What the sender of a passed-on question says (§23.5). The signature covers everything before it plus the recipient's ID, the message number and the type.
public struct SuperDropPassOnQuestion: Equatable, Sendable {
    public static let maxAddresses = 4
    public static let maxTextBytes = 120
    public static let maxNameBytes = 63

    public var identityKey: [UInt8]
    public var sent: UInt32
    /// The token the sender advertises now: what the answer is addressed to.
    public var reply: [UInt8]
    public var port: UInt16
    public var addresses: [SuperDropPassOnAddress]
    public var files: UInt32
    public var totalBytes: UInt64
    public var text: String
    public var name: String

    public init(
        identityKey: [UInt8], sent: UInt32, reply: [UInt8], port: UInt16, addresses: [SuperDropPassOnAddress], files: UInt32, totalBytes: UInt64, text: String, name: String
    ) {
        self.identityKey = identityKey
        self.sent = sent
        self.reply = reply
        self.port = port
        self.addresses = addresses
        self.files = files
        self.totalBytes = totalBytes
        self.text = text
        self.name = name
    }

    /// The bytes before the signature.
    public func unsigned() -> [UInt8]? {
        let text = Array(text.utf8), name = Array(name.utf8)
        guard identityKey.count == 65, reply.count == SuperDropPassOn.tokenBytes, addresses.count <= Self.maxAddresses, text.count <= Self.maxTextBytes,
            name.count <= Self.maxNameBytes
        else { return nil }
        var out = identityKey + SuperDropPassOnBytes.u32(sent) + reply + SuperDropPassOnBytes.u16(port) + [UInt8(addresses.count)]
        for a in addresses { out += [a.kind] + a.bytes }
        out += SuperDropPassOnBytes.u32(files) + SuperDropPassOnBytes.u64(totalBytes) + [UInt8(text.count)] + text + [UInt8(name.count)] + name
        return out
    }

    public static func parse(unsigned bytes: [UInt8]) -> SuperDropPassOnQuestion? {
        var r = SuperDropPassOnBytes.Reader(bytes)
        guard let key = r.take(65), let sent = r.u32(), let reply = r.take(SuperDropPassOn.tokenBytes), let port = r.u16(), let count = r.u8(), Int(count) <= maxAddresses
        else { return nil }
        var addresses: [SuperDropPassOnAddress] = []
        for _ in 0..<Int(count) {
            guard let kind = r.u8(), kind == 4 || kind == 6, let raw = r.take(kind == 4 ? 4 : 16), let a = SuperDropPassOnAddress(bytes: raw) else { return nil }
            addresses.append(a)
        }
        guard let files = r.u32(), let total = r.u64(), let tl = r.u8(), Int(tl) <= maxTextBytes, let text = r.take(Int(tl)), let nl = r.u8(), Int(nl) <= maxNameBytes,
            let name = r.take(Int(nl)), r.remaining == 0, let t = String(bytes: text, encoding: .utf8), let n = String(bytes: name, encoding: .utf8)
        else { return nil }
        return SuperDropPassOnQuestion(identityKey: key, sent: sent, reply: reply, port: port, addresses: addresses, files: files, totalBytes: total, text: t, name: n)
    }
}

/// What the receiver of a passed-on question answers (§23.6). `ticket` is the receiver's: the sender presents it on the TLS line so the question is not asked twice.
public struct SuperDropPassOnAnswer: Equatable, Sendable {
    public enum Verdict: UInt8, Sendable { case accept = 1, decline = 2, noRoad = 3 }
    public var identityKey: [UInt8]
    public var sent: UInt32
    /// The number of the question this answers.
    public var question: [UInt8]
    public var verdict: Verdict
    /// 16 bytes; all zero unless the verdict is `accept`.
    public var ticket: [UInt8]
    public var port: UInt16
    public var addresses: [SuperDropPassOnAddress]

    public init(identityKey: [UInt8], sent: UInt32, question: [UInt8], verdict: Verdict, ticket: [UInt8], port: UInt16, addresses: [SuperDropPassOnAddress]) {
        self.identityKey = identityKey
        self.sent = sent
        self.question = question
        self.verdict = verdict
        self.ticket = ticket
        self.port = port
        self.addresses = addresses
    }

    public func unsigned() -> [UInt8]? {
        guard identityKey.count == 65, question.count == SuperDropPassOn.numberBytes, ticket.count == 16, addresses.count <= SuperDropPassOnQuestion.maxAddresses else { return nil }
        var out = identityKey + SuperDropPassOnBytes.u32(sent) + question + [verdict.rawValue] + ticket + SuperDropPassOnBytes.u16(port) + [UInt8(addresses.count)]
        for a in addresses { out += [a.kind] + a.bytes }
        return out
    }

    public static func parse(unsigned bytes: [UInt8]) -> SuperDropPassOnAnswer? {
        var r = SuperDropPassOnBytes.Reader(bytes)
        guard let key = r.take(65), let sent = r.u32(), let question = r.take(SuperDropPassOn.numberBytes), let raw = r.u8(), let verdict = Verdict(rawValue: raw),
            let ticket = r.take(16), let port = r.u16(), let count = r.u8(), Int(count) <= SuperDropPassOnQuestion.maxAddresses
        else { return nil }
        var addresses: [SuperDropPassOnAddress] = []
        for _ in 0..<Int(count) {
            guard let kind = r.u8(), kind == 4 || kind == 6, let raw = r.take(kind == 4 ? 4 : 16), let a = SuperDropPassOnAddress(bytes: raw) else { return nil }
            addresses.append(a)
        }
        guard r.remaining == 0 else { return nil }
        return SuperDropPassOnAnswer(identityKey: key, sent: sent, question: question, verdict: verdict, ticket: ticket, port: port, addresses: addresses)
    }
}

/// Signing, sealing and opening a whole message (§23.4–§23.6).
public enum SuperDropPassOnMessage {
    /// What the signature covers: `domain ‖ type ‖ number ‖ ID of the recipient ‖ the inner message before the signature`.
    public static func signedBytes(type: UInt8, number: [UInt8], recipient: SuperDropID, unsigned: [UInt8]) -> Data {
        Data(SuperDropPassOn.signDomain + [type] + number + recipient.bytes + unsigned)
    }

    /// Build a signed, sealed envelope. `signature` lets a test pass a fixed one (a vector); `nil` signs with `identity`.
    public static func make(
        type: UInt8, number: [UInt8], hops: UInt8 = SuperDropPassOn.initialHops, unsigned: [UInt8], sent: UInt32, recipientToken: [UInt8], recipientKey: [UInt8],
        identity: P256.Signing.PrivateKey, signature: [UInt8]? = nil, ephemeral: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey()
    ) -> Result<SuperDropPassOnEnvelope, SuperDropPassOnError> {
        guard number.count == SuperDropPassOn.numberBytes, recipientToken.count == SuperDropPassOn.tokenBytes,
            let recipient = SuperDropID.make(publicKeyX963: Data(recipientKey))
        else { return .failure(.malformed) }
        let sig: [UInt8]
        if let signature { sig = signature }
        else {
            guard let made = try? identity.signature(for: signedBytes(type: type, number: number, recipient: recipient, unsigned: unsigned)) else { return .failure(.badSignature) }
            sig = Array(made.rawRepresentation)
        }
        guard sig.count == 64 else { return .failure(.badSignature) }
        let header = SuperDropPassOnHeader(
            type: type, number: number, hops: hops, expiry: sent &+ UInt32(SuperDropPassOn.lifetime), recipient: recipientToken, sealedLength: 0)
        return SuperDropPassOnSeal.seal(inner: unsigned + sig, to: recipientKey, header: header, ephemeral: ephemeral)
    }

    public struct Opened: Equatable, Sendable {
        public var type: UInt8
        public var number: [UInt8]
        public var sender: SuperDropID
        public var senderKey: [UInt8]
        public var unsigned: [UInt8]
        public var sent: UInt32
    }

    /// Open, check the signature against the key inside (which must hash to `expectedSender` when one is given), and check time: the sent time is not ahead of the clock
    /// by more than `skew`, not older than `lifetime`, and is the expiry minus `lifetime`. **Replay by number is the caller's** (`SuperDropPassOnReplay`).
    public static func open(
        _ envelope: SuperDropPassOnEnvelope, identity: P256.Signing.PrivateKey, now: Date, expectedSender: SuperDropID? = nil
    ) -> Result<Opened, SuperDropPassOnError> {
        guard let me = SuperDropID.make(publicKeyX963: identity.publicKey.x963Representation) else { return .failure(.badKey) }
        let inner: [UInt8]
        switch SuperDropPassOnSeal.open(envelope, with: identity) {
        case .failure(let error): return .failure(error)
        case .success(let plain): inner = plain
        }
        guard inner.count > 65 + 4 + 64 else { return .failure(.malformed) }
        let unsigned = Array(inner.dropLast(64)), signature = Array(inner.suffix(64))
        let key = Array(unsigned.prefix(65))
        guard let sender = SuperDropID.make(publicKeyX963: Data(key)), let publicKey = try? P256.Signing.PublicKey(x963Representation: Data(key)) else { return .failure(.badKey) }
        if let expectedSender, expectedSender != sender { return .failure(.wrongSender) }
        guard let parsed = try? P256.Signing.ECDSASignature(rawRepresentation: Data(signature)),
            publicKey.isValidSignature(parsed, for: signedBytes(type: envelope.header.type, number: envelope.header.number, recipient: me, unsigned: unsigned))
        else { return .failure(.badSignature) }
        var reader = SuperDropPassOnBytes.Reader(Array(unsigned.dropFirst(65)))
        guard let sent = reader.u32() else { return .failure(.malformed) }
        guard envelope.header.expiry == sent &+ UInt32(SuperDropPassOn.lifetime) else { return .failure(.malformed) }
        let t = UInt32(clamping: Int(now.timeIntervalSince1970))
        if sent > t &+ UInt32(SuperDropPassOn.skew) { return .failure(.fromTheFuture) }
        if t > envelope.header.expiry { return .failure(.expired) }
        return .success(Opened(type: envelope.header.type, number: envelope.header.number, sender: sender, senderKey: key, unsigned: unsigned, sent: sent))
    }
}
