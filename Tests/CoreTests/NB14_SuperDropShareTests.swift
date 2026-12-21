import CryptoKit
import Foundation
import Testing

@testable import SuperExplorerCore

private func hex(_ text: String) -> [UInt8] { SuperDropHex.decode(text)! }
private func id(_ text: String) -> SuperDropID { SuperDropID(bytes: hex(text))! }
private func keyBytes(_ key: SymmetricKey) -> [UInt8] { key.withUnsafeBytes { Array($0) } }

private func vectors() throws -> [String: Any] { try FrameSamples.load("share.json") }

private func handshakeVectors() throws -> [[String: Any]] { try #require(try vectors()["handshakes"] as? [[String: Any]]) }

private struct Vector {
    let name: String
    let identityI: P256.Signing.PrivateKey, identityR: P256.Signing.PrivateKey
    let ephemeralI: P256.KeyAgreement.PrivateKey, ephemeralR: P256.KeyAgreement.PrivateKey
    let idI: SuperDropID, idR: SuperDropID
    let initBody: [UInt8], respBody: [UInt8], secret: [UInt8]
    let keyI2R: [UInt8], keyR2I: [UInt8], transcript: [UInt8]

    init(_ item: [String: Any]) throws {
        name = item["name"] as! String
        let i = item["initiator"] as! [String: Any], r = item["responder"] as! [String: Any]
        identityI = try P256.Signing.PrivateKey(rawRepresentation: Data(hex(i["identityScalar"] as! String)))
        identityR = try P256.Signing.PrivateKey(rawRepresentation: Data(hex(r["identityScalar"] as! String)))
        ephemeralI = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(hex(i["ephemeralScalar"] as! String)))
        ephemeralR = try P256.KeyAgreement.PrivateKey(rawRepresentation: Data(hex(r["ephemeralScalar"] as! String)))
        idI = id(i["id"] as! String)
        idR = id(r["id"] as! String)
        initBody = hex(item["initBody"] as! String)
        respBody = hex(item["respBody"] as! String)
        secret = hex(item["sharedSecret"] as! String)
        keyI2R = hex(item["keyInitiatorToResponder"] as! String)
        keyR2I = hex(item["keyResponderToInitiator"] as! String)
        transcript = hex(item["transcriptHash"] as! String)
    }

    var keys: SuperDropShareKeys {
        SuperDropShareHandshake.deriveKeys(sharedSecret: secret, initiatorBody: initBody, responderBody: respBody)
    }
}

@Suite("NB14 · the channel: handshake, key schedule and sealed frames (the samples both apps run)")
struct NB14_SuperDropShareChannelTests {
    @Test func theDomainsAreTheSamplesDomains() throws {
        let domains = try #require(try vectors()["domains"] as? [String: String])
        #expect(String(decoding: SuperDropShareDomain.initiatorSigned, as: UTF8.self) == domains["init"])
        #expect(String(decoding: SuperDropShareDomain.responderSigned, as: UTF8.self) == domains["resp"])
        #expect(String(decoding: SuperDropShareDomain.transcript, as: UTF8.self) == domains["transcript"])
        #expect(String(decoding: SuperDropShareDomain.toResponder, as: UTF8.self) == domains["i2r"])
        #expect(String(decoding: SuperDropShareDomain.toInitiator, as: UTF8.self) == domains["r2i"])
    }

    @Test func theKeyScheduleIsTheSamples() throws {
        for item in try handshakeVectors() {
            let v = try Vector(item)
            // the IDs are the hash of the keys, as the samples say
            #expect(SuperDropID.make(publicKeyX963: v.identityI.publicKey.x963Representation) == v.idI, "\(v.name)")
            // ECDH from the scalars gives the sample's secret
            let secret = try v.ephemeralI.sharedSecretFromKeyAgreement(with: v.ephemeralR.publicKey)
            #expect(SuperDropShareHandshake.secretBytes(secret) == v.secret, "\(v.name)")
            let keys = v.keys
            #expect(keyBytes(keys.toResponder) == v.keyI2R, "\(v.name)")
            #expect(keyBytes(keys.toInitiator) == v.keyR2I, "\(v.name)")
            #expect(keys.transcriptHash == v.transcript, "\(v.name)")
            #expect(keyBytes(keys.toResponder) != keyBytes(keys.toInitiator))
        }
    }

    @Test func theSamplesHandshakeBodiesAreAccepted() throws {
        for item in try handshakeVectors() {
            let v = try Vector(item)
            // the responder reads the sample's init body (an ECDSA signature made by independent code) and answers with keys from its own body
            let responder = SuperDropShareResponder(identity: v.identityR, isAllowed: { $0 == v.idI }, ephemeral: v.ephemeralR)
            let answer = try responder.accept(initiatorBody: v.initBody)
            #expect(answer.initiator == v.idI, "\(v.name)")
            let expected = SuperDropShareHandshake.deriveKeys(sharedSecret: v.secret, initiatorBody: v.initBody, responderBody: answer.body)
            #expect(keyBytes(answer.keys.toResponder) == keyBytes(expected.toResponder), "\(v.name)")
            // the initiator reads the sample's response body: its signature is valid, so the channel is up
            let initiator = SuperDropShareInitiator(identity: v.identityI, expected: v.idR, ephemeral: v.ephemeralI)
            _ = try initiator.makeBody()
            _ = try initiator.finish(responderBody: v.respBody)
        }
    }

    @Test func aSampleSignatureIsCheckedAgainstTheKeyAndWhatItSigned() throws {
        let v = try Vector(try handshakeVectors()[0])
        // flip one byte of the signature, of the ephemeral key, of the identity key: refused each time
        for index in [1 + 3, 1 + 65 + 9, 1 + 130 + 5] {
            var body = v.initBody
            body[index] ^= 0x01
            let responder = SuperDropShareResponder(identity: v.identityR, isAllowed: { _ in true }, ephemeral: v.ephemeralR)
            #expect(throws: SuperDropShareError.self) { _ = try responder.accept(initiatorBody: body) }
        }
        // the initiator's signature names the responder: another responder refuses it
        let stranger = SuperDropShareResponder(identity: P256.Signing.PrivateKey(), isAllowed: { _ in true })
        #expect(throws: SuperDropShareError.badSignature) { _ = try stranger.accept(initiatorBody: v.initBody) }
        // a wrong version
        var versioned = v.initBody
        versioned[0] = 2
        let responder = SuperDropShareResponder(identity: v.identityR, isAllowed: { _ in true }, ephemeral: v.ephemeralR)
        #expect(throws: SuperDropShareError.badVersion) { _ = try responder.accept(initiatorBody: versioned) }
        #expect(throws: SuperDropShareError.badFrame) { _ = try responder.accept(initiatorBody: Array(v.initBody.dropLast())) }
    }

    @Test func aWrongIdentityEndsTheHandshakeAtOnce() throws {
        let v = try Vector(try handshakeVectors()[0])
        // the initiator expected another computer than the one that answered
        let initiator = SuperDropShareInitiator(identity: v.identityI, expected: id("00112233445566778899aabbccddeeff00112233"), ephemeral: v.ephemeralI)
        _ = try initiator.makeBody()
        #expect(throws: SuperDropShareError.wrongComputer) { _ = try initiator.finish(responderBody: v.respBody) }
        // the responder does not trust the initiator
        let responder = SuperDropShareResponder(identity: v.identityR, isAllowed: { _ in false }, ephemeral: v.ephemeralR)
        #expect(throws: SuperDropShareError.notTrusted) { _ = try responder.accept(initiatorBody: v.initBody) }
    }

    @Test func everySealedFrameIsTheSamples() throws {
        let v = try Vector(try handshakeVectors()[0])
        let list = try #require(try vectors()["sealed"] as? [[String: Any]])
        #expect(list.count >= 5)
        for item in list {
            let toResponder = (item["direction"] as! String) == "initiatorToResponder"
            let counter = UInt64(item["counter"] as! Int)
            let plain = hex(item["plaintext"] as! String)
            let sealer = SuperDropShareSealer(
                side: toResponder ? .initiator : .responder, keys: v.keys, sendCounter: counter, receiveCounter: counter)
            let frame = SuperDropShareFrame.encode(type: SuperDropShareFrame.typeSealed, body: try sealer.seal(plain))
            #expect(SuperDropHex.encode(Array(frame)) == (item["frame"] as! String))
            // the other side opens it at the same counter
            let other = SuperDropShareSealer(side: toResponder ? .responder : .initiator, keys: v.keys, receiveCounter: counter)
            var reader = SuperDropShareFrameReader()
            reader.append(Array(frame))
            let read = try #require(try reader.next())
            #expect(read.type == SuperDropShareFrame.typeSealed)
            #expect(try other.open(read.body) == plain)
        }
    }

    @Test func aFrameIsReadFromAnyChunking() throws {
        let v = try Vector(try handshakeVectors()[0])
        let first = SuperDropShareFrame.encode(type: SuperDropShareFrame.typeInit, body: v.initBody)
        let second = SuperDropShareFrame.encode(type: SuperDropShareFrame.typeResponse, body: v.respBody)
        let all = Array(first) + Array(second)
        for chunk in [1, 2, 3, 7, 20, 64, 195, 500] {
            var reader = SuperDropShareFrameReader()
            var frames: [SuperDropShareFrameReader.Frame] = []
            for start in stride(from: 0, to: all.count, by: chunk) {
                reader.append(Array(all[start..<min(start + chunk, all.count)]))
                while let frame = try reader.next() { frames.append(frame) }
            }
            #expect(frames.count == 2, "chunk \(chunk)")
            #expect(frames.first?.body == v.initBody && frames.last?.body == v.respBody)
            #expect(reader.buffered == 0)
        }
        // the sample's frames are what the sample says
        let item = try handshakeVectors()[0]
        #expect(SuperDropHex.encode(Array(first)) == (item["initFrame"] as! String))
        #expect(SuperDropHex.encode(Array(second)) == (item["respFrame"] as! String))
    }

    @Test func badFramesEndTheChannel() throws {
        var zero = SuperDropShareFrameReader()
        zero.append([0, 0, 0, 0])
        #expect(throws: SuperDropShareError.badFrame) { _ = try zero.next() }
        var huge = SuperDropShareFrameReader()
        huge.append([0, 1, 0, 0, 3])  // 65,536 bytes announced
        #expect(throws: SuperDropShareError.frameTooLarge) { _ = try huge.next() }
        var type = SuperDropShareFrameReader()
        type.append([0, 0, 0, 2, 9, 0])
        #expect(throws: SuperDropShareError.badFrame) { _ = try type.next() }
        var partial = SuperDropShareFrameReader()
        partial.append([0, 0, 0, 5, 3, 1, 2])
        #expect(try partial.next() == nil)  // waits for the rest, never reads past it
    }

    @Test func tamperReplayReorderAndTruncationAreRefused() throws {
        let v = try Vector(try handshakeVectors()[0])
        func pair() -> (SuperDropShareSealer, SuperDropShareSealer) {
            (SuperDropShareSealer(side: .initiator, keys: v.keys), SuperDropShareSealer(side: .responder, keys: v.keys))
        }
        let plain = Array("{\"t\":\"wifiack\"}".utf8)
        // tamper: every byte of the sealed body
        do {
            let (a, _) = pair()
            let body = try a.seal(plain)
            for index in body.indices {
                let (_, b) = pair()
                var bad = body
                bad[index] ^= 0x80
                #expect(throws: SuperDropShareError.decryptFailed) { _ = try b.open(bad) }
            }
        }
        // truncation, extension, nothing
        do {
            let (a, b) = pair()
            let body = try a.seal(plain)
            #expect(throws: SuperDropShareError.decryptFailed) { _ = try b.open(Array(body.dropLast())) }
            #expect(throws: SuperDropShareError.decryptFailed) { _ = try b.open(body + [0]) }
            #expect(throws: SuperDropShareError.decryptFailed) { _ = try b.open([]) }
            #expect(try b.open(body) == plain)  // a failure did not move the counter
        }
        // replay
        do {
            let (a, b) = pair()
            let body = try a.seal(plain)
            #expect(try b.open(body) == plain)
            #expect(throws: SuperDropShareError.decryptFailed) { _ = try b.open(body) }
        }
        // reorder and drop
        do {
            let (a, b) = pair()
            let first = try a.seal(plain), second = try a.seal(plain)
            #expect(throws: SuperDropShareError.decryptFailed) { _ = try b.open(second) }
            #expect(try b.open(first) == plain)
            #expect(try b.open(second) == plain)
        }
        // the wrong direction: a frame a side sealed is not one it can open
        do {
            let (a, _) = pair()
            let own = try a.seal(plain)
            let again = SuperDropShareSealer(side: .initiator, keys: v.keys)
            #expect(throws: SuperDropShareError.decryptFailed) { _ = try again.open(own) }
        }
        // one frame is too big to seal
        do {
            let (a, _) = pair()
            #expect(throws: SuperDropShareError.frameTooLarge) { _ = try a.seal([UInt8](repeating: 0, count: SuperDropShareFrame.maxBody)) }
        }
    }

    @Test func aComputerNobodyProvedGetsNoRoomAndNoAnswer() throws {
        let key = P256.Signing.PrivateKey()
        // writes before the handshake are capped: a stream of garbage is cut off, never kept
        let joiner = SuperDropShareChannel(responding: key, isAllowed: { _ in true })
        #expect(throws: SuperDropShareError.frameTooLarge) {
            var announce: [UInt8] = [0, 0, 0x3e, 0x80, 1]  // a 16,000-byte handshake frame is announced, then it trickles in
            announce += [UInt8](repeating: 0, count: 15)
            _ = try joiner.receive(announce)
            for _ in 0..<64 { _ = try joiner.receive([UInt8](repeating: 0, count: 20)) }
        }
        // and after it failed it answers nothing and keeps nothing
        #expect(throws: SuperDropShareError.self) { _ = try joiner.receive([0, 0, 0, 1, 1]) }
        // one over-long frame announced before the handshake is refused too
        let other = SuperDropShareChannel(responding: key, isAllowed: { _ in true })
        #expect(throws: SuperDropShareError.frameTooLarge) { _ = try other.receive([0, 0, 0x50, 0, 1]) }
        // an untrusted computer with a valid handshake is answered with nothing at all
        let sharerKey = P256.Signing.PrivateKey()
        let joinerID = SuperDropID.make(publicKeyX963: key.publicKey.x963Representation)!
        let strangerSharer = SuperDropShareChannel(initiating: sharerKey, expecting: joinerID)
        let guarded = SuperDropShareChannel(responding: key, isAllowed: { _ in false })
        var answered = false
        for frame in try strangerSharer.start() {
            do { let out = try guarded.receive(Array(frame)); answered = !out.frames.isEmpty } catch { answered = false }
        }
        #expect(!answered)
    }

    @Test func aWholeChannelBetweenTwoComputers() throws {
        let sharerKey = P256.Signing.PrivateKey(), joinerKey = P256.Signing.PrivateKey()
        let sharerID = SuperDropID.make(publicKeyX963: sharerKey.publicKey.x963Representation)!
        let joinerID = SuperDropID.make(publicKeyX963: joinerKey.publicKey.x963Representation)!
        let sharer = SuperDropShareChannel(initiating: sharerKey, expecting: joinerID)
        let joiner = SuperDropShareChannel(responding: joinerKey, isAllowed: { $0 == sharerID })
        let hello = try sharer.start()
        #expect(try joiner.start().isEmpty)
        var toSharer: [UInt8] = []
        for frame in hello {
            let out = try joiner.receive(Array(frame))
            #expect(out.established == sharerID)
            toSharer += out.frames.flatMap { Array($0) }
        }
        let up = try sharer.receive(toSharer)
        #expect(up.established == joinerID)
        #expect(sharer.isEstablished && joiner.isEstablished)
        let message = Array("{\"t\":\"wifiack\"}".utf8)
        let got = try joiner.receive(Array(try sharer.send(message)))
        #expect(got.plain == [message])
        let back = try sharer.receive(Array(try joiner.send(message + [1])))
        #expect(back.plain == [message + [1]])
        // a hello after the handshake is out of turn and ends the channel for good
        #expect(throws: SuperDropShareError.outOfTurn) { _ = try joiner.receive(Array(hello[0])) }
        #expect(joiner.failure == .outOfTurn && !joiner.isEstablished)
        #expect(throws: SuperDropShareError.outOfTurn) { _ = try joiner.send(message) }
        #expect(throws: SuperDropShareError.outOfTurn) { _ = try joiner.receive([0]) }
    }

    @Test func aChannelToTheWrongComputerEndsAtOnce() throws {
        let sharerKey = P256.Signing.PrivateKey(), joinerKey = P256.Signing.PrivateKey(), someoneElse = P256.Signing.PrivateKey()
        let sharerID = SuperDropID.make(publicKeyX963: sharerKey.publicKey.x963Representation)!
        let expected = SuperDropID.make(publicKeyX963: joinerKey.publicKey.x963Representation)!
        let elseID = SuperDropID.make(publicKeyX963: someoneElse.publicKey.x963Representation)!
        // somebody else's computer, asked by the sharer's hello that names ANOTHER computer: it cannot even answer
        let sharer = SuperDropShareChannel(initiating: sharerKey, expecting: expected)
        let impostor = SuperDropShareChannel(responding: someoneElse, isAllowed: { $0 == sharerID })
        #expect(throws: SuperDropShareError.badSignature) { _ = try impostor.receive(Array(try sharer.start()[0])) }
        // an impostor that answers anyway (it was asked by a hello that named it): the sharer, who expects the other ID, ends at once
        let hello = SuperDropShareChannel(initiating: sharerKey, expecting: elseID)
        let impostor2 = SuperDropShareChannel(responding: someoneElse, isAllowed: { $0 == sharerID })
        let answer = try impostor2.receive(Array(try hello.start()[0]))
        let sharer2 = SuperDropShareChannel(initiating: sharerKey, expecting: expected, ephemeral: P256.KeyAgreement.PrivateKey())
        _ = try sharer2.start()
        // (the answer belongs to another channel, so it fails the ID check first or the signature: either way, closed for good)
        #expect(throws: SuperDropShareError.self) { _ = try sharer2.receive(answer.frames.flatMap { Array($0) }) }
        #expect(sharer2.failure != nil && !sharer2.isEstablished)
        // the same, with an answer whose own signature is good: only the ID differs
        let direct = SuperDropShareInitiator(identity: sharerKey, expected: elseID)
        let body = try direct.makeBody()
        let lying = SuperDropShareResponder(identity: someoneElse, isAllowed: { _ in true })
        let good = try lying.accept(initiatorBody: body)
        let wrong = SuperDropShareInitiator(identity: sharerKey, expected: expected)
        _ = try wrong.makeBody()
        #expect(throws: SuperDropShareError.wrongComputer) { _ = try wrong.finish(responderBody: good.body) }
    }

    @Test func nothingInTheClearButFrameLengths() throws {
        let sharerKey = P256.Signing.PrivateKey(), joinerKey = P256.Signing.PrivateKey()
        let sharerID = SuperDropID.make(publicKeyX963: sharerKey.publicKey.x963Representation)!
        let joinerID = SuperDropID.make(publicKeyX963: joinerKey.publicKey.x963Representation)!
        let sharer = SuperDropShareChannel(initiating: sharerKey, expecting: joinerID)
        let joiner = SuperDropShareChannel(responding: joinerKey, isAllowed: { $0 == sharerID })
        let hello = try sharer.start()
        let answer = try joiner.receive(Array(hello[0]))
        _ = try sharer.receive(answer.frames.flatMap { Array($0) })
        let secret = "correct horse battery"
        let wire = Array(try sharer.send(Array(secret.utf8)))
        let text = String(decoding: wire, as: UTF8.self)
        #expect(!text.contains("correct"))
        #expect(wire.count == 4 + 1 + secret.utf8.count + 16)
    }
}

@Suite("NB14 · what travels, and what a name and a password may be")
struct NB14_SuperDropShareMessageTests {
    @Test func theWifiMessagesAreTheSamples() throws {
        let list = try #require(try vectors()["wifiMessages"] as? [[String: Any]])
        #expect(list.count == 4)
        for item in list {
            let bytes = hex(item["message"] as! String)
            let password = item["password"] as! String
            guard case .success(.secret(let payload)) = SuperDropShareMessages.decode(bytes) else {
                Issue.record("did not decode \(item["ssid"]!)")
                continue
            }
            #expect(payload.offer.ssid == (item["ssid"] as! String))
            #expect(payload.offer.security.rawValue == (item["security"] as! String))
            #expect(payload.offer.portal == (item["portal"] as! Bool))
            #expect(payload.secret.withBytes { $0 } == Array(password.utf8))
            #expect(SuperDropShareMessages.encode(.secret(payload)) == bytes)
        }
    }

    @Test func theControlMessagesRoundTrip() throws {
        let offer = SuperDropWifiOffer(ssid: "Home \"Fixture\" \\ é", security: .personal, portal: true)
        let all: [SuperDropSharePlain] = [
            .offer(offer), .offer(SuperDropWifiOffer(ssid: "Open-Fixture", security: .open)), .ack, .joined(nil), .joined(.wrongPassword),
            .joined(.notFound), .joined(.outOfRange), .joined(.failed), .joined(.refused),
            .pair(.pair(commit: String(repeating: "ab", count: 32))), .pair(.pairNonce(nonce: String(repeating: "cd", count: 32))),
            .pair(.pairOpen(nonce: String(repeating: "ef", count: 32))), .pair(.pairMatch(ok: true)), .pair(.pairMatch(ok: false)),
        ]
        for message in all {
            let bytes = SuperDropShareMessages.encode(message)
            #expect(try SuperDropShareMessages.decode(bytes).get() == message)
        }
        // the sample's offer plaintext is what we write (same members, same order)
        let list = try #require(try vectors()["sealed"] as? [[String: Any]])
        let sample = hex(list[0]["plaintext"] as! String)
        #expect(SuperDropShareMessages.encode(.offer(SuperDropWifiOffer(ssid: "Home-Fixture", security: .personal))) == sample)
        #expect(SuperDropShareMessages.encode(.ack) == hex(list[3]["plaintext"] as! String))
    }

    @Test func nonsenseIsRefused() {
        let bad: [[UInt8]] = [
            [], [0x02], Array("[]".utf8), Array("{}".utf8), Array("{\"t\":\"nope\"}".utf8), Array("{\"t\":\"wifioffer\",\"v\":2,\"ssid\":\"a\",\"sec\":\"personal\"}".utf8),
            Array("{\"t\":\"wifioffer\",\"v\":1,\"ssid\":\"a\",\"sec\":\"wep\"}".utf8), Array("{\"t\":\"wifijoined\"}".utf8),
            [0x01], [0x01, 1, 0, 3, 65, 66], [0x01, 7, 0, 0, 0, 0], [0x01, 1, 2, 0, 0, 0],  // truncated, bad security, reserved flag
            [0x01, 1, 0, 1, 65, 0, 5, 1, 2],  // password shorter than its length says
            [0x01, 1, 0, 1, 65, 0, 1, 1, 2, 3],  // longer
        ]
        for bytes in bad { #expect(throws: SuperDropShareError.badMessage) { _ = try SuperDropShareMessages.decode(bytes).get() } }
    }

    @Test func theSecurityOfANetworkIsWhatTheSamplesSay() throws {
        let list = try #require(try vectors()["securityCases"] as? [[String: Any]])
        for item in list {
            let raw = item["cwSecurity"] as! Int
            #expect(SuperDropWifiKind.classify(cwSecurity: raw).rawValue == (item["kind"] as! String), "CWSecurity \(raw)")
        }
        #expect(SuperDropWifiKind.classify(cwSecurity: -3) == .unknown)
        #expect(SuperDropShareRules.plan(for: .open) == .share(.open))
        #expect(SuperDropShareRules.plan(for: .personal) == .share(.personal))
        #expect(SuperDropShareRules.plan(for: .enterprise) == .refuse(.enterprise))
        #expect(SuperDropShareRules.plan(for: .unsupported) == .refuse(.unsupported))
        #expect(SuperDropShareRules.plan(for: .unknown) == .choose)
        #expect(SuperDropShareText.enterprise == "This Wi-Fi uses a personal login, so it can’t be shared.")
    }

    @Test func theShapeOfAPasswordAndANameIsWhatTheSamplesSay() throws {
        for item in try #require(try vectors()["passwordCases"] as? [[String: Any]]) {
            let password = item["password"] as! String
            #expect((SuperDropShareRules.passwordProblem(password) == nil) == (item["ok"] as! Bool), "\(password.utf8.count) bytes \(String(describing: SuperDropShareRules.passwordProblem(password)))")
        }
        for item in try #require(try vectors()["ssidCases"] as? [[String: Any]]) {
            let ssid = item["ssid"] as! String
            #expect((SuperDropShareRules.ssidProblem(ssid) == nil) == (item["ok"] as! Bool), "\(ssid.utf8.count) bytes")
        }
        #expect(SuperDropShareRules.passwordProblem("short") == .tooShort)
        #expect(SuperDropShareRules.passwordProblem(String(repeating: "x", count: 64)) == .tooLong)
        #expect(SuperDropShareRules.passwordProblem("") == .empty)
        #expect(SuperDropShareRules.passwordProblem("tab\tbad-password") == .badCharacters)
        #expect(SuperDropShareRules.ssidProblem("") == .empty)
    }

    @Test func aPasswordIsNeverInAnythingThatPrintsOrLogs() throws {
        let password = "hunter2-correct-horse"
        let secret = SuperDropWifiSecret(password)
        let offer = SuperDropWifiOffer(ssid: "Home-Fixture", security: .personal)
        let payload = SuperDropWifiPayload(offer: offer, secret: secret)
        let me = id("2aa460ebe362be59d326eb9c9c0e6b881a2209eb"), peer = id("c8785f49a005f0a2cdb83cf6cafae48d3fb55095")
        var machine = SuperDropShareMachine(sharing: offer, secret: secret, me: me, peer: peer)
        _ = machine.handle(.start)
        var printed: [String] = []
        func everyWay(_ value: Any) {
            printed.append(String(describing: value))
            printed.append(String(reflecting: value))
            var dumped = ""
            dump(value, to: &dumped)
            printed.append(dumped)
            printed.append("\(value)")
        }
        everyWay(secret)
        everyWay(payload)
        everyWay(SuperDropSharePlain.secret(payload))
        everyWay(SuperDropShareMachine.Action.join(payload))
        everyWay(SuperDropShareMachine.Event.received(.secret(payload)))
        everyWay(machine)
        everyWay(SuperDropShareOutcome(.joinFailed(.wrongPassword)))
        everyWay(SuperDropShareOutcome(.sentUnconfirmed))
        for error in [
            SuperDropShareError.badFrame, .frameTooLarge, .badVersion, .badKey, .badSignature, .wrongComputer, .notTrusted, .outOfTurn,
            .decryptFailed, .exhausted, .closed, .badMessage,
        ] {
            everyWay(error)
            printed.append(error.localizedDescription)
            printed.append((error as NSError).description)
        }
        for text in printed { #expect(!text.contains(password), "a password appears in: \(text.prefix(80))") }
        // the sealed bytes of the message are no text either
        let sealed = SuperDropShareMessages.encode(.secret(payload))
        #expect(sealed.count > password.utf8.count)  // the one place it is written
        // wiping takes it away from the holder
        secret.wipe()
        #expect(secret.isEmpty)
        #expect(secret.withBytes { $0 }.isEmpty)
    }
}

// MARK: the machine

private final class Duo {
    var sharer: SuperDropShareMachine
    var joiner: SuperDropShareMachine
    var toJoiner: [SuperDropSharePlain] = []
    var toSharer: [SuperDropSharePlain] = []
    var sharerWrote: [SuperDropSharePlain] = []
    var sharerOutcome: SuperDropShareOutcome?
    var joinerOutcome: SuperDropShareOutcome?
    var sharerCode: String?
    var joinerCode: String?
    var shownOffer: SuperDropWifiOffer?
    var joinRequests: [SuperDropWifiPayload] = []
    var tamper: ((SuperDropSharePlain) -> SuperDropSharePlain)?
    let secret: SuperDropWifiSecret

    init(
        offer: SuperDropWifiOffer = SuperDropWifiOffer(ssid: "Home-Fixture", security: .personal), password: String = "correct horse battery",
        sharerNonce: [UInt8] = SuperDropPairCode.randomNonce(), joinerNonce: [UInt8] = SuperDropPairCode.randomNonce()
    ) {
        let a = id("2aa460ebe362be59d326eb9c9c0e6b881a2209eb"), b = id("c8785f49a005f0a2cdb83cf6cafae48d3fb55095")
        secret = SuperDropWifiSecret(password)
        sharer = SuperDropShareMachine(sharing: offer, secret: secret, me: a, peer: b, nonce: sharerNonce)
        joiner = SuperDropShareMachine(joiningAs: b, peer: a, nonce: joinerNonce)
    }

    private func wire(_ message: SuperDropSharePlain) -> SuperDropSharePlain {
        // every message goes through its bytes, so the two sides never share an object
        let sent = tamper?(message) ?? message
        return try! SuperDropShareMessages.decode(SuperDropShareMessages.encode(sent)).get()
    }

    func apply(_ actions: [SuperDropShareMachine.Action], sharerSide: Bool) {
        for action in actions {
            switch action {
            case .send(let message):
                if sharerSide {
                    sharerWrote.append(message)
                    toJoiner.append(wire(message))
                } else {
                    toSharer.append(try! SuperDropShareMessages.decode(SuperDropShareMessages.encode(message)).get())
                }
            case .showOffer(let offer): shownOffer = offer
            case .showCode(let code): if sharerSide { sharerCode = code } else { joinerCode = code }
            case .join(let payload): joinRequests.append(payload)
            case .finish(let outcome): if sharerSide { sharerOutcome = outcome } else { joinerOutcome = outcome }
            }
        }
    }

    func start() { apply(sharer.handle(.start), sharerSide: true); drain() }

    func drain() {
        while !toJoiner.isEmpty || !toSharer.isEmpty {
            if !toJoiner.isEmpty { apply(joiner.handle(.received(toJoiner.removeFirst())), sharerSide: false) }
            if !toSharer.isEmpty { apply(sharer.handle(.received(toSharer.removeFirst())), sharerSide: true) }
        }
    }

    func pressSharer(_ ok: Bool) { apply(sharer.handle(.press(ok)), sharerSide: true); drain() }
    func pressJoiner(_ ok: Bool) { apply(joiner.handle(.press(ok)), sharerSide: false); drain() }
    var secretWasWritten: Bool { sharerWrote.contains { if case .secret = $0 { true } else { false } } }
}

@Suite("NB14 · one share as a machine: the password only after both pressed")
struct NB14_SuperDropShareMachineTests {
    @Test func theHappyWayEndToEnd() throws {
        let duo = Duo()
        duo.start()
        #expect(duo.sharerCode != nil && duo.sharerCode == duo.joinerCode)
        #expect(duo.shownOffer == SuperDropWifiOffer(ssid: "Home-Fixture", security: .personal))
        #expect(!duo.secretWasWritten)  // the code is up, nobody has pressed
        duo.pressJoiner(true)
        #expect(!duo.secretWasWritten)  // one press is not both
        duo.pressSharer(true)
        #expect(duo.secretWasWritten)
        let request = try #require(duo.joinRequests.first)
        #expect(request.offer.ssid == "Home-Fixture")
        #expect(request.secret.withBytes { $0 } == Array("correct horse battery".utf8))
        #expect(duo.secret.isEmpty)  // the sharer's copy is wiped on the acknowledgement
        #expect(duo.sharerOutcome == nil)
        duo.apply(duo.joiner.handle(.joinResult(nil)), sharerSide: false)
        duo.drain()
        #expect(duo.joinerOutcome == SuperDropShareOutcome(.joined))
        #expect(duo.sharerOutcome == SuperDropShareOutcome(.joined))
        #expect(duo.sharerOutcome?.passwordSent == true)
        #expect(request.secret.isEmpty)  // the joiner's copy too
    }

    @Test func theSharerMayPressFirst() throws {
        let duo = Duo()
        duo.start()
        duo.pressSharer(true)
        #expect(!duo.secretWasWritten)
        duo.pressJoiner(true)
        #expect(duo.secretWasWritten)
        #expect(duo.joinRequests.count == 1)
    }

    @Test func theCodeIsNB7sCodeForTheSameInputs() throws {
        let item = try #require(try vectors()["pairing"] as? [String: Any])
        let duo = Duo(sharerNonce: hex(item["nonceInitiator"] as! String), joinerNonce: hex(item["nonceResponder"] as! String))
        // the samples' two IDs are the main handshake's (the sharer is the initiator)
        #expect((item["initiatorIDHex"] as! String) == "2aa460ebe362be59d326eb9c9c0e6b881a2209eb")
        duo.start()
        #expect(duo.sharerCode == (item["display"] as! String))
        #expect(duo.joinerCode == (item["display"] as! String))
        let value = SuperDropPairCode.code(
            initiator: id(item["initiatorIDHex"] as! String), responder: id(item["responderIDHex"] as! String),
            nonceInitiator: hex(item["nonceInitiator"] as! String), nonceResponder: hex(item["nonceResponder"] as! String))
        #expect(SuperDropPairCode.display(value) == duo.sharerCode)
        #expect(SuperDropHex.encode(SuperDropPairCode.commitment(initiator: id(item["initiatorIDHex"] as! String), responder: id(item["responderIDHex"] as! String), nonce: hex(item["nonceInitiator"] as! String))) == (item["commitment"] as! String))
    }

    @Test func notNowSendsNothing() throws {
        let duo = Duo()
        duo.start()
        duo.pressJoiner(false)
        #expect(duo.joinerOutcome == SuperDropShareOutcome(.notSent(.declinedByMe)))
        #expect(duo.sharerOutcome == SuperDropShareOutcome(.notSent(.declinedByThem)))
        #expect(duo.sharerOutcome?.passwordSent == false && duo.joinerOutcome?.passwordSent == false)
        #expect(!duo.secretWasWritten)
        // even a press of "They match" afterwards does nothing
        duo.pressSharer(true)
        #expect(!duo.secretWasWritten)
        #expect(duo.secret.isEmpty)  // the share is over: the sharer's copy is wiped, not just unsent
    }

    @Test func theSharerCancellingAtTheCodeSendsNothing() throws {
        let duo = Duo()
        duo.start()
        duo.pressJoiner(true)
        duo.pressSharer(false)
        #expect(duo.sharerOutcome == SuperDropShareOutcome(.notSent(.declinedByMe)))
        #expect(duo.joinerOutcome == SuperDropShareOutcome(.notSent(.declinedByThem)))
        #expect(!duo.secretWasWritten)
        #expect(duo.joinRequests.isEmpty)
    }

    @Test func aCodeThatDoesNotMatchSendsNothing() throws {
        // the nonce the sharer opens with is not the one it committed to: the joiner closes, nothing is trusted
        let duo = Duo()
        duo.tamper = { message in
            if case .pair(.pairOpen) = message { return .pair(.pairOpen(nonce: String(repeating: "00", count: 32))) }
            return message
        }
        duo.start()
        #expect(duo.joinerOutcome == SuperDropShareOutcome(.notSent(.pairingFailed)))
        duo.pressSharer(true)
        #expect(!duo.secretWasWritten)
        #expect(duo.joinRequests.isEmpty)
        // the sharer, hearing nothing more, ends at its timeout with the password unsent
        duo.apply(duo.sharer.handle(.timeout), sharerSide: true)
        #expect(duo.sharerOutcome == SuperDropShareOutcome(.notSent(.timedOut)))
        #expect(duo.secret.isEmpty)
    }

    @Test func aTimeoutOrABrokenChannelBeforeTheCodeIsAnsweredSendsNothing() throws {
        for (event, reason) in [(SuperDropShareMachine.Event.timeout, SuperDropShareOutcome.Reason.timedOut), (.closed, .channelBroken)] {
            let duo = Duo()
            duo.start()
            duo.pressJoiner(true)
            duo.apply(duo.sharer.handle(event), sharerSide: true)
            duo.apply(duo.joiner.handle(event), sharerSide: false)
            #expect(duo.sharerOutcome == SuperDropShareOutcome(.notSent(reason)))
            #expect(duo.joinerOutcome == SuperDropShareOutcome(.notSent(reason)))
            #expect(!duo.secretWasWritten)
        }
    }

    @Test func aJoinThatFailsIsToldToBothSides() throws {
        for failure in SuperDropWifiJoinFailure.allCases {
            let duo = Duo()
            duo.start()
            duo.pressJoiner(true)
            duo.pressSharer(true)
            duo.apply(duo.joiner.handle(.joinResult(failure)), sharerSide: false)
            duo.drain()
            #expect(duo.joinerOutcome == SuperDropShareOutcome(.joinFailed(failure)))
            #expect(duo.sharerOutcome == SuperDropShareOutcome(.joinFailed(failure)))
            #expect(duo.sharerOutcome?.passwordSent == true)
        }
    }

    @Test func aChannelThatEndsAfterTheWriteIsStillASentPassword() throws {
        let duo = Duo()
        duo.start()
        duo.pressJoiner(true)
        duo.pressSharer(true)
        // the acknowledgement never comes
        duo.apply(duo.sharer.handle(.closed), sharerSide: true)
        #expect(duo.sharerOutcome == SuperDropShareOutcome(.sentUnconfirmed))
        #expect(duo.sharerOutcome?.passwordSent == true)
        #expect(duo.secret.isEmpty)
    }

    @Test func theJoinerRefusesAPasswordMessageThatIsNotTheOfferOrNotYetAllowed() throws {
        let me = id("c8785f49a005f0a2cdb83cf6cafae48d3fb55095"), peer = id("2aa460ebe362be59d326eb9c9c0e6b881a2209eb")
        let offer = SuperDropWifiOffer(ssid: "Home-Fixture", security: .personal)
        // a password before anybody pressed
        do {
            var joiner = SuperDropShareMachine(joiningAs: me, peer: peer)
            _ = joiner.handle(.received(.offer(offer)))
            let secret = SuperDropWifiSecret("correct horse battery")
            let actions = joiner.handle(.received(.secret(SuperDropWifiPayload(offer: offer, secret: secret))))
            #expect(actions == [.finish(SuperDropShareOutcome(.notSent(.protocolError)))])
            #expect(secret.isEmpty)
        }
        // after the presses, a message for another network, or a password of a wrong shape: refused, nothing is joined
        let swaps: [(SuperDropWifiPayload) -> SuperDropWifiPayload] = [
            { SuperDropWifiPayload(offer: SuperDropWifiOffer(ssid: "Other", security: $0.offer.security), secret: $0.secret) },
            { SuperDropWifiPayload(offer: $0.offer, secret: SuperDropWifiSecret("short")) },
            { SuperDropWifiPayload(offer: SuperDropWifiOffer(ssid: $0.offer.ssid, security: .open), secret: SuperDropWifiSecret("")) },
        ]
        for swap in swaps {
            let duo = Duo()
            duo.tamper = { message in
                if case .secret(let payload) = message { return .secret(swap(payload)) }
                return message
            }
            duo.start()
            duo.pressJoiner(true)
            duo.pressSharer(true)
            #expect(duo.secretWasWritten)
            #expect(duo.joinRequests.isEmpty)
            #expect(duo.joinerOutcome == SuperDropShareOutcome(.notSent(.badPassword)))
        }
    }

    @Test func anOpenNetworkSendsOnlyTheName() throws {
        let duo = Duo(offer: SuperDropWifiOffer(ssid: "Open-Fixture", security: .open), password: "")
        duo.start()
        duo.pressJoiner(true)
        duo.pressSharer(true)
        let request = try #require(duo.joinRequests.first)
        #expect(request.offer.security == .open)
        #expect(request.secret.withBytes { $0 }.isEmpty)
    }

    @Test func aMessageOutOfTurnEndsTheShare() throws {
        let me = id("c8785f49a005f0a2cdb83cf6cafae48d3fb55095"), peer = id("2aa460ebe362be59d326eb9c9c0e6b881a2209eb")
        var joiner = SuperDropShareMachine(joiningAs: me, peer: peer)
        #expect(joiner.handle(.received(.pair(.pairMatch(ok: true)))) == [.finish(SuperDropShareOutcome(.notSent(.protocolError)))])
        var again = SuperDropShareMachine(joiningAs: me, peer: peer)
        #expect(again.handle(.received(.offer(SuperDropWifiOffer(ssid: "", security: .personal)))) == [.finish(SuperDropShareOutcome(.notSent(.protocolError)))])
        var sharer = SuperDropShareMachine(
            sharing: SuperDropWifiOffer(ssid: "Home", security: .personal), secret: SuperDropWifiSecret("correct horse battery"), me: peer, peer: me)
        _ = sharer.handle(.start)
        #expect(sharer.handle(.received(.ack)) == [.finish(SuperDropShareOutcome(.notSent(.protocolError)))])
        #expect(sharer.handle(.press(true)).isEmpty)  // nothing happens after the end
    }
}
