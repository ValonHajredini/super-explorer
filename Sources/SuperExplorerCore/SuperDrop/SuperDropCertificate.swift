import CryptoKit
import Foundation

/// The certificate a computer shows on a Super Drop connection (NB2, rule book §8.2): a self-signed X.509 v3 certificate over the computer's
/// own P-256 identity key (NB1). The certificate carries nothing but that key; the **ID** is computed from the key, never read from a name.
/// Built here with a small DER encoder so no Keychain, no `openssl` and no private API is involved, and so the Windows app can build or
/// read the same bytes.
public enum SuperDropCertificate {
    // object identifiers, already in DER content form
    private static let oidEcPublicKey: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x02, 0x01]  // 1.2.840.10045.2.1
    private static let oidPrime256v1: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x03, 0x01, 0x07]  // 1.2.840.10045.3.1.7
    private static let oidEcdsaSHA256: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]  // 1.2.840.10045.4.3.2
    private static let oidCommonName: [UInt8] = [0x55, 0x04, 0x03]  // 2.5.4.3
    private static let oidBasicConstraints: [UInt8] = [0x55, 0x1D, 0x13]  // 2.5.29.19
    private static let oidKeyUsage: [UInt8] = [0x55, 0x1D, 0x0F]  // 2.5.29.15
    private static let oidExtKeyUsage: [UInt8] = [0x55, 0x1D, 0x25]  // 2.5.29.37
    private static let oidServerAuth: [UInt8] = [0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01]  // 1.3.6.1.5.5.7.3.1
    private static let oidClientAuth: [UInt8] = [0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x02]  // 1.3.6.1.5.5.7.3.2

    // MARK: building

    /// The DER of the certificate for `key`: subject and issuer `CN=<ID string>`, valid 2020-01-01 to 9999-12-31 (a peer MUST NOT look at the
    /// dates), signature ecdsa-with-SHA256 by `key` itself. `serial` is 1…20 bytes whose first byte is below 0x80 and non-zero; a random one by default.
    public static func make(key: P256.Signing.PrivateKey, serial: [UInt8]? = nil) -> Data {
        let id = SuperDropID.make(publicKeyX963: key.publicKey.x963Representation)!
        let serialBytes = serial ?? randomSerial()
        let name = sequence(set(sequence(oid(oidCommonName) + utf8String(id.string))))
        let algorithm = sequence(oid(oidEcdsaSHA256))
        let validity = sequence(utcTime("200101000000Z") + generalizedTime("99991231235959Z"))
        let spki = sequence(
            sequence(oid(oidEcPublicKey) + oid(oidPrime256v1)) + bitString([UInt8](key.publicKey.x963Representation)))
        let extensions = explicit(
            3,
            sequence(
                // CA: false (not critical, an empty SEQUENCE is "not a CA")
                sequence(oid(oidBasicConstraints) + octetString(sequence([])))
                    // digitalSignature (bit 0), critical
                    + sequence(oid(oidKeyUsage) + boolean(true) + octetString(bitString([0x80], unusedBits: 7)))
                    + sequence(oid(oidExtKeyUsage) + octetString(sequence(oid(oidServerAuth) + oid(oidClientAuth))))))
        let tbs = sequence(
            explicit(0, integer([2])) + integer(serialBytes) + algorithm + name + validity + name + spki + extensions)
        let signature = (try? key.signature(for: tbs))?.derRepresentation ?? Data()
        return Data(sequence(tbs + algorithm + bitString([UInt8](signature))))
    }

    private static func randomSerial() -> [UInt8] {
        var bytes = (0..<16).map { _ in UInt8.random(in: 0...255) }
        bytes[0] = (bytes[0] & 0x7F) | 0x01
        return bytes
    }

    // MARK: DER pieces

    private static func length(_ count: Int) -> [UInt8] {
        if count < 0x80 { return [UInt8(count)] }
        var bytes: [UInt8] = []
        var value = count
        while value > 0 {
            bytes.insert(UInt8(value & 0xFF), at: 0)
            value >>= 8
        }
        return [0x80 | UInt8(bytes.count)] + bytes
    }

    private static func tlv(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] { [tag] + length(content.count) + content }
    private static func sequence(_ content: [UInt8]) -> [UInt8] { tlv(0x30, content) }
    private static func set(_ content: [UInt8]) -> [UInt8] { tlv(0x31, content) }
    private static func oid(_ content: [UInt8]) -> [UInt8] { tlv(0x06, content) }
    private static func boolean(_ value: Bool) -> [UInt8] { tlv(0x01, [value ? 0xFF : 0x00]) }
    private static func octetString(_ content: [UInt8]) -> [UInt8] { tlv(0x04, content) }
    private static func utf8String(_ text: String) -> [UInt8] { tlv(0x0C, Array(text.utf8)) }
    private static func utcTime(_ text: String) -> [UInt8] { tlv(0x17, Array(text.utf8)) }
    private static func generalizedTime(_ text: String) -> [UInt8] { tlv(0x18, Array(text.utf8)) }
    private static func bitString(_ content: [UInt8], unusedBits: UInt8 = 0) -> [UInt8] { tlv(0x03, [unusedBits] + content) }
    private static func explicit(_ number: UInt8, _ content: [UInt8]) -> [UInt8] { tlv(0xA0 | number, content) }
    private static func integer(_ bytes: [UInt8]) -> [UInt8] {
        var content = Array(bytes.drop { $0 == 0 })
        if content.isEmpty { content = [0] }
        if content[0] & 0x80 != 0 { content.insert(0, at: 0) }
        return tlv(0x02, content)
    }

    // MARK: reading

    /// What a certificate shows: the public key in X9.63 form (65 bytes), read from its SubjectPublicKeyInfo.
    /// `nil` for anything that is not an EC P-256 key in a well-formed certificate. **Nothing else is looked at** — not the chain, not the
    /// dates, not the names, not the signature: the TLS handshake proves the other computer owns the key, and the ID is the key's hash.
    public static func publicKeyX963(ofDER der: Data) -> Data? {
        var top = DERReader(bytes: [UInt8](der))
        guard var certificate = top.sequence(), top.isAtEnd, var tbs = certificate.sequence() else { return nil }
        if tbs.peekTag == 0xA0 { guard tbs.skip() else { return nil } }  // [0] version
        guard tbs.skip(), tbs.skip(), tbs.skip(), tbs.skip(), tbs.skip() else { return nil }  // serial, signature, issuer, validity, subject
        guard var spki = tbs.sequence(), var algorithm = spki.sequence() else { return nil }
        guard let keyOID = algorithm.object(tag: 0x06), keyOID == oidEcPublicKey,
            let curveOID = algorithm.object(tag: 0x06), curveOID == oidPrime256v1, algorithm.isAtEnd,
            let bits = spki.object(tag: 0x03), spki.isAtEnd, bits.count == 66, bits[0] == 0
        else { return nil }
        return Data(bits.dropFirst())
    }

    /// The ID of the computer that owns the key in this certificate (rule book §3 and §8.3), or `nil` when the certificate has no usable key.
    public static func id(ofDER der: Data) -> SuperDropID? {
        publicKeyX963(ofDER: der).flatMap { SuperDropID.make(publicKeyX963: $0) }
    }
}

/// The ONE check of who is at the other end of a connection (rule book §8.3). Today it says "this is the ID I expected" (the sender) or
/// "this is who they are" (the receiver); NB7 adds "and I trust them" here, and nowhere else.
public enum SuperDropPeerCheck {
    public enum Verdict: Equatable, Sendable {
        /// The certificate's key belongs to this ID.
        case accepted(SuperDropID)
        /// No usable key in the certificate.
        case noKey
        /// The key is another computer's than the one that was picked ("This is not the computer you picked.").
        case wrongComputer(found: SuperDropID)
    }

    /// `expected` is the ID the person chose on the map (a sender); `nil` on the receiving side, which takes the ID from the certificate.
    public static func check(certificateDER der: Data, expected: SuperDropID?) -> Verdict {
        guard let found = SuperDropCertificate.id(ofDER: der) else { return .noKey }
        if let expected, expected != found { return .wrongComputer(found: found) }
        return .accepted(found)
    }
}

/// A forward-only reader of DER (definite lengths, up to four length bytes).
struct DERReader {
    let bytes: [UInt8]
    var position = 0

    init(bytes: [UInt8]) { self.bytes = bytes }

    var isAtEnd: Bool { position >= bytes.count }
    var peekTag: UInt8? { position < bytes.count ? bytes[position] : nil }

    /// The next element's tag and content; moves past it.
    mutating func next() -> (tag: UInt8, content: [UInt8])? {
        guard position + 2 <= bytes.count else { return nil }
        let tag = bytes[position]
        var cursor = position + 1
        var count = Int(bytes[cursor])
        cursor += 1
        if count & 0x80 != 0 {
            let width = count & 0x7F
            guard width >= 1, width <= 4, cursor + width <= bytes.count else { return nil }
            count = 0
            for _ in 0..<width {
                count = (count << 8) | Int(bytes[cursor])
                cursor += 1
            }
        }
        guard count >= 0, cursor + count <= bytes.count else { return nil }
        position = cursor + count
        return (tag, Array(bytes[cursor..<(cursor + count)]))
    }

    mutating func skip() -> Bool { next() != nil }

    mutating func sequence() -> DERReader? {
        guard let element = next(), element.tag == 0x30 else { return nil }
        return DERReader(bytes: element.content)
    }

    mutating func object(tag: UInt8) -> [UInt8]? {
        guard let element = next(), element.tag == tag else { return nil }
        return element.content
    }
}
