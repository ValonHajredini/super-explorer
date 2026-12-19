import CryptoKit
import Foundation
import Security
import Testing

@testable import SuperExplorerCore

enum FrameSamples {
    static let folder: URL = {
        var url = URL(fileURLWithPath: #filePath)
        while url.pathComponents.count > 1 {
            url.deleteLastPathComponent()
            let candidate = url.appendingPathComponent("docs/superdrop/samples")
            if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
        }
        fatalError("docs/superdrop/samples not found")
    }()

    static func load(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: folder.appendingPathComponent(name))
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    static func data(hex text: String) -> Data { Data(SuperDropHex.decode(text) ?? []) }
}

@Suite("NB2 · Super Drop frames, messages and the two conversations")
struct NB2_SuperDropFrameTests {
    @Test func goodControlFramesDecodeAndEncode() throws {
        let doc = try FrameSamples.load("frames.json")
        let list = try #require(doc["control"] as? [[String: Any]])
        #expect(list.count >= 10)
        for item in list {
            let name = item["name"] as! String
            var reader = SuperDropFrameReader()
            reader.append(FrameSamples.data(hex: item["frame_hex"] as! String))
            let next = reader.next()
            let frame = try #require(next, "\(name)")
            guard case .success(.control(let json)) = frame else {
                Issue.record("\(name): not a control frame")
                continue
            }
            #expect(String(decoding: json, as: UTF8.self) == (item["json"] as! String), "\(name)")
            guard case .success(let message) = SuperDropMessages.decode(json) else {
                Issue.record("\(name): did not decode")
                continue
            }
            if (item["encodes"] as? Bool) == true {
                #expect(SuperDropMessages.frame(message) == FrameSamples.data(hex: item["frame_hex"] as! String), "\(name)")
            }
            #expect(reader.next() == nil)
        }
    }

    /// A reader MUST NOT depend on the order of the members (rule book §9.1): the sample with its members
    /// in another order decodes to the very message the canonical offer sample does.
    @Test func membersInAnotherOrderDecodeToTheSameMessage() throws {
        let doc = try FrameSamples.load("frames.json")
        let list = try #require(doc["control"] as? [[String: Any]])
        func decoded(_ item: [String: Any]) throws -> SuperDropMessage {
            let json = Data((item["json"] as! String).utf8)
            guard case .success(let message) = SuperDropMessages.decode(json) else { throw CocoaError(.coderReadCorrupt) }
            return message
        }
        let canonical = try #require(list.first { ($0["name"] as? String) == "offer, one file" })
        let reordered = try #require(list.first { ($0["name"] as? String)?.hasPrefix("offer with its members in another order") == true })
        #expect(try decoded(reordered) == decoded(canonical))
        #expect((reordered["encodes"] as? Bool) == false)
        #expect((reordered["json"] as! String) != (canonical["json"] as! String))
    }

    @Test func dataFramesRoundTrip() throws {
        let doc = try FrameSamples.load("frames.json")
        for item in try #require(doc["data"] as? [[String: Any]]) {
            let offset = UInt64((item["offset"] as! NSNumber).uint64Value)
            let payload = FrameSamples.data(hex: item["payload_hex"] as! String)
            let wire = FrameSamples.data(hex: item["frame_hex"] as! String)
            #expect(SuperDropFrame.data(offset: offset, bytes: payload).encoded() == wire)
            var reader = SuperDropFrameReader()
            reader.append(wire)
            guard case .success(.data(let got, let bytes))? = reader.next() else {
                Issue.record("not a data frame")
                continue
            }
            #expect(got == offset && bytes == payload)
        }
    }

    @Test func badFramesCloseTheLine() throws {
        let doc = try FrameSamples.load("frames.json")
        for item in try #require(doc["bad_frames"] as? [[String: Any]]) {
            var reader = SuperDropFrameReader()
            reader.append(FrameSamples.data(hex: item["bytes_hex"] as! String))
            guard case .failure(let error)? = reader.next() else {
                Issue.record("\(item["name"]!): was accepted")
                continue
            }
            let expected = item["error"] as! String
            switch error {
            case .badLength: #expect(expected == "badLength", "\(item["name"]!)")
            case .badData: #expect(expected == "badData", "\(item["name"]!)")
            case .unknownType: #expect(expected == "unknownType", "\(item["name"]!)")
            }
            // finished for ever
            reader.append(Data([0, 0, 0, 2, 1, 0x7B]))
            guard case .failure? = reader.next() else {
                Issue.record("a failed reader went on")
                continue
            }
        }
    }

    @Test func badMessagesAreRefused() throws {
        let doc = try FrameSamples.load("frames.json")
        for item in try #require(doc["bad_messages"] as? [[String: Any]]) {
            let result = SuperDropMessages.decode(Data((item["json"] as! String).utf8))
            guard case .failure(let error) = result else {
                Issue.record("\(item["name"]!): was accepted")
                continue
            }
            let expected = item["error"] as! String
            switch error {
            case .notJSON: #expect(expected == "notJSON", "\(item["name"]!)")
            case .missing: #expect(expected == "missing", "\(item["name"]!)")
            case .invalid: #expect(expected == "invalid", "\(item["name"]!)")
            case .unknownType: #expect(expected == "unknownType", "\(item["name"]!)")
            }
        }
    }

    @Test func truncatedFramesWait() {
        let whole = SuperDropMessages.frame(.accept(id: "0123456789abcdef0123456789abcdef"))
        for cut in 0..<whole.count {
            var reader = SuperDropFrameReader()
            reader.append(whole.prefix(cut))
            #expect(reader.next() == nil, "cut at \(cut)")
        }
        // any chunking gives the same frames
        var reader = SuperDropFrameReader()
        var found = 0
        for byte in whole + whole {
            reader.append(Data([byte]))
            while case .success? = reader.next() { found += 1 }
        }
        #expect(found == 2)
    }

    @Test func limits() {
        // the biggest legal control frame passes, one byte more fails
        var big = Data([0, 0, 0, 0, 1])
        let payload = Data(repeating: 0x20, count: SuperDropFrame.maxControlBytes)
        var length = UInt32(payload.count + 1).bigEndian
        big.replaceSubrange(0..<4, with: Data(bytes: &length, count: 4))
        big.append(payload)
        var ok = SuperDropFrameReader()
        ok.append(big)
        guard case .success(.control)? = ok.next() else {
            Issue.record("64 KiB control frame refused")
            return
        }
        var over = SuperDropFrameReader()
        var longer = UInt32(payload.count + 2).bigEndian
        over.append(Data(bytes: &longer, count: 4) + Data([1]))
        guard case .failure(.badLength)? = over.next() else {
            Issue.record("65 KiB control frame accepted")
            return
        }
        // a whole piece fits
        let piece = SuperDropFrame.data(offset: 0, bytes: Data(count: SuperDropFrame.maxPieceBytes)).encoded()
        var pieces = SuperDropFrameReader()
        pieces.append(piece)
        guard case .success(.data(_, let bytes))? = pieces.next() else {
            Issue.record("8 MiB piece refused")
            return
        }
        #expect(bytes.count == SuperDropFrame.maxPieceBytes)
    }

    @Test func unknownFieldsAreIgnoredAndReservedOnesToo() {
        let json = #"{"t":"offer","id":"0123456789abcdef0123456789abcdef","count":1,"folders":0,"size":3,"top":1,"items":[{"name":"a.txt"}],"sha256":"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855","files":[1],"pieces":["x"],"trust":{"a":1},"zzz":null}"#
        guard case .success(.offer(let offer)) = SuperDropMessages.decode(Data(json.utf8)) else {
            Issue.record("offer with extra fields refused")
            return
        }
        #expect(offer.name == "a.txt" && offer.size == 3)
    }

    @Test func versions() {
        #expect(SuperDropVersions.choose(peer: [1, 2, 7]) == 1)
        #expect(SuperDropVersions.choose(peer: [2, 3]) == nil)
    }
}

@Suite("NB2 · Super Drop certificate and the ID check")
struct NB2_SuperDropCertificateTests {
    private func makeKey(_ hex: String) throws -> P256.Signing.PrivateKey {
        try P256.Signing.PrivateKey(rawRepresentation: FrameSamples.data(hex: hex))
    }

    @Test func certificateParsesAndVerifies() throws {
        let key = P256.Signing.PrivateKey()
        let der = SuperDropCertificate.make(key: key)
        let certificate = try #require(SecCertificateCreateWithData(nil, der as CFData), "the system does not parse it")
        let secKey = try #require(SecCertificateCopyKey(certificate))
        let exported = try #require(SecKeyCopyExternalRepresentation(secKey, nil) as Data?)
        #expect(exported == key.publicKey.x963Representation)
        let summary = SecCertificateCopySubjectSummary(certificate) as String?
        let id = try #require(SuperDropID.make(publicKeyX963: key.publicKey.x963Representation))
        #expect(summary == id.string)
        // the signature verifies against the key: the certificate is SEQUENCE { tbs, algorithm, signature }
        let bytes = [UInt8](der)
        var outer = DERReader(bytes: bytes)
        let bodyElement = outer.next()
        let body = try #require(bodyElement)
        var inner = DERReader(bytes: body.content)
        let tbsNext = inner.next()
        let tbsElement = try #require(tbsNext)
        let tbsDER = Data(body.content[0..<inner.position])
        #expect(tbsElement.tag == 0x30)
        let algorithmNext = inner.next()  // algorithm
        #expect(algorithmNext != nil)
        let signatureNext = inner.next()
        let signatureBits = try #require(signatureNext)
        #expect(signatureBits.tag == 0x03 && signatureBits.content.first == 0)
        let signature = try P256.Signing.ECDSASignature(derRepresentation: Data(signatureBits.content.dropFirst()))
        #expect(key.publicKey.isValidSignature(signature, for: tbsDER))
    }

    @Test func theIDComesFromTheKey() throws {
        let key = try makeKey("c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721")
        let der = SuperDropCertificate.make(key: key)
        let id = try #require(SuperDropCertificate.id(ofDER: der))
        #expect(id == SuperDropID.make(publicKeyX963: key.publicKey.x963Representation))
        #expect(SuperDropPeerCheck.check(certificateDER: der, expected: id) == .accepted(id))
        #expect(SuperDropPeerCheck.check(certificateDER: der, expected: nil) == .accepted(id))
        let other = SuperDropID(bytes: [UInt8](repeating: 7, count: 20))!
        #expect(SuperDropPeerCheck.check(certificateDER: der, expected: other) == .wrongComputer(found: id))
    }

    @Test func aCertificateWithTheWrongNameStillGivesTheKeysID() throws {
        // the name inside is a label: the check never reads it
        let key = P256.Signing.PrivateKey()
        var der = SuperDropCertificate.make(key: key)
        let id = SuperDropID.make(publicKeyX963: key.publicKey.x963Representation)!
        let name = Data(id.string.utf8)
        if let range = der.range(of: name) { der.replaceSubrange(range, with: Data(repeating: 0x41, count: name.count)) }
        #expect(SuperDropCertificate.id(ofDER: der) == id)
    }

    @Test func garbageGivesNoKey() throws {
        #expect(SuperDropCertificate.id(ofDER: Data()) == nil)
        #expect(SuperDropCertificate.id(ofDER: Data([0x30, 0x03, 0x02, 0x01, 0x00])) == nil)
        #expect(SuperDropCertificate.id(ofDER: Data(repeating: 0xFF, count: 200)) == nil)
        let der = SuperDropCertificate.make(key: P256.Signing.PrivateKey())
        for cut in stride(from: 0, to: der.count, by: 7) { #expect(SuperDropCertificate.id(ofDER: der.prefix(cut)) == nil) }
        #expect(SuperDropPeerCheck.check(certificateDER: Data(), expected: nil) == .noKey)
    }

    @Test func sampleCertificate() throws {
        let doc = try FrameSamples.load("certificate.json")
        let der = FrameSamples.data(hex: doc["certificate_der_hex"] as! String)
        #expect(SecCertificateCreateWithData(nil, der as CFData) != nil)
        let id = try #require(SuperDropCertificate.id(ofDER: der))
        #expect(id.string == (doc["id"] as! String))
        #expect(SuperDropCertificate.publicKeyX963(ofDER: der) == FrameSamples.data(hex: doc["public_key_x963_hex"] as! String))
    }
}

@Suite("NB2 · received names and room")
struct NB2_SuperDropReceivingTests {
    @Test func safeNames() {
        // what a card shows for a top-level name: the Mac's receiving rules (rule book §11), the last `/` component
        let cases: [(String, String)] = [
            ("Report.pdf", "Report.pdf"), ("../../etc/passwd", "passwd"), ("a/b/c.txt", "c.txt"), ("C:\\Users\\me\\x.doc", "C:\\Users\\me\\x.doc"),
            ("..", "File"), (".", "File"), ("", "File"), (".hidden", "hidden"), ("...dots.txt", "dots.txt"),
            ("a:b.txt", "a:b.txt"), ("tab\there", "tabhere"), ("nul\u{0}byte", "nulbyte"), ("/", "File"), ("dir/", "File"),
            (".se-copy-123", "se-copy-123"), ("  spaced  ", "  spaced  "), ("Café.txt", "Café.txt"),
        ]
        for (raw, expected) in cases { #expect(SuperDropReceiving.safeName(raw) == expected, "\(raw.debugDescription)") }
        let long = String(repeating: "é", count: 300) + ".pdf"
        let cut = SuperDropReceiving.safeName(long)
        #expect(cut.utf8.count <= 255 && cut.hasSuffix(".pdf"))
        // a taken name still fits after numbering
        #expect(SuperDropReceiving.numbered(cut, 12).utf8.count <= 255)
        #expect(!SuperDropReceiving.safeName("x\u{202E}txt.exe").contains("\u{202E}"))
    }

    @Test func numbering() {
        #expect(SuperDropReceiving.numbered("a.pdf", 1) == "a.pdf")
        #expect(SuperDropReceiving.numbered("a.pdf", 2) == "a 2.pdf")
        #expect(SuperDropReceiving.numbered("a", 3) == "a 3")
    }

    @Test func room() {
        #expect(SuperDropReceiving.hasRoom(size: 100, available: nil))
        #expect(!SuperDropReceiving.hasRoom(size: 100, available: 100))
        #expect(SuperDropReceiving.hasRoom(size: 100, available: 100 + SuperDropReceiving.reserveBytes))
        #expect(SuperDropReceiving.hasRoom(size: 0, available: 0))
    }
}

@Suite("NB2 · the two conversations")
struct NB2_SuperDropMachineTests {
    /// One file of 10 bytes (the NB2 shape of an offer).
    static let offer = SuperDropOffer(id: "0123456789abcdef0123456789abcdef", name: "a.txt", size: 10)
    static let id = offer.id
    static let digest = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
    static let oneFile = [SuperDropEntry(path: "a.txt", size: 10)]

    private func receiver(free: Int64? = nil) -> SuperDropReceiveMachine { SuperDropReceiveMachine(helloName: "B", os: "mac", freeBytes: free) }

    /// The question is open and the whole list is in (one part).
    private func asking(_ machine: inout SuperDropReceiveMachine) {
        _ = machine.handle(.start)
        _ = machine.handle(.received(.hello(versions: [1], name: "A", os: "mac")))
        #expect(machine.handle(.received(.offer(Self.offer))) == [.ask(Self.offer, hasRoom: true)])
        #expect(machine.phase == .asking)
        #expect(machine.handle(.received(.list(id: Self.id, part: 0, entries: Self.oneFile, last: true))).isEmpty)
    }

    private func receiving(_ machine: inout SuperDropReceiveMachine) {
        asking(&machine)
        #expect(machine.handle(.userAccepted) == [.send(.accept(id: Self.id)), .beginWriting(Self.offer)])
    }

    @Test func receiverAccepts() {
        var m = receiver()
        receiving(&m)
        #expect(m.handle(.received(.file(id: Self.id, index: 0))) == [.openFile(index: 0)])
        #expect(m.handle(.dataReceived(offset: 0, count: 6)).isEmpty)
        #expect(m.handle(.dataReceived(offset: 6, count: 4)).isEmpty)
        #expect(m.handle(.received(.fileEnd(id: Self.id, index: 0, sha256: Self.digest))) == [.checkFile(index: 0, sha256: Self.digest)])
        #expect(m.handle(.fileChecked(true)).isEmpty)
        #expect(m.handle(.received(.done(id: Self.id))) == [.verify])
        #expect(m.handle(.verified(true)) == [.send(.saved(id: Self.id)), .finish(.done)])
        #expect(m.handle(.connectionClosed).isEmpty)
        #expect(m.filesDone == 1 && m.bytesReceived == 10)
    }

    @Test func theAnswerWaitsForTheLastPartOfTheList() {
        var m = receiver()
        _ = m.handle(.start)
        _ = m.handle(.received(.hello(versions: [1], name: "A", os: "mac")))
        let offer = SuperDropOffer(id: Self.id, count: 2, folders: 0, size: 10, top: 2, items: [.init(name: "a"), .init(name: "b")])
        _ = m.handle(.received(.offer(offer)))
        // the person is quicker than the list: the accept is held until the last part is in and good
        #expect(m.handle(.userAccepted).isEmpty)
        #expect(m.isAcceptPending)
        #expect(m.handle(.received(.list(id: Self.id, part: 0, entries: [.init(path: "a", size: 4)], last: false))).isEmpty)
        #expect(m.handle(.received(.list(id: Self.id, part: 1, entries: [.init(path: "b", size: 6)], last: true))) == [.send(.accept(id: Self.id)), .beginWriting(offer)])
    }

    @Test func receiverDeclinesAndNothingWasAccepted() {
        var m = receiver()
        asking(&m)
        #expect(m.handle(.userDeclined) == [.send(.decline(id: Self.id, reason: nil)), .finish(.declined)])
        #expect(m.bytesReceived == 0)
    }

    @Test func noByteBeforeAccept() {
        var m = receiver()
        asking(&m)
        #expect(m.handle(.dataReceived(offset: 0, count: 1)) == [.finish(.failed(.protocolViolation))])
        var early = receiver()
        _ = early.handle(.start)
        #expect(early.handle(.dataReceived(offset: 0, count: 1)) == [.finish(.failed(.protocolViolation))])
        // nor a `file` frame
        var file = receiver()
        asking(&file)
        #expect(file.handle(.received(.file(id: Self.id, index: 0))) == [.finish(.failed(.protocolViolation))])
    }

    @Test func receiverDataRules() {
        func started() -> SuperDropReceiveMachine {
            var m = receiver()
            receiving(&m)
            _ = m.handle(.received(.file(id: Self.id, index: 0)))
            return m
        }
        var gap = started()
        #expect(gap.handle(.dataReceived(offset: 5, count: 1)) == [.finish(.failed(.protocolViolation))])
        var past = started()
        #expect(past.handle(.dataReceived(offset: 0, count: 11)) == [.finish(.failed(.protocolViolation))])
        var short = started()
        _ = short.handle(.dataReceived(offset: 0, count: 4))
        #expect(short.handle(.received(.fileEnd(id: Self.id, index: 0, sha256: Self.digest))) == [.send(.error(code: "size", id: Self.id, index: 0)), .finish(.failed(.checksum))])
        // data with no file open
        var none = receiver()
        receiving(&none)
        #expect(none.handle(.dataReceived(offset: 0, count: 1)) == [.finish(.failed(.protocolViolation))])
        // done before every file is in
        var early = receiver()
        receiving(&early)
        #expect(early.handle(.received(.done(id: Self.id))) == [.finish(.failed(.protocolViolation))])
    }

    @Test func anOffsetOfTwoToThe63IsAViolationNotACrash() {
        for offset in [UInt64(1) << 63, UInt64.max, UInt64(Int64.max) + 2] {
            var m = receiver()
            receiving(&m)
            _ = m.handle(.received(.file(id: Self.id, index: 0)))
            #expect(m.handle(.dataReceived(offset: offset, count: 1)) == [.finish(.failed(.protocolViolation))])
        }
    }

    @Test func filesComeInTheOrderOfTheList() {
        let offer = SuperDropOffer(id: Self.id, count: 2, folders: 1, size: 10, top: 1, items: [.init(name: "d", isFolder: true)])
        let entries = [SuperDropEntry(path: "d", isFolder: true), .init(path: "d/a", size: 4), .init(path: "d/b", size: 6)]
        func ready() -> SuperDropReceiveMachine {
            var m = receiver()
            _ = m.handle(.start)
            _ = m.handle(.received(.hello(versions: [1], name: "A", os: "mac")))
            _ = m.handle(.received(.offer(offer)))
            _ = m.handle(.received(.list(id: Self.id, part: 0, entries: entries, last: true)))
            _ = m.handle(.userAccepted)
            return m
        }
        var m = ready()
        #expect(m.handle(.received(.file(id: Self.id, index: 1))) == [.openFile(index: 1)])
        _ = m.handle(.dataReceived(offset: 0, count: 4))
        #expect(m.handle(.received(.fileEnd(id: Self.id, index: 1, sha256: Self.digest))) == [.checkFile(index: 1, sha256: Self.digest)])
        _ = m.handle(.fileChecked(true))
        #expect(m.handle(.received(.file(id: Self.id, index: 2))) == [.openFile(index: 2)])
        // the folder is not a file, the second file cannot go first, a file cannot be opened twice
        var folder = ready()
        #expect(folder.handle(.received(.file(id: Self.id, index: 0))) == [.finish(.failed(.protocolViolation))])
        var skip = ready()
        #expect(skip.handle(.received(.file(id: Self.id, index: 2))) == [.finish(.failed(.protocolViolation))])
        var twice = ready()
        _ = twice.handle(.received(.file(id: Self.id, index: 1)))
        #expect(twice.handle(.received(.file(id: Self.id, index: 1))) == [.finish(.failed(.protocolViolation))])
    }

    @Test func aBadListClosesTheLine() {
        func listing(_ parts: [[SuperDropEntry]]) -> SuperDropReceiveMachine {
            var m = receiver()
            _ = m.handle(.start)
            _ = m.handle(.received(.hello(versions: [1], name: "A", os: "mac")))
            _ = m.handle(.received(.offer(Self.offer)))
            for (index, entries) in parts.enumerated() {
                let actions = m.handle(.received(.list(id: Self.id, part: index, entries: entries, last: index == parts.count - 1)))
                if m.phase == .finished { _ = actions; break }
            }
            return m
        }
        #expect(listing([[.init(path: "../a", size: 10)]]).outcome == .failed(.protocolViolation))
        #expect(listing([[.init(path: "/a", size: 10)]]).outcome == .failed(.protocolViolation))
        #expect(listing([[.init(path: "a", size: 9)]]).outcome == .failed(.protocolViolation))  // the sizes do not add up to the offer
        #expect(listing([[.init(path: "a.txt", size: 5), .init(path: "A.TXT", size: 5)]]).outcome == .failed(.protocolViolation))
        #expect(listing([[.init(path: "a.txt", size: 10)]]).outcome == nil)
        // a list for another transfer, or a part out of order
        var other = receiver()
        _ = other.handle(.start)
        _ = other.handle(.received(.hello(versions: [1], name: "A", os: "mac")))
        _ = other.handle(.received(.offer(Self.offer)))
        #expect(other.handle(.received(.list(id: "ffffffffffffffffffffffffffffffff", part: 0, entries: Self.oneFile, last: true))) == [.finish(.failed(.protocolViolation))])
        var order = receiver()
        _ = order.handle(.start)
        _ = order.handle(.received(.hello(versions: [1], name: "A", os: "mac")))
        _ = order.handle(.received(.offer(Self.offer)))
        #expect(order.handle(.received(.list(id: Self.id, part: 1, entries: Self.oneFile, last: true))) == [.finish(.failed(.protocolViolation))])
    }

    @Test func aStandstillAfterAcceptEndsTheTransfer() {
        var m = receiver()
        asking(&m)
        #expect(m.handle(.idleTimeout).isEmpty)  // still asking: the question has its own clock
        _ = m.handle(.userAccepted)
        _ = m.handle(.received(.file(id: Self.id, index: 0)))
        _ = m.handle(.dataReceived(offset: 0, count: 4))
        #expect(m.handle(.idleTimeout) == [.send(.error(code: "internal", id: Self.id)), .finish(.failed(.timedOut))])
        #expect(m.handle(.idleTimeout).isEmpty)
    }

    @Test func wrongChecksumOfOneFileEndsEverything() {
        var m = receiver()
        receiving(&m)
        _ = m.handle(.received(.file(id: Self.id, index: 0)))
        _ = m.handle(.dataReceived(offset: 0, count: 10))
        _ = m.handle(.received(.fileEnd(id: Self.id, index: 0, sha256: Self.digest)))
        #expect(m.handle(.fileChecked(false)) == [.send(.error(code: "checksum", id: Self.id, index: 0)), .finish(.failed(.checksum))])
    }

    @Test func landingThatFailsIsADiskFailure() {
        var m = receiver()
        receiving(&m)
        _ = m.handle(.received(.file(id: Self.id, index: 0)))
        _ = m.handle(.dataReceived(offset: 0, count: 10))
        _ = m.handle(.received(.fileEnd(id: Self.id, index: 0, sha256: Self.digest)))
        _ = m.handle(.fileChecked(true))
        _ = m.handle(.received(.done(id: Self.id)))
        #expect(m.handle(.verified(false)) == [.send(.error(code: "disk", id: Self.id)), .finish(.failed(.disk))])
    }

    @Test func receiverBusy() {
        var m = receiver()
        asking(&m)
        #expect(m.handle(.busy) == [.send(.decline(id: Self.id, reason: .busy)), .finish(.busy)])
    }

    @Test func receiverTimesOutAndSenderGivesUp() {
        var m = receiver()
        asking(&m)
        #expect(m.handle(.answerTimeout) == [.finish(.noAnswer)])
        var g = receiver()
        asking(&g)
        #expect(g.handle(.connectionClosed) == [.finish(.senderGaveUp)])
        // a timeout after the answer changes nothing
        var a = receiver()
        receiving(&a)
        #expect(a.handle(.answerTimeout).isEmpty)
    }

    @Test func receiverNoRoomAndVersion() {
        var m = receiver(free: 5)
        _ = m.handle(.start)
        _ = m.handle(.received(.hello(versions: [1], name: "A", os: "mac")))
        #expect(
            m.handle(.received(.offer(Self.offer)))
                == [.ask(Self.offer, hasRoom: false), .send(.decline(id: Self.id, reason: .space)), .finish(.noSpace)])
        var v = receiver()
        _ = v.handle(.start)
        #expect(v.handle(.received(.hello(versions: [2], name: "A", os: "mac"))) == [.send(.error(code: "version", id: nil)), .finish(.failed(.version))])
    }

    @Test func receiverOutOfTurn() {
        var m = receiver()
        _ = m.handle(.start)
        #expect(m.handle(.received(.offer(Self.offer))) == [.finish(.failed(.protocolViolation))])
        var n = receiver()
        _ = n.handle(.start)
        #expect(n.handle(.malformed) == [.finish(.failed(.protocolViolation))])
        var h = receiver()
        _ = h.handle(.start)
        #expect(h.handle(.helloTimeout) == [.finish(.failed(.timedOut))])
        var late = receiver()
        asking(&late)
        #expect(late.handle(.received(.accept(id: Self.id))) == [.finish(.failed(.protocolViolation))])
    }

    @Test func receiverCancels() {
        var m = receiver()
        receiving(&m)
        #expect(m.handle(.userCancelled) == [.send(.cancel(id: Self.id, reason: .person)), .finish(.cancelledByUser)])
        var p = receiver()
        receiving(&p)
        #expect(p.handle(.received(.cancel(id: Self.id, reason: .person))) == [.finish(.cancelledByPeer)])
        // also while the question is still open, and while the files are being checked
        var q = receiver()
        asking(&q)
        #expect(q.handle(.received(.cancel(id: Self.id, reason: nil))) == [.finish(.cancelledByPeer)])
    }

    @Test func aDiskFailureOnThisSideTellsTheSender() {
        var m = receiver()
        receiving(&m)
        _ = m.handle(.received(.file(id: Self.id, index: 0)))
        #expect(m.handle(.diskFailed) == [.send(.error(code: "disk", id: Self.id, index: 0)), .finish(.failed(.disk))])
    }

    // MARK: sender

    private func sender() -> SuperDropSendMachine { SuperDropSendMachine(offer: Self.offer, helloName: "A", os: "mac") }

    private func waiting(_ machine: inout SuperDropSendMachine) {
        _ = machine.handle(.start)
        #expect(machine.handle(.received(.hello(versions: [1], name: "B", os: "windows"))) == [.send(.offer(Self.offer)), .sendList])
    }

    @Test func senderHappyPath() {
        var m = sender()
        waiting(&m)
        #expect(m.handle(.received(.accept(id: Self.id))) == [.beginSending])
        #expect(m.handle(.allSent) == [.send(.done(id: Self.id))])
        #expect(m.handle(.received(.saved(id: Self.id))) == [.finish(.done)])
    }

    @Test func senderSendsNothingBeforeAccept() {
        var m = sender()
        waiting(&m)
        // the only things it said: hello, offer and the list
        #expect(m.phase == .awaitAnswer)
        #expect(m.handle(.allSent).isEmpty)
        #expect(m.handle(.received(.decline(id: Self.id, reason: nil))) == [.finish(.declined)])
    }

    @Test func senderOutcomes() {
        var space = sender()
        waiting(&space)
        #expect(space.handle(.received(.decline(id: Self.id, reason: .space))) == [.finish(.noSpace)])
        var busy = sender()
        waiting(&busy)
        #expect(busy.handle(.received(.decline(id: Self.id, reason: .busy))) == [.finish(.busy)])
        var closed = sender()
        waiting(&closed)
        #expect(closed.handle(.connectionClosed) == [.finish(.noAnswer)])
        var late = sender()
        waiting(&late)
        _ = late.handle(.received(.accept(id: Self.id)))
        #expect(late.handle(.connectionClosed) == [.finish(.failed(.connectionLost))])
        var cancel = sender()
        waiting(&cancel)
        _ = cancel.handle(.received(.accept(id: Self.id)))
        #expect(cancel.handle(.userCancelled) == [.send(.cancel(id: Self.id, reason: .person)), .finish(.cancelledByUser)])
        var peerCancel = sender()
        waiting(&peerCancel)
        _ = peerCancel.handle(.received(.accept(id: Self.id)))
        #expect(peerCancel.handle(.received(.cancel(id: Self.id, reason: .person))) == [.finish(.cancelledByPeer)])
        var checksum = sender()
        waiting(&checksum)
        _ = checksum.handle(.received(.accept(id: Self.id)))
        _ = checksum.handle(.allSent)
        #expect(checksum.handle(.received(.error(code: "checksum", id: nil))) == [.finish(.failed(.peerError("checksum")))])
        var wrong = sender()
        _ = wrong.handle(.start)
        #expect(wrong.handle(.wrongComputer) == [.finish(.failed(.wrongComputer))])
        var version = sender()
        _ = version.handle(.start)
        #expect(version.handle(.received(.error(code: "version", id: nil))) == [.finish(.failed(.version))])
        var wrongID = sender()
        waiting(&wrongID)
        #expect(wrongID.handle(.received(.accept(id: "ffffffffffffffffffffffffffffffff"))) == [.finish(.failed(.protocolViolation))])
        var answer = sender()
        waiting(&answer)
        #expect(answer.handle(.answerTimeout) == [.finish(.noAnswer)])
        var disk = sender()
        waiting(&disk)
        _ = disk.handle(.received(.accept(id: Self.id)))
        #expect(disk.handle(.diskFailed) == [.send(.cancel(id: Self.id, reason: .disk)), .finish(.failed(.disk))])
    }
}

@Suite("NB2 · the working folder of a received transfer")
struct NB2_SuperDropLandingTests {
    private func setUp() throws -> (folder: URL, downloads: URL, ops: FileOperations) {
        let folder = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("nb2-\(UUID().uuidString)", isDirectory: true)
        let downloads = folder.appendingPathComponent("Downloads", isDirectory: true)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        return (folder, downloads, FileOperations(ledger: StagingLedger(file: folder.appendingPathComponent("ledger.json"))))
    }

    @Test func landsOnTheFirstFreeNameAndLeavesNothing() throws {
        let (folder, downloads, ops) = try setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("old".utf8).write(to: downloads.appendingPathComponent("a.txt"))

        let holder = try ops.beginReceive(in: downloads)
        #expect(StagingLedger.isHolderName(holder.folder.lastPathComponent))
        try Data("new".utf8).write(to: holder.items.appendingPathComponent("a.txt"))
        let landed = try ops.landReceived(holder, tops: [(name: "a.txt", isFolder: false)], in: downloads)
        #expect(landed.map(\.lastPathComponent) == ["a 2.txt"])
        #expect(try String(contentsOf: downloads.appendingPathComponent("a.txt"), encoding: .utf8) == "old")
        #expect(try String(contentsOf: landed[0], encoding: .utf8) == "new")
        ops.endReceive(holder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).sorted() == ["a 2.txt", "a.txt"])
    }

    @Test func foldersAndFilesLandTogetherEachUnderItsOwnNumberedName() throws {
        let (folder, downloads, ops) = try setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: downloads.appendingPathComponent("Photos"), withIntermediateDirectories: true)
        let holder = try ops.beginReceive(in: downloads)
        try FileManager.default.createDirectory(at: holder.items.appendingPathComponent("Photos"), withIntermediateDirectories: true)
        try Data("1".utf8).write(to: holder.items.appendingPathComponent("Photos/one.jpg"))
        try Data("n".utf8).write(to: holder.items.appendingPathComponent("notes.txt"))
        let landed = try ops.landReceived(holder, tops: [(name: "Photos", isFolder: true), (name: "notes.txt", isFolder: false)], in: downloads)
        #expect(landed.map(\.lastPathComponent) == ["Photos 2", "notes.txt"])
        ops.endReceive(holder)
        #expect(try FileManager.default.contentsOfDirectory(atPath: downloads.path).sorted() == ["Photos", "Photos 2", "notes.txt"])
        #expect(try String(contentsOf: downloads.appendingPathComponent("Photos 2/one.jpg"), encoding: .utf8) == "1")
    }

    @Test func aCancelledReceiveLeavesNothing() throws {
        let (folder, _, ops) = try setUp()
        defer { try? FileManager.default.removeItem(at: folder) }
        let holder = try ops.beginReceive(in: folder)
        try Data("half".utf8).write(to: holder.items.appendingPathComponent("x"))
        ops.endReceive(holder)
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0 != "ledger.json" && $0 != "Downloads" }
        #expect(left.isEmpty, "\(left)")
    }
}

@Suite("NB2 · a member named twice")
struct NB2_SuperDropDuplicateMemberTests {
    @Test func duplicatesAreFoundInEveryObject() {
        func dup(_ text: String) -> Bool { SuperDropJSON.hasDuplicateMember(Data(text.utf8)) }
        #expect(dup(#"{"t":"x","t":"y"}"#))
        #expect(dup(#"{"t":"x","\u0074":"y"}"#))
        #expect(dup(#"{"a":1, "b" : 2, "a" :3}"#))
        #expect(dup(#"{"t":"x","v":[1,2],"n":{"t":1,"t":2}}"#))  // NB4 reads nested members too (list entries, offer items)
        #expect(dup(#"{"t":"list","d":[{"p":"a","p":"../x","s":1}]}"#))
        #expect(dup(#"{"t":"list","d":[{"p":"a","s":1},{"p":"b","\u0073":1,"s":2}]}"#))
        #expect(!dup(#"{"t":"list","d":[{"p":"a","s":1},{"p":"a","s":1}]}"#))  // the same names in different objects are not a duplicate
        #expect(!dup(#"{"t":"x","a":{"t":1},"b":{"t":2}}"#))
        #expect(!dup(#"{"t":["t","t"],"u":"t"}"#))  // strings in an array are values
        #expect(!dup(#"{"t":"a \"t\":", "id":"t"}"#))  // a value that looks like a member
        #expect(!dup(#"{"t":"hello","v":[1],"name":"x","os":"mac"}"#))
    }

    @Test func aMessageWithADuplicateIsRefusedWhoseverValue() {
        let id = "0123456789abcdef0123456789abcdef"
        let json = #"{"t":"accept","id":"\#(id)","id":"\#(id)"}"#
        #expect(SuperDropMessages.decode(Data(json.utf8)) == .failure(.invalid("duplicate member")))
    }
}
