import CryptoKit
import Foundation
import Testing

@testable import SuperExplorerCore

private func hex(_ text: String) -> [UInt8] { SuperDropHex.decode(text)! }
private func vectors() throws -> [String: Any] { try FrameSamples.load("passon.json") }
private func envelopeVectors() throws -> [[String: Any]] { try #require(try vectors()["envelopes"] as? [[String: Any]]) }
private func str(_ item: [String: Any], _ key: String) -> String { item[key] as! String }
private func int(_ item: [String: Any], _ key: String) -> Int { item[key] as! Int }

private func identity(_ item: [String: Any], _ key: String) throws -> P256.Signing.PrivateKey {
    try P256.Signing.PrivateKey(rawRepresentation: Data(hex(str(item, key))))
}

private func date(_ unix: Int) -> Date { Date(timeIntervalSince1970: Double(unix)) }

@Suite("NB16 · the sealed envelope against the independent Python vectors")
struct NB16_SuperDropPassOnEnvelopeTests {
    @Test func theConstantsAreTheSamplesConstants() throws {
        let c = try #require(try vectors()["constants"] as? [String: Any])
        #expect(int(c, "maxEnvelope") == SuperDropPassOn.maxEnvelopeBytes)
        #expect(int(c, "header") == SuperDropPassOn.headerBytes)
        #expect(int(c, "sealOverhead") == SuperDropPassOn.sealOverhead)
        #expect(int(c, "maxInner") == SuperDropPassOn.maxInnerBytes)
        #expect(int(c, "initialHops") == Int(SuperDropPassOn.initialHops))
        #expect(int(c, "lifetime") == SuperDropPassOn.lifetime)
        #expect(int(c, "skew") == SuperDropPassOn.skew)
        let domains = try #require(c["domains"] as? [String: String])
        #expect(String(decoding: SuperDropPassOn.sealDomain, as: UTF8.self) == domains["salt"])
        #expect(String(decoding: SuperDropPassOn.keyInfo, as: UTF8.self) == domains["key"])
        #expect(String(decoding: SuperDropPassOn.signDomain, as: UTF8.self) == domains["sig"])
        #expect(SuperDropPassOn.maxInnerBytes == 1930)
    }

    @Test func everyEnvelopeIsBuiltByteForByte() throws {
        for item in try envelopeVectors() {
            let sender = try identity(item, "senderIdentityScalar")
            let ephemeral = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(hex(str(item, "ephemeralScalar"))))
            let built = SuperDropPassOnMessage.make(
                type: UInt8(int(item, "type")), number: hex(str(item, "number")), hops: UInt8(int(item, "hops")), unsigned: hex(str(item, "unsigned")),
                sent: UInt32(int(item, "sent")), recipientToken: hex(str(item, "to")), recipientKey: hex(str(item, "recipientPublic")), identity: sender,
                signature: hex(str(item, "signature")), ephemeral: ephemeral)
            let envelope = try #require(try? built.get(), "\(str(item, "name"))")
            #expect(SuperDropHex.encode(envelope.bytes) == str(item, "envelope"), "\(str(item, "name"))")
            #expect(envelope.bytes.count == int(item, "envelopeLength"))
        }
    }

    @Test func theKeyScheduleGivesTheSamplesKeyAndNonce() throws {
        for item in try envelopeVectors() {
            let ephemeral = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(hex(str(item, "ephemeralScalar"))))
            let recipient = try P256.KeyAgreement.PublicKey(x963Representation: Data(hex(str(item, "recipientPublic"))))
            let secret = try ephemeral.sharedSecretFromKeyAgreement(with: recipient)
            #expect(SuperDropHex.encode(secret.withUnsafeBytes { Array($0) }) == str(item, "sharedX"))
            let m = try #require(SuperDropPassOnSeal.material(secret: secret, ephemeral: hex(str(item, "ephemeralPublic")), recipientKey: hex(str(item, "recipientPublic"))))
            #expect(SuperDropHex.encode(m.key.withUnsafeBytes { Array($0) }) == str(item, "key"))
            #expect(SuperDropHex.encode(Array(m.nonce.withUnsafeBytes { Array($0) })) == str(item, "nonce"))
        }
    }

    @Test func theRecipientOpensEveryVectorAndChecksTheSignature() throws {
        for item in try envelopeVectors() {
            let recipient = try identity(item, "recipientIdentityScalar")
            let envelope = try #require(try? SuperDropPassOnEnvelope.parse(hex(str(item, "envelope"))).get())
            let opened = try #require(
                try? SuperDropPassOnMessage.open(envelope, identity: recipient, now: date(int(item, "sent") + 5)).get(), "\(str(item, "name"))")
            #expect(SuperDropHex.encode(opened.unsigned) == str(item, "unsigned"))
            #expect(opened.sender.string == str(item, "senderID"))
            #expect(Int(opened.sent) == int(item, "sent"))
            #expect(SuperDropHex.encode(opened.number) == str(item, "number"))
        }
    }

    @Test func theQuestionAndTheAnswerParseWhatPythonWrote() throws {
        let items = try envelopeVectors()
        let q = try #require(items.first { str($0, "name") == "question" })
        let question = try #require(SuperDropPassOnQuestion.parse(unsigned: hex(str(q, "unsigned"))))
        #expect(question.name == "ANNA-MBP")
        #expect(question.text == "Report.pdf and 2 more")
        #expect(question.files == 3)
        #expect(question.totalBytes == 4_815_162_342)
        #expect(question.port == 45871)
        #expect(question.addresses.count == 2)
        #expect(question.addresses[0].bytes == [192, 168, 1, 20])
        #expect(question.addresses[1].bytes.count == 16)
        #expect(SuperDropHex.encode(question.reply) == "a0a1a2a3a4a5a6a7a8a9aaab")
        #expect(SuperDropHex.encode(question.unsigned()!) == str(q, "unsigned"))

        let a = try #require(items.first { str($0, "name") == "answer-accept" })
        let accept = try #require(SuperDropPassOnAnswer.parse(unsigned: hex(str(a, "unsigned"))))
        #expect(accept.verdict == .accept)
        #expect(accept.ticket == Array(0x50..<0x60))
        #expect(SuperDropHex.encode(accept.unsigned()!) == str(a, "unsigned"))
        for (name, verdict) in [("answer-decline", SuperDropPassOnAnswer.Verdict.decline), ("answer-no-road", .noRoad)] {
            let d = try #require(items.first { str($0, "name") == name })
            let parsed = try #require(SuperDropPassOnAnswer.parse(unsigned: hex(str(d, "unsigned"))))
            #expect(parsed.verdict == verdict)
            #expect(parsed.ticket == [UInt8](repeating: 0, count: 16))
        }
    }

    @Test func theLongestQuestionStaysFarInsideTheBound() throws {
        let item = try #require(try envelopeVectors().first { str($0, "name") == "question-longest" })
        #expect(int(item, "envelopeLength") <= SuperDropPassOn.maxEnvelopeBytes)
        let q = try #require(SuperDropPassOnQuestion.parse(unsigned: hex(str(item, "unsigned"))))
        #expect(q.text.utf8.count == SuperDropPassOnQuestion.maxTextBytes)
        #expect(q.name.utf8.count == SuperDropPassOnQuestion.maxNameBytes)
        #expect(q.addresses.count == SuperDropPassOnQuestion.maxAddresses)
    }

    @Test func aTooLongTextOrNameIsNotBuilt() {
        let key = Array(P256.Signing.PrivateKey().publicKey.x963Representation)
        var q = SuperDropPassOnQuestion(identityKey: key, sent: 1, reply: [UInt8](repeating: 0, count: 12), port: 1, addresses: [], files: 1, totalBytes: 1, text: "", name: "")
        q.text = String(repeating: "t", count: 121)
        #expect(q.unsigned() == nil)
        q.text = ""
        q.name = String(repeating: "n", count: 64)
        #expect(q.unsigned() == nil)
        q.name = ""
        q.addresses = Array(repeating: SuperDropPassOnAddress(bytes: [1, 2, 3, 4])!, count: 5)
        #expect(q.unsigned() == nil)
    }

    @Test func theInnerMessageBoundIsExact() throws {
        let recipient = P256.Signing.PrivateKey()
        let header = SuperDropPassOnHeader(type: 1, number: [UInt8](repeating: 1, count: 16), hops: 2, expiry: 100, recipient: [UInt8](repeating: 2, count: 12), sealedLength: 0)
        let atBound = SuperDropPassOnSeal.seal(inner: [UInt8](repeating: 7, count: SuperDropPassOn.maxInnerBytes), to: Array(recipient.publicKey.x963Representation), header: header)
        let envelope = try #require(try? atBound.get())
        #expect(envelope.bytes.count == SuperDropPassOn.maxEnvelopeBytes)
        let over = SuperDropPassOnSeal.seal(inner: [UInt8](repeating: 7, count: SuperDropPassOn.maxInnerBytes + 1), to: Array(recipient.publicKey.x963Representation), header: header)
        #expect(over == .failure(.tooLarge))
        #expect(SuperDropPassOnEnvelope.parse([UInt8](repeating: 0, count: SuperDropPassOn.maxEnvelopeBytes + 1)) == .failure(.tooLarge))
    }

    // MARK: tamper, wrong recipient, time

    private func question() throws -> (item: [String: Any], recipient: P256.Signing.PrivateKey, bytes: [UInt8]) {
        let item = try #require(try envelopeVectors().first { str($0, "name") == "question" })
        return (item, try identity(item, "recipientIdentityScalar"), hex(str(item, "envelope")))
    }

    @Test func aChangedByteOfTheAuthenticatedHeaderDoesNotOpen() throws {
        let (item, recipient, bytes) = try question()
        let now = date(int(item, "sent") + 5)
        // version, type, number (16), expiry (4), recipient token (12): every byte but the hops (index 18)
        for index in (0..<35) where index != 18 {
            var changed = bytes
            changed[index] ^= 0x01
            guard case .success(let envelope) = SuperDropPassOnEnvelope.parse(changed) else { continue }   // a bad version or type never gets as far
            let result = SuperDropPassOnMessage.open(envelope, identity: recipient, now: now)
            #expect({ if case .success = result { return false } else { return true } }(), "byte \(index)")
        }
    }

    @Test func aChangedByteOfTheSealedPartDoesNotOpen() throws {
        let (item, recipient, bytes) = try question()
        let now = date(int(item, "sent") + 5)
        for index in stride(from: SuperDropPassOn.headerBytes, to: bytes.count, by: 7) {
            var changed = bytes
            changed[index] ^= 0x80
            let envelope = try #require(try? SuperDropPassOnEnvelope.parse(changed).get())
            let result = SuperDropPassOnMessage.open(envelope, identity: recipient, now: now)
            #expect({ if case .success = result { return false } else { return true } }(), "byte \(index)")
        }
    }

    @Test func theHopsAreNotAuthenticatedSoARelayCanLowerThem() throws {
        let (item, recipient, bytes) = try question()
        let envelope = try #require(try? SuperDropPassOnEnvelope.parse(bytes).get())
        let once = try #require(envelope.passed())
        let twice = try #require(once.passed())
        #expect(twice.header.hops == 0)
        #expect(twice.passed() == nil)
        for e in [envelope, once, twice] {
            #expect((try? SuperDropPassOnMessage.open(e, identity: recipient, now: date(int(item, "sent") + 5)).get()) != nil)
        }
        // the vector the sample calls "after two passes" is the same envelope with the hops at 0
        let after = try #require((try vectors()["afterTwoPasses"]) as? [String: Any])
        #expect(SuperDropHex.encode(twice.bytes) == str(after, "envelope"))
    }

    @Test func aHopCountAboveTheStartIsMalformed() throws {
        var (_, _, bytes) = try question()
        bytes[18] = SuperDropPassOn.initialHops + 1
        #expect(SuperDropPassOnEnvelope.parse(bytes) == .failure(.malformed))
    }

    @Test func anotherComputerCannotOpenIt() throws {
        let (item, _, bytes) = try question()
        let envelope = try #require(try? SuperDropPassOnEnvelope.parse(bytes).get())
        let stranger = P256.Signing.PrivateKey()
        #expect(SuperDropPassOnMessage.open(envelope, identity: stranger, now: date(int(item, "sent") + 5)) == .failure(.decryptFailed))
    }

    @Test func theSenderThatSealedItIsNotTheOneInsideIfTheKeyIsAnother() throws {
        let (item, recipient, bytes) = try question()
        let envelope = try #require(try? SuperDropPassOnEnvelope.parse(bytes).get())
        let other = try #require(SuperDropID.make(publicKeyX963: P256.Signing.PrivateKey().publicKey.x963Representation))
        #expect(SuperDropPassOnMessage.open(envelope, identity: recipient, now: date(int(item, "sent") + 5), expectedSender: other) == .failure(.wrongSender))
    }

    @Test func aSignatureMadeByAnotherKeyIsRefused() throws {
        // the question names a key that hashes to the claimed sender, but the signature is made by someone else
        let (item, recipient, _) = try question()
        let wrong = P256.Signing.PrivateKey()
        let ephemeral = P256.KeyAgreement.PrivateKey()
        let envelope = try #require(
            try? SuperDropPassOnMessage.make(
                type: 1, number: hex(str(item, "number")), unsigned: hex(str(item, "unsigned")), sent: UInt32(int(item, "sent")), recipientToken: hex(str(item, "to")),
                recipientKey: hex(str(item, "recipientPublic")), identity: wrong, ephemeral: ephemeral
            ).get())
        #expect(SuperDropPassOnMessage.open(envelope, identity: recipient, now: date(int(item, "sent") + 5)) == .failure(.badSignature))
    }

    @Test func aSignatureForAnotherRecipientDoesNotCarryOver() throws {
        // seal the inner message of the vector to a second computer: the signature covers the first recipient's ID, so the second refuses it
        let (item, _, _) = try question()
        let sender = try identity(item, "senderIdentityScalar")
        let second = P256.Signing.PrivateKey()
        let first = try #require(SuperDropID.make(publicKeyX963: Data(hex(str(item, "recipientPublic")))))
        let sig = try sender.signature(for: SuperDropPassOnMessage.signedBytes(type: 1, number: hex(str(item, "number")), recipient: first, unsigned: hex(str(item, "unsigned"))))
        let envelope = try #require(
            try? SuperDropPassOnMessage.make(
                type: 1, number: hex(str(item, "number")), unsigned: hex(str(item, "unsigned")), sent: UInt32(int(item, "sent")), recipientToken: hex(str(item, "to")),
                recipientKey: Array(second.publicKey.x963Representation), identity: sender, signature: Array(sig.rawRepresentation)).get())
        #expect(SuperDropPassOnMessage.open(envelope, identity: second, now: date(int(item, "sent") + 5)) == .failure(.badSignature))
    }

    @Test func timeIsChecked() throws {
        let (item, recipient, bytes) = try question()
        let envelope = try #require(try? SuperDropPassOnEnvelope.parse(bytes).get())
        let sent = int(item, "sent")
        #expect((try? SuperDropPassOnMessage.open(envelope, identity: recipient, now: date(sent)).get()) != nil)
        #expect((try? SuperDropPassOnMessage.open(envelope, identity: recipient, now: date(sent + SuperDropPassOn.lifetime)).get()) != nil)
        #expect(SuperDropPassOnMessage.open(envelope, identity: recipient, now: date(sent + SuperDropPassOn.lifetime + 1)) == .failure(.expired))
        #expect((try? SuperDropPassOnMessage.open(envelope, identity: recipient, now: date(sent - SuperDropPassOn.skew)).get()) != nil)
        #expect(SuperDropPassOnMessage.open(envelope, identity: recipient, now: date(sent - SuperDropPassOn.skew - 1)) == .failure(.fromTheFuture))
    }

    @Test func anExpiryThatIsNotTheSentTimePlusTheLifeIsRefused() throws {
        // a sender that lies about the outer expiry (to outlive the 30 s) is refused by the receiver, which knows the true sent time
        let (item, recipient, _) = try question()
        let sender = try identity(item, "senderIdentityScalar")
        let ephemeral = P256.KeyAgreement.PrivateKey()
        var header = SuperDropPassOnHeader(
            type: 1, number: hex(str(item, "number")), hops: 2, expiry: UInt32(int(item, "sent") + 500), recipient: hex(str(item, "to")), sealedLength: 0)
        let first = try #require(SuperDropID.make(publicKeyX963: Data(hex(str(item, "recipientPublic")))))
        let unsigned = hex(str(item, "unsigned"))
        let sig = try sender.signature(for: SuperDropPassOnMessage.signedBytes(type: 1, number: header.number, recipient: first, unsigned: unsigned))
        header.sealedLength = 0
        let envelope = try #require(try? SuperDropPassOnSeal.seal(inner: unsigned + Array(sig.rawRepresentation), to: hex(str(item, "recipientPublic")), header: header, ephemeral: ephemeral).get())
        #expect(SuperDropPassOnMessage.open(envelope, identity: recipient, now: date(int(item, "sent") + 5)) == .failure(.malformed))
    }

    @Test func hostileBytesNeverTrap() throws {
        let (_, recipient, bytes) = try question()
        // every prefix, every length byte, a lot of noise: parse and open answer a Result, never crash
        for length in 0..<min(bytes.count, 400) { _ = SuperDropPassOnEnvelope.parse(Array(bytes.prefix(length))) }
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<200 {
            let noise = (0..<Int.random(in: 0..<600, using: &rng)).map { _ in UInt8.random(in: 0...255, using: &rng) }
            if case .success(let e) = SuperDropPassOnEnvelope.parse(noise) { _ = SuperDropPassOnMessage.open(e, identity: recipient, now: Date()) }
            _ = SuperDropPassOnQuestion.parse(unsigned: noise)
            _ = SuperDropPassOnAnswer.parse(unsigned: noise)
            _ = SuperDropWhoIsNear.parse(noise)
        }
        var bad = bytes
        bad[0] = 9
        #expect(SuperDropPassOnEnvelope.parse(bad) == .failure(.badVersion))
        bad = bytes
        bad[1] = 7
        #expect(SuperDropPassOnEnvelope.parse(bad) == .failure(.badType))
        bad = bytes
        bad[36] = bad[36] &+ 1   // the sealed length no longer fits the bytes
        #expect(SuperDropPassOnEnvelope.parse(bad) == .failure(.malformed))
    }
}
