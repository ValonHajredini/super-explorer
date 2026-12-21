import CryptoKit
import Foundation

// NB14 (rule book §21): the channel two computers on different networks use to share a Wi-Fi password.
// Pure and Foundation + CryptoKit only. A radio (or a test's stand-in) carries the bytes; everything about them is decided here.

/// Why a channel ended. **No case carries text from the other side and none can carry a password**: these are printed, logged and shown in test state.
public enum SuperDropShareError: Error, Equatable, Sendable {
    /// A frame whose length or type is wrong.
    case badFrame
    /// A frame longer than `SuperDropShareFrame.maxBody`.
    case frameTooLarge
    case badVersion
    /// A public key that is not a P-256 point, or an ID that is not the hash of its key.
    case badKey
    case badSignature
    /// The other side's key is not the computer this side expected (initiator) — the channel ends at once.
    case wrongComputer
    /// The other side is not a trusted computer (responder).
    case notTrusted
    /// A frame of a type that does not belong at this point of the conversation.
    case outOfTurn
    /// A sealed frame that does not open: tampered, replayed, reordered, dropped, or from the wrong direction.
    case decryptFailed
    /// More frames than a counter can number.
    case exhausted
    /// The channel already failed: nothing more is read or written.
    case closed
    /// A plaintext message that is not one of the messages of §21.5.
    case badMessage
}

public enum SuperDropShareDomain {
    public static let initiatorSigned = Array("superdrop-share-v1 init".utf8)
    public static let responderSigned = Array("superdrop-share-v1 resp".utf8)
    public static let transcript = Array("superdrop-share-v1 transcript".utf8)
    public static let toResponder = Array("superdrop-share-v1 i2r".utf8)
    public static let toInitiator = Array("superdrop-share-v1 r2i".utf8)
}

/// The frame of the channel (§21.2): `length (4, big-endian, = 1 + body) ‖ type (1) ‖ body`.
public enum SuperDropShareFrame {
    public static let typeInit: UInt8 = 1
    public static let typeResponse: UInt8 = 2
    public static let typeSealed: UInt8 = 3
    /// The most a body may hold. A password message is under 200 bytes; everything is far below this.
    public static let maxBody = 16 * 1024
    /// The most bytes a channel keeps before its handshake is done: one handshake frame (4 + 1 + 195 = 200 bytes) with a little room.
    public static let preHandshakeLimit = 256

    public static func encode(type: UInt8, body: [UInt8]) -> Data {
        var out = Data(capacity: 5 + body.count)
        let length = UInt32(1 + body.count)
        out.append(contentsOf: [UInt8(length >> 24 & 0xff), UInt8(length >> 16 & 0xff), UInt8(length >> 8 & 0xff), UInt8(length & 0xff)])
        out.append(type)
        out.append(contentsOf: body)
        return out
    }
}

/// Reads frames out of a stream of bytes of any chunking (a Bluetooth write is 20–512 bytes).
public struct SuperDropShareFrameReader: Sendable {
    public struct Frame: Equatable, Sendable {
        public let type: UInt8
        public let body: [UInt8]
    }

    private var buffer: [UInt8] = []

    public init() {}

    public mutating func append(_ bytes: [UInt8]) { buffer += bytes }
    public var buffered: Int { buffer.count }

    /// The next whole frame, `nil` when more bytes are needed. A bad length or type ends the channel (§21.2): the caller stops reading.
    public mutating func next() throws -> Frame? {
        guard buffer.count >= 4 else { return nil }
        let length = Int(buffer[0]) << 24 | Int(buffer[1]) << 16 | Int(buffer[2]) << 8 | Int(buffer[3])
        guard length >= 1 else { throw SuperDropShareError.badFrame }
        guard length - 1 <= SuperDropShareFrame.maxBody else { throw SuperDropShareError.frameTooLarge }
        guard buffer.count >= 4 + length else { return nil }
        let type = buffer[4]
        guard type == SuperDropShareFrame.typeInit || type == SuperDropShareFrame.typeResponse || type == SuperDropShareFrame.typeSealed else {
            throw SuperDropShareError.badFrame
        }
        let body = Array(buffer[5..<(4 + length)])
        buffer.removeFirst(4 + length)
        return Frame(type: type, body: body)
    }
}

/// The two keys of one channel (§21.3).
public struct SuperDropShareKeys: Sendable {
    public let toResponder: SymmetricKey
    public let toInitiator: SymmetricKey
    public let transcriptHash: [UInt8]
}

/// The handshake (§21.3): each side sends a fresh P-256 key signed by its identity key; the keys agree on a secret; the secret and the whole
/// transcript make two AES-256 keys.
public enum SuperDropShareHandshake {
    public static let version: UInt8 = 1
    public static let keyLength = 65
    public static let signatureLength = 64
    public static let bodyLength = 1 + keyLength + keyLength + signatureLength

    public struct Body: Sendable {
        public let ephemeral: [UInt8]
        public let identity: [UInt8]
        public let signature: [UInt8]
    }

    static func initiatorSigned(responder: SuperDropID, ephemeral: [UInt8]) -> Data {
        Data(SuperDropShareDomain.initiatorSigned + responder.bytes + ephemeral)
    }

    static func responderSigned(initiator: SuperDropID, initiatorEphemeral: [UInt8], ephemeral: [UInt8]) -> Data {
        Data(SuperDropShareDomain.responderSigned + initiator.bytes + initiatorEphemeral + ephemeral)
    }

    public static func parse(_ body: [UInt8]) throws -> Body {
        guard body.count == bodyLength else { throw SuperDropShareError.badFrame }
        guard body[0] == version else { throw SuperDropShareError.badVersion }
        return Body(
            ephemeral: Array(body[1..<(1 + keyLength)]), identity: Array(body[(1 + keyLength)..<(1 + 2 * keyLength)]),
            signature: Array(body[(1 + 2 * keyLength)...]))
    }

    static func assemble(ephemeral: [UInt8], identity: [UInt8], signature: [UInt8]) -> [UInt8] {
        [version] + ephemeral + identity + signature
    }

    /// The two keys: HKDF-SHA256 over the ECDH secret, salted with the transcript hash (§21.3).
    public static func deriveKeys(sharedSecret: [UInt8], initiatorBody: [UInt8], responderBody: [UInt8]) -> SuperDropShareKeys {
        let transcript = Array(SHA256.hash(data: SuperDropShareDomain.transcript + initiatorBody + responderBody))
        let input = SymmetricKey(data: sharedSecret)
        func key(_ info: [UInt8]) -> SymmetricKey {
            HKDF<SHA256>.deriveKey(inputKeyMaterial: input, salt: transcript, info: info, outputByteCount: 32)
        }
        return SuperDropShareKeys(
            toResponder: key(SuperDropShareDomain.toResponder), toInitiator: key(SuperDropShareDomain.toInitiator), transcriptHash: transcript)
    }

    static func secretBytes(_ secret: SharedSecret) -> [UInt8] { secret.withUnsafeBytes { Array($0) } }

    /// A public key that is on the curve, and the ID it hashes to.
    static func identity(of publicKey: [UInt8]) throws -> (SuperDropID, P256.Signing.PublicKey) {
        guard let id = SuperDropID.make(publicKeyX963: Data(publicKey)),
            let key = try? P256.Signing.PublicKey(x963Representation: Data(publicKey))
        else { throw SuperDropShareError.badKey }
        return (id, key)
    }

    static func verify(_ signature: [UInt8], over data: Data, by key: P256.Signing.PublicKey) throws {
        guard let parsed = try? P256.Signing.ECDSASignature(rawRepresentation: Data(signature)),
            key.isValidSignature(parsed, for: data)
        else { throw SuperDropShareError.badSignature }
    }
}

/// The sharer's half (the side that opened the channel).
public final class SuperDropShareInitiator: @unchecked Sendable {  // confined to the channel's queue
    private let identity: P256.Signing.PrivateKey
    private let ephemeral: P256.KeyAgreement.PrivateKey
    public let me: SuperDropID
    public let expected: SuperDropID
    private var sentBody: [UInt8]?

    public init(identity: P256.Signing.PrivateKey, expected: SuperDropID, ephemeral: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey()) {
        self.identity = identity
        self.ephemeral = ephemeral
        self.expected = expected
        me = SuperDropID.make(publicKeyX963: identity.publicKey.x963Representation) ?? SuperDropID(bytes: [UInt8](repeating: 0, count: 20))!
    }

    public func makeBody() throws -> [UInt8] {
        let epk = Array(ephemeral.publicKey.x963Representation)
        let signature = try identity.signature(for: SuperDropShareHandshake.initiatorSigned(responder: expected, ephemeral: epk))
        let body = SuperDropShareHandshake.assemble(
            ephemeral: epk, identity: Array(identity.publicKey.x963Representation), signature: Array(signature.rawRepresentation))
        sentBody = body
        return body
    }

    /// The responder's answer: its key must hash to the ID this side expected, its ephemeral key must be signed by it (§21.3).
    public func finish(responderBody: [UInt8]) throws -> SuperDropShareKeys {
        guard let sentBody else { throw SuperDropShareError.outOfTurn }
        let parsed = try SuperDropShareHandshake.parse(responderBody)
        let (id, key) = try SuperDropShareHandshake.identity(of: parsed.identity)
        guard id == expected else { throw SuperDropShareError.wrongComputer }
        let mine = Array(ephemeral.publicKey.x963Representation)
        try SuperDropShareHandshake.verify(
            parsed.signature, over: SuperDropShareHandshake.responderSigned(initiator: me, initiatorEphemeral: mine, ephemeral: parsed.ephemeral), by: key)
        guard let theirs = try? P256.KeyAgreement.PublicKey(x963Representation: Data(parsed.ephemeral)),
            let secret = try? ephemeral.sharedSecretFromKeyAgreement(with: theirs)
        else { throw SuperDropShareError.badKey }
        return SuperDropShareHandshake.deriveKeys(
            sharedSecret: SuperDropShareHandshake.secretBytes(secret), initiatorBody: sentBody, responderBody: responderBody)
    }
}

/// The joiner's half (the side that was reached).
public final class SuperDropShareResponder: @unchecked Sendable {  // confined to the channel's queue
    private let identity: P256.Signing.PrivateKey
    private let ephemeral: P256.KeyAgreement.PrivateKey
    private let isAllowed: @Sendable (SuperDropID) -> Bool
    public let me: SuperDropID

    /// `isAllowed`: is this a computer the person trusts? Asked with the ID the initiator's key hashes to, before anything is answered.
    public init(
        identity: P256.Signing.PrivateKey, isAllowed: @escaping @Sendable (SuperDropID) -> Bool,
        ephemeral: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey()
    ) {
        self.identity = identity
        self.ephemeral = ephemeral
        self.isAllowed = isAllowed
        me = SuperDropID.make(publicKeyX963: identity.publicKey.x963Representation) ?? SuperDropID(bytes: [UInt8](repeating: 0, count: 20))!
    }

    public func accept(initiatorBody: [UInt8]) throws -> (body: [UInt8], keys: SuperDropShareKeys, initiator: SuperDropID) {
        let parsed = try SuperDropShareHandshake.parse(initiatorBody)
        let (id, key) = try SuperDropShareHandshake.identity(of: parsed.identity)
        guard isAllowed(id) else { throw SuperDropShareError.notTrusted }
        try SuperDropShareHandshake.verify(
            parsed.signature, over: SuperDropShareHandshake.initiatorSigned(responder: me, ephemeral: parsed.ephemeral), by: key)
        guard let theirs = try? P256.KeyAgreement.PublicKey(x963Representation: Data(parsed.ephemeral)),
            let secret = try? ephemeral.sharedSecretFromKeyAgreement(with: theirs)
        else { throw SuperDropShareError.badKey }
        let mine = Array(ephemeral.publicKey.x963Representation)
        let signature = try identity.signature(
            for: SuperDropShareHandshake.responderSigned(initiator: id, initiatorEphemeral: parsed.ephemeral, ephemeral: mine))
        let body = SuperDropShareHandshake.assemble(
            ephemeral: mine, identity: Array(identity.publicKey.x963Representation), signature: Array(signature.rawRepresentation))
        let keys = SuperDropShareHandshake.deriveKeys(
            sharedSecret: SuperDropShareHandshake.secretBytes(secret), initiatorBody: initiatorBody, responderBody: body)
        return (body, keys, id)
    }
}

/// Seals and opens the frames of one channel after the handshake (§21.4): AES-256-GCM, a key per direction, an implicit counter per direction
/// (so a replayed, reordered or dropped frame does not open), the direction and counter in the authenticated data.
public final class SuperDropShareSealer: @unchecked Sendable {  // confined to the channel's queue
    public enum Side: Sendable { case initiator, responder }

    private let sendKey: SymmetricKey
    private let receiveKey: SymmetricKey
    private let sendDirection: UInt8
    private let receiveDirection: UInt8
    public private(set) var sendCounter: UInt64
    public private(set) var receiveCounter: UInt64

    public init(side: Side, keys: SuperDropShareKeys, sendCounter: UInt64 = 0, receiveCounter: UInt64 = 0) {
        switch side {
        case .initiator:
            sendKey = keys.toResponder
            receiveKey = keys.toInitiator
            sendDirection = 1
            receiveDirection = 2
        case .responder:
            sendKey = keys.toInitiator
            receiveKey = keys.toResponder
            sendDirection = 2
            receiveDirection = 1
        }
        self.sendCounter = sendCounter
        self.receiveCounter = receiveCounter
    }

    static func counterBytes(_ counter: UInt64) -> [UInt8] { (0..<8).map { UInt8(counter >> UInt64(56 - 8 * $0) & 0xff) } }
    static func nonce(_ counter: UInt64) throws -> AES.GCM.Nonce { try AES.GCM.Nonce(data: [0, 0, 0, 0] + counterBytes(counter)) }
    static func aad(direction: UInt8, counter: UInt64) -> Data { Data([SuperDropShareFrame.typeSealed, direction] + counterBytes(counter)) }

    /// The body of a sealed frame: ciphertext ‖ 16-byte tag.
    public func seal(_ plaintext: [UInt8]) throws -> [UInt8] {
        guard plaintext.count + 16 <= SuperDropShareFrame.maxBody else { throw SuperDropShareError.frameTooLarge }
        guard sendCounter < UInt64.max else { throw SuperDropShareError.exhausted }
        let box = try AES.GCM.seal(
            Data(plaintext), using: sendKey, nonce: Self.nonce(sendCounter), authenticating: Self.aad(direction: sendDirection, counter: sendCounter))
        sendCounter += 1
        return Array(box.ciphertext) + Array(box.tag)
    }

    /// The plaintext of a sealed frame's body. Any failure ends the channel (the counter is **not** advanced by a failure, but the caller closes).
    public func open(_ body: [UInt8]) throws -> [UInt8] {
        guard body.count >= 16, receiveCounter < UInt64.max else { throw SuperDropShareError.decryptFailed }
        let cipher = Data(body.prefix(body.count - 16))
        let tag = Data(body.suffix(16))
        do {
            let box = try AES.GCM.SealedBox(nonce: Self.nonce(receiveCounter), ciphertext: cipher, tag: tag)
            let plain = try AES.GCM.open(box, using: receiveKey, authenticating: Self.aad(direction: receiveDirection, counter: receiveCounter))
            receiveCounter += 1
            return Array(plain)
        } catch {
            throw SuperDropShareError.decryptFailed
        }
    }
}

/// One whole channel as a synchronous object: bytes in, frames to write and plain messages out. No I/O, no clock.
public final class SuperDropShareChannel: @unchecked Sendable {  // confined to the caller's queue
    public enum Role: Sendable { case initiator, responder }

    public struct Output {
        /// Frames to write, in order.
        public var frames: [Data] = []
        /// Plaintext messages that arrived, in order.
        public var plain: [[UInt8]] = []
        /// Set once, when the handshake just finished: the other computer's ID.
        public var established: SuperDropID?
    }

    public let role: Role
    private var initiator: SuperDropShareInitiator?
    private var responder: SuperDropShareResponder?
    private var reader = SuperDropShareFrameReader()
    private var sealer: SuperDropShareSealer?
    public private(set) var peer: SuperDropID?
    public private(set) var failure: SuperDropShareError?

    public init(initiating identity: P256.Signing.PrivateKey, expecting peer: SuperDropID, ephemeral: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey()) {
        role = .initiator
        initiator = SuperDropShareInitiator(identity: identity, expected: peer, ephemeral: ephemeral)
    }

    public init(
        responding identity: P256.Signing.PrivateKey, isAllowed: @escaping @Sendable (SuperDropID) -> Bool,
        ephemeral: P256.KeyAgreement.PrivateKey = P256.KeyAgreement.PrivateKey()
    ) {
        role = .responder
        responder = SuperDropShareResponder(identity: identity, isAllowed: isAllowed, ephemeral: ephemeral)
    }

    public var isEstablished: Bool { sealer != nil && failure == nil }

    private func fail(_ error: SuperDropShareError) -> SuperDropShareError {
        if failure == nil { failure = error }
        sealer = nil
        initiator = nil
        responder = nil
        return error
    }

    /// The frames to write first: the initiator's hello, nothing for the responder.
    public func start() throws -> [Data] {
        if let failure { throw failure }
        guard let initiator else { return [] }
        do { return [SuperDropShareFrame.encode(type: SuperDropShareFrame.typeInit, body: try initiator.makeBody())] } catch let error as SuperDropShareError {
            throw fail(error)
        } catch { throw fail(.badKey) }
    }

    /// Bytes from the radio. Throws when the channel must end (the channel is then closed for good).
    public func receive(_ bytes: [UInt8]) throws -> Output {
        if let failure { throw failure }
        // Bounded before anything is parsed (§21.2): until the handshake is done at most one handshake frame is ever kept (a computer nobody has proved
        // yet gets no more room than that), and afterwards never more than two whole frames.
        let limit = sealer == nil ? SuperDropShareFrame.preHandshakeLimit : 2 * (SuperDropShareFrame.maxBody + 5)
        guard reader.buffered + bytes.count <= limit else { throw fail(.frameTooLarge) }
        reader.append(bytes)
        var out = Output()
        do {
            while let frame = try reader.next() {
                switch (frame.type, sealer == nil) {
                case (SuperDropShareFrame.typeInit, true):
                    guard let responder else { throw SuperDropShareError.outOfTurn }
                    let result = try responder.accept(initiatorBody: frame.body)
                    sealer = SuperDropShareSealer(side: .responder, keys: result.keys)
                    peer = result.initiator
                    self.responder = nil
                    out.frames.append(SuperDropShareFrame.encode(type: SuperDropShareFrame.typeResponse, body: result.body))
                    out.established = result.initiator
                case (SuperDropShareFrame.typeResponse, true):
                    guard let initiator else { throw SuperDropShareError.outOfTurn }
                    let keys = try initiator.finish(responderBody: frame.body)
                    sealer = SuperDropShareSealer(side: .initiator, keys: keys)
                    peer = initiator.expected
                    self.initiator = nil
                    out.established = peer
                case (SuperDropShareFrame.typeSealed, false):
                    out.plain.append(try sealer!.open(frame.body))
                default:
                    throw SuperDropShareError.outOfTurn
                }
            }
        } catch let error as SuperDropShareError {
            throw fail(error)
        } catch {
            throw fail(.badFrame)
        }
        return out
    }

    /// A plaintext message, sealed and framed, ready to write.
    public func send(_ plaintext: [UInt8]) throws -> Data {
        if let failure { throw failure }
        guard let sealer else { throw SuperDropShareError.outOfTurn }
        do { return SuperDropShareFrame.encode(type: SuperDropShareFrame.typeSealed, body: try sealer.seal(plaintext)) } catch let error as SuperDropShareError {
            throw fail(error)
        } catch { throw fail(.decryptFailed) }
    }
}
