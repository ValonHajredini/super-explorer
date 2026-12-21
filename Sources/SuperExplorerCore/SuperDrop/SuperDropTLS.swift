import CryptoKit
import Foundation
import Network
import Security

/// The private line between two computers (rule book §8): TCP, then TLS 1.3 and nothing older, ALPN `superdrop/1`, and a certificate on
/// BOTH sides — self-signed over the computer's own key (`SuperDropCertificate`). Nobody asks a certificate authority: what a computer is,
/// is its ID, and the ID is a hash of the key in the certificate. The one check — `SuperDropPeerCheck` — decides at the handshake.
///
/// The identity is made from the raw key, so the key never goes into the Keychain for this (a Keychain item would raise a question after
/// every rebuild of a development build).
public final class SuperDropTLS: @unchecked Sendable {  // immutable after init; the Security objects it holds are thread-safe
    public static let alpn = "superdrop/1"

    public enum SetupError: Error, Equatable, Sendable { case noKey, noCertificate, noIdentity }

    /// This computer's ID.
    public let id: SuperDropID
    private let identity: sec_identity_t
    /// For a test that builds the other side by hand.
    var testIdentity: sec_identity_t { identity }
    /// The checks run here, never on the main thread.
    private let queue = DispatchQueue(label: "app.superexplorer.superdrop.tls")

    public init(key: P256.Signing.PrivateKey) throws {
        guard let id = SuperDropID.make(publicKeyX963: key.publicKey.x963Representation) else { throw SetupError.noKey }
        self.id = id
        let certificateData = SuperDropCertificate.make(key: key)
        guard let certificate = SecCertificateCreateWithData(nil, certificateData as CFData) else { throw SetupError.noCertificate }
        // CryptoKit's x963 form of a private key is 04 ‖ X ‖ Y ‖ K, which is what SecKey wants for an EC key
        let attributes: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
        ]
        var error: Unmanaged<CFError>?
        guard let secKey = SecKeyCreateWithData(key.x963Representation as CFData, attributes as CFDictionary, &error) else {
            throw SetupError.noKey
        }
        guard let secIdentity = SecIdentityCreate(nil, certificate, secKey), let identity = sec_identity_create(secIdentity) else {
            throw SetupError.noIdentity
        }
        self.identity = identity
    }

    /// The parameters of a line.
    /// - Parameters:
    ///   - expecting: the ID the other end MUST show (the computer the person picked on the map). `nil` on the receiving side, which has
    ///     no ID to compare with and learns the sender's from its certificate (rule book §8.3).
    ///   - onRefused: told why a handshake was refused ("not the computer you picked", "no certificate", "wrong protocol"…); may be called
    ///     from any thread.
    public func parameters(expecting expected: SuperDropID?, onRefused: @escaping @Sendable (String) -> Void = { _ in }) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_add_tls_application_protocol(options, Self.alpn)
        sec_protocol_options_set_local_identity(options, identity)
        // both sides show a certificate: a listener asks for one, a client always answers a request
        sec_protocol_options_set_peer_authentication_required(options, true)
        sec_protocol_options_set_verify_block(
            options,
            { metadata, _, complete in
                let negotiated = sec_protocol_metadata_get_negotiated_protocol(metadata).map { String(cString: $0) }
                guard negotiated == Self.alpn else {
                    onRefused("wrong protocol")
                    return complete(false)
                }
                var leaf: Data?
                sec_protocol_metadata_access_peer_certificate_chain(metadata) { certificate in
                    if leaf == nil { leaf = SecCertificateCopyData(sec_certificate_copy_ref(certificate).takeRetainedValue()) as Data }
                }
                guard let leaf else {
                    onRefused("no certificate")
                    return complete(false)
                }
                switch SuperDropPeerCheck.check(certificateDER: leaf, expected: expected) {
                case .accepted: complete(true)
                case .wrongComputer(let found):
                    onRefused("wrong computer \(found.string)")
                    complete(false)
                case .noKey:
                    onRefused("no usable key")
                    complete(false)
                }
            }, queue)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        let parameters = NWParameters(tls: tls, tcp: tcp)
        parameters.includePeerToPeer = false
        return parameters
    }

    /// The ID the other end's certificate showed, read from an established connection (`nil` before the handshake is done).
    public static func peerID(of connection: NWConnection) -> SuperDropID? {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        var leaf: Data?
        sec_protocol_metadata_access_peer_certificate_chain(metadata.securityProtocolMetadata) { certificate in
            if leaf == nil { leaf = SecCertificateCopyData(sec_certificate_copy_ref(certificate).takeRetainedValue()) as Data }
        }
        return leaf.flatMap { SuperDropCertificate.id(ofDER: $0) }
    }

    /// NB16 (§14.12): the key (X9.63) the other end's certificate showed; its hash is `peerID(of:)`. The handshake proved the other computer owns it.
    public static func peerKey(of connection: NWConnection) -> [UInt8]? {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else { return nil }
        var leaf: Data?
        sec_protocol_metadata_access_peer_certificate_chain(metadata.securityProtocolMetadata) { certificate in
            if leaf == nil { leaf = SecCertificateCopyData(sec_certificate_copy_ref(certificate).takeRetainedValue()) as Data }
        }
        return leaf.flatMap { SuperDropCertificate.publicKeyX963(ofDER: $0) }.map { [UInt8]($0) }
    }
}
